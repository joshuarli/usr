##! The usr-hook release pin: its SHA256SUMS parsing, pin rendering and drift check against the release commit.
##! sync_usr_hook owns reading and validating the pin; this module writes it and compares the working tree with the pinned commit.

use sync_fetch

const REPOSITORY = "joshuarli/usr"
const TRIPLES = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]
const TIMEOUT = 30s
const BODY_LIMIT = 16777216
const WAIT_INTERVAL = 20s
const WAIT_ATTEMPTS = 45
const TAG = "^usr-hook-release-([0-9a-f]{40})$"
const INPUTS = "tools/sync/usr-hook-release-inputs.txt"

## Raised for a release that cannot be pinned or a tag that is not a usr-hook release.
export error ReleaseError = Invalid

## The release asset name for one target.
export pure asset_name(triple: Str) -> Str {
  f"usr-hook-{triple}.tar.xz"
}

## The release download URL of one asset.
export pure release_url(tag: Str, name: Str) -> Str {
  f"https://github.com/{REPOSITORY}/releases/download/{tag}/{name}"
}

## The repository paths whose bytes the native binary embeds or mirrors, one per line in the inputs file.
export proc release_inputs(root: Path) -> Result[List[Str], Error] {
  Ok([line for line in fp"{root}/{INPUTS}".read_lines()? if line != ""])
}

## Parse a SHA256SUMS file into digests keyed by file name.
export proc parse_sums(text: Str) -> Result[Map[Str], Error] {
  let line_shape = regex.compile("^([0-9a-f]{64})  (.+)$")?
  var sums: Map[Str] = {}
  var number = 0
  for line in text.lines() {
    number += 1
    let groups = line_shape.captures(line)
    return Err(ReleaseError.Invalid(f"SHA256SUMS line {number} is malformed")) when groups.is_empty()
    let name = groups[2]
    return Err(ReleaseError.Invalid(f"SHA256SUMS lists {name} twice")) when name in sums
    sums[name] = groups[1]
  }
  Ok(sums)
}

## Pin every target the release publishes, from its SHA256SUMS and its asset sizes.
export proc build_pin(tag: Str, sums_text: Str, sizes: Map[Int]) -> Result[Map[Any], Error] {
  return Err(ReleaseError.Invalid("tag must be a usr-hook-release-<40 hex commit> prerelease")) when !regex.compile(TAG)?.matches(tag)
  let sums = parse_sums(sums_text)?
  var assets: Map[Any] = {}
  for triple in TRIPLES {
    let name = asset_name(triple)
    if name in sums {
      return Err(ReleaseError.Invalid(f"the release lists no size for {name}")) when name not in sizes
      assets[triple] = {name: name, size: sizes[name], sha256: sums[name]}
    }
  }
  let missing = [triple for triple in TRIPLES if triple not in assets]
  return Err(ReleaseError.Invalid("the release publishes no asset for " + missing.join(separator: ", "))) when !missing.is_empty()
  Ok({schema: 1, repository: REPOSITORY, tag: tag, assets: assets})
}

## The pin file text: two-space indentation, sorted keys and a final newline.
export proc render(pin: Map[Any]) -> Result[Str, Error] {
  Ok(json.encode(pin, pretty: true)? + "\n")
}

proc git_lines(root: Path, arguments: List[Str]) -> Result[List[Str], Error] {
  let out = run.text git -C $root @arguments
  Ok(out.fields())
}

## Paths whose contents differ between the release commit and the working tree, or null when the commit is not in local history.
export proc drifted_paths(root: Path, tag: Str, inputs: List[Str]) -> Result[List[Str]?, Error] {
  let groups = regex.compile(TAG)?.captures(tag)
  return Err(ReleaseError.Invalid(f"not a usr-hook release tag: {tag}")) when groups.is_empty()
  let commit = groups[1]
  let known = run.capture --text git -C $root cat-file -e f"{commit}^{{commit}}"
  return Ok(null) when !known.status.ok
  let changed = git_lines(root, ["diff", "--name-only", commit, "--"] + inputs)?
  let untracked = git_lines(root, ["ls-files", "--others", "--exclude-standard", "--"] + inputs)?
  Ok((changed + untracked).to_set().to_list() |> sort())
}

proc fetch_text(url: Str) -> Result[Str, Error] {
  match sync_fetch.get(url, BODY_LIMIT, timeout: TIMEOUT, github_token: false) {
    Ok(answer) => Ok(answer.body.utf8()?),
    Err(failure) => {
      if sync_fetch.forge_refusal(failure) { return Err(failure) }
      Err(ReleaseError.Invalid(f"{url}: {failure.message}"))
    }
  }
}

## The size of each asset of a published release, keyed by asset name.
export proc release_sizes(tag: Str) -> Result[Map[Int], Error] {
  let api = json.decode(fetch_text(f"https://api.github.com/repos/{REPOSITORY}/releases/tags/{tag}")?)?
  var sizes: Map[Int] = {}
  for asset in api.require(Map[Any])?.get("assets")?.require(List[Map[Any]])? {
    sizes[asset.get("name")?.require(Str)?] = asset.get("size")?.require(Int)?
  }
  Ok(sizes)
}

## The SHA256SUMS text of a published release.
export proc release_sums(tag: Str) -> Result[Str, Error] {
  fetch_text(release_url(tag, "SHA256SUMS"))
}

## Only an unpublished asset warrants waiting. Live HTTP and recorded fetches use different error types.
export pure unpublished(failure: Error) -> Bool {
  match failure {
    NetError.Status {status} => status == 404
    else => failure is sync_fetch.FetchError.Status and failure.message == "HTTP status 404"
  }
}

## The SHA256SUMS text of a release, waiting up to 15 minutes while it is not yet published.
export proc await_sums(tag: Str) -> Result[Str, Error] {
  let url = release_url(tag, "SHA256SUMS")
  for attempt in range(WAIT_ATTEMPTS) {
    match sync_fetch.get(url, BODY_LIMIT, timeout: TIMEOUT, github_token: false) {
      Ok(answer) => return Ok(answer.body.utf8()?),
      Err(failure) => {
        if sync_fetch.forge_refusal(failure) { return Err(failure) }
        return Err(ReleaseError.Invalid(f"{url}: {failure.message}")) when !unpublished(failure)
        if attempt == 0 {
          eprint f"waiting for the usr-hook-release workflow to publish {tag} ..."
        }
        time.sleep(WAIT_INTERVAL)?
      }
    }
  }
  Err(ReleaseError.Invalid(f"{tag} was not published within 15 minutes; check the usr-hook-release run on its pull request"))
}

## The release tag of HEAD when its hook sources differ from the pinned release, or null when they match it.
export proc head_release(root: Path, pinned: Str?, inputs: List[Str]) -> Result[Str?, Error] {
  if let tag = pinned {
    if let changed = drifted_paths(root, tag, inputs)? {
      return Ok(null) when changed.is_empty()
    }
  }
  let head = run.text git -C $root rev-parse HEAD
  Ok(f"usr-hook-release-{head.trim()}")
}
