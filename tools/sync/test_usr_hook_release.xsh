##! The usr-hook release pin, its drift check against the release commit, HEAD's release decision, and the release workflow.

use sync_usr_hook
use usr_hook_release

error TestError = Failed

const DIGEST = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const COMMIT = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const TAG = "usr-hook-release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const TRIPLES = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc has(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle in text, f"{label}: expected {json.encode(needle)?} in {json.encode(text)?}")
}

pure asset_body(triple: Str, name: Str, size: Str, sha: Str, extra: Str) -> Str {
  f"\"name\": \"{name}\", \"size\": {size}, \"sha256\": \"{sha}\"{extra}"
}

pure good_assets(darwin: Str) -> Str {
  let rest = [f"\"{triple}\": {{{asset_body(triple, f"usr-hook-{triple}.tar.xz", "10", DIGEST, "")}}}" for triple in TRIPLES[1..]]
  "{" + ([f"\"aarch64-apple-darwin\": {{{darwin}}}"] + rest).join(separator: ", ") + "}"
}

pure good_darwin() -> Str {
  asset_body("aarch64-apple-darwin", "usr-hook-aarch64-apple-darwin.tar.xz", "10", DIGEST, "")
}

pure pin_text(schema: Str = "1", repository: Str = "\"joshuarli/usr\"", tag: Str = f"\"{TAG}\"", assets: Str = good_assets(good_darwin()), extra: Str = "") -> Str {
  f"{{\"schema\": {schema}, \"repository\": {repository}, \"tag\": {tag}, \"assets\": {assets}{extra}}}"
}

proc problem_of(text: Str) -> Result[Str, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let location = fp"{scratch.host_path()?}/pin.json"
  location.write(text)?
  Ok(sync_usr_hook.read_pin(location)?.problem)
}

proc well_formed_pin_has_no_problem() -> Result[Unit, Error] {
  same("problem", problem_of(pin_text())?, "")
}

type Mutant = {label: Str, text: Str, want: Str}

proc each_malformed_pin_is_named() -> Result[Unit, Error] {
  let triple_swapped = "{" + [
    f"\"aarch64-apple-darwin\": {{{good_darwin()}}}",
    f"\"aarch64-unknown-linux-musl\": {{{asset_body("aarch64-unknown-linux-musl", "usr-hook-aarch64-unknown-linux-musl.tar.xz", "10", DIGEST, "")}}}",
    f"\"unsupported-target\": {{{asset_body("x86_64-unknown-linux-musl", "usr-hook-x86_64-unknown-linux-musl.tar.xz", "10", DIGEST, "")}}}",
  ].join(separator: ", ") + "}"
  let darwin_name = "usr-hook-aarch64-apple-darwin.tar.xz"
  let upper = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
  let cases = [
    Mutant(label: "extra key", text: pin_text(extra: ", \"version\": \"1\""), want: "the pin needs exactly"),
    Mutant(label: "schema", text: pin_text(schema: "2"), want: "unsupported schema"),
    Mutant(label: "repository", text: pin_text(repository: "\"laputa-systems/usr-hook\""), want: "repository must be joshuarli/usr"),
    Mutant(label: "tag", text: pin_text(tag: "\"release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\""), want: "tag must be"),
    Mutant(label: "short tag", text: pin_text(tag: "\"usr-hook-release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\""), want: "tag must be"),
    Mutant(label: "empty assets", text: pin_text(assets: "{}"), want: "assets must be a non-empty object"),
    Mutant(label: "triple", text: pin_text(assets: triple_swapped), want: "unsupported target unsupported-target"),
    Mutant(label: "name", text: pin_text(assets: good_assets(asset_body("aarch64-apple-darwin", "usr-hook.tar.xz", "10", DIGEST, ""))),
           want: f"aarch64-apple-darwin: name must be {darwin_name}"),
    Mutant(label: "bool size", text: pin_text(assets: good_assets(asset_body("aarch64-apple-darwin", darwin_name, "true", DIGEST, ""))),
           want: "aarch64-apple-darwin: size must be a positive integer"),
    Mutant(label: "zero size", text: pin_text(assets: good_assets(asset_body("aarch64-apple-darwin", darwin_name, "0", DIGEST, ""))),
           want: "aarch64-apple-darwin: size must be a positive integer"),
    Mutant(label: "upper sha", text: pin_text(assets: good_assets(asset_body("aarch64-apple-darwin", darwin_name, "10", upper, ""))),
           want: "aarch64-apple-darwin: sha256 must be 64 lowercase hex digits"),
    Mutant(label: "asset key", text: pin_text(assets: good_assets(asset_body("aarch64-apple-darwin", darwin_name, "10", DIGEST, ", \"url\": \"x\""))),
           want: "aarch64-apple-darwin: each asset needs exactly a name, size and sha256"),
    Mutant(label: "not an object", text: "[]", want: "the pin needs exactly"),
  ]
  for mutant in cases {
    let found = problem_of(mutant.text)?
    expect(found != "", f"{mutant.label}: the pin was accepted")?
    has(mutant.label, found, mutant.want)?
  }
  Ok()
}

proc read_pin_distinguishes_absent_from_unreadable() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let location = fp"{scratch.host_path()?}/pin.json"
  let absent = sync_usr_hook.read_pin(location)?
  expect(absent.pin == null, "an absent pin file read as a pin")?
  same("absent problem", absent.problem, "")?
  location.write("{")?
  has("unparsable", sync_usr_hook.read_pin(location)?.problem, "is not JSON")?
  location.write("{\"schema\": 1}")?
  has("incomplete", sync_usr_hook.read_pin(location)?.problem, "the pin needs exactly")?
  location.write(pin_text())?
  let good = sync_usr_hook.read_pin(location)?
  same("good problem", good.problem, "")?
  guard let found = good.pin else { return Err(TestError.Failed("a well-formed pin did not read")) }
  same("tag", found.tag, TAG)?
  same("repository", found.repository, "joshuarli/usr")?
  expect(found.assets.len() == 3, "the pin lost an asset")?
  Ok()
}

pure names() -> List[Str] {
  [usr_hook_release.asset_name(triple) for triple in TRIPLES]
}

pure sums_for(listed: List[Str]) -> Str {
  [f"{DIGEST}  {name}\n" for name in listed].join(separator: "")
}

pure all_sizes() -> Map[Int] {
  var sizes: Map[Int] = {}
  for name in names() { sizes[name] = 10 }
  sizes
}

pure good_text() -> Str {
  let assets = [
    f"    \"{triple}\": {{\n      \"name\": \"{usr_hook_release.asset_name(triple)}\",\n      \"sha256\": \"{DIGEST}\",\n      \"size\": 10\n    }}"
    for triple in TRIPLES
  ].join(separator: ",\n")
  f"{{\n  \"assets\": {{\n{assets}\n  }},\n  \"repository\": \"joshuarli/usr\",\n  \"schema\": 1,\n  \"tag\": \"{TAG}\"\n}}\n"
}

proc build_pin_pins_every_target_from_the_release_sums() -> Result[Unit, Error] {
  let built = usr_hook_release.build_pin(TAG, sums_for(names()) + f"{DIGEST}  other.txt\n", all_sizes())?
  same("rendered pin", usr_hook_release.render(built)?, good_text())?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let location = fp"{scratch.host_path()?}/pin.json"
  location.write(good_text())?
  guard let found = sync_usr_hook.read_pin(location)?.pin else { return Err(TestError.Failed("the rendered pin does not read")) }
  same("read tag", found.tag, TAG)?
  let real = fp"{source_root()?}/tools/sync/usr-hook.pin.json"
  let real_text = real.read_text()?
  same("the committed pin renders as it is written", usr_hook_release.render(json.decode(real_text)?.require(Map[Any])?)?, real_text)
}

proc source_root() -> Result[Path, Error] {
  Ok(Path(args[0]))
}

proc build_message(tag: Str, sums: Str, sizes: Map[Int]) -> Str {
  match usr_hook_release.build_pin(tag, sums, sizes) {
    Ok(_) => ""
    Err(failure) => failure.message
  }
}

proc build_pin_rejects_incomplete_or_malformed_releases() -> Result[Unit, Error] {
  let none: Map[Int] = {}
  let full = sums_for(names())
  has("missing asset", build_message(TAG, sums_for(names()[0..2]), all_sizes()), "publishes no asset for")?
  has("missing size", build_message(TAG, full, none), "lists no size")?
  has("malformed line", build_message(TAG, "not a sums line\n", all_sizes()), "malformed")?
  has("duplicate line", build_message(TAG, full + sums_for(names()[0..1]), all_sizes()), "twice")?
  has("bad tag", build_message(f"release-{COMMIT}", full, all_sizes()), "tag must be")
}

const INPUT_FILE = "tools/sync/usr-hook-release-inputs.txt"

type Repo = {root: Path, tag: Str, inputs: List[Str]}

proc git(root: Path, arguments: List[Str]) -> Result[Str, Error] {
  env ({GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@example.invalid", GIT_COMMITTER_NAME: "t",
        GIT_COMMITTER_EMAIL: "t@example.invalid", GIT_CONFIG_GLOBAL: "/dev/null"}) {
    run.text git -C $root @arguments
  }
}

pure input_file(relative: Str) -> Str {
  if relative == "tools/usr-hook" { "tools/usr-hook/src/main.rs" } else { relative }
}

proc fixture(root: Path, inputs: List[Str]) -> Result[Repo, Error] {
  let _ = git(root, ["init", "-q"])?
  for relative in inputs {
    let target = fp"{root}/{input_file(relative)}"
    target.parent().mkdir(parents: true)?
    target.write(relative + "\n")?
  }
  fp"{root}/README".write("unrelated\n")?
  let _ = git(root, ["add", "-A"])?
  let _ = git(root, ["commit", "-qm", "release"])?
  let head = git(root, ["rev-parse", "HEAD"])?.trim()
  Ok(Repo(root: root, tag: f"usr-hook-release-{head}", inputs: inputs))
}

proc drift_of(repo: Repo) -> Result[List[Str]?, Error] {
  usr_hook_release.drifted_paths(repo.root, repo.tag, repo.inputs)
}

proc drift_is(label: Str, repo: Repo, want: List[Str]) -> Result[Unit, Error] {
  let got = drift_of(repo)?
  guard let paths = got else { return Err(TestError.Failed(f"{label}: the release commit was unknown")) }
  same(label, paths.join(separator: ","), want.join(separator: ","))
}

proc setup(scratch: Path) -> Result[Repo, Error] {
  fixture(scratch, usr_hook_release.release_inputs(Path(args[0]))?)
}

proc an_unchanged_tree_has_no_drift() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  drift_is("drift", setup(scratch.host_path()?)?, [])
}

proc unrelated_changes_do_not_drift() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let repo = setup(scratch.host_path()?)?
  fp"{repo.root}/README".write("changed\n")?
  let _ = git(repo.root, ["commit", "-qam", "docs"])?
  drift_is("drift", repo, [])
}

proc each_release_input_drifts_when_it_changes() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let repo = setup(scratch.host_path()?)?
  for relative in repo.inputs {
    let changed = input_file(relative)
    let target = fp"{repo.root}/{changed}"
    let original = target.read_text()?
    target.write(original + "changed\n")?
    let _ = git(repo.root, ["commit", "-qam", f"change {relative}"])?
    drift_is(f"{relative} changed", repo, [changed])?
    target.write(original)?
    let _ = git(repo.root, ["commit", "-qam", f"revert {relative}"])?
    drift_is(f"{relative} reverted", repo, [])?
  }
  Ok()
}

proc uncommitted_and_new_files_drift() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let repo = setup(scratch.host_path()?)?
  fp"{repo.root}/tools/usr-hook/src/main.rs".write("edited\n")?
  fp"{repo.root}/tools/usr-hook/src/new.rs".write("new\n")?
  drift_is("drift", repo, ["tools/usr-hook/src/main.rs", "tools/usr-hook/src/new.rs"])
}

proc a_commit_outside_local_history_is_unknown() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let repo = setup(scratch.host_path()?)?
  let unknown = usr_hook_release.drifted_paths(repo.root, "usr-hook-release-cccccccccccccccccccccccccccccccccccccccc", repo.inputs)?
  expect(unknown == null, "a commit outside local history was reported as known")?
  match usr_hook_release.drifted_paths(repo.root, f"release-{COMMIT}", repo.inputs) {
    Ok(_) => Err(TestError.Failed("a tag that is not a usr-hook release was accepted"))
    Err(failure) => has("not a release tag", failure.message, "not a usr-hook release tag")
  }
}

proc head_tag(repo: Repo) -> Result[Str, Error] {
  Ok("usr-hook-release-" + git(repo.root, ["rev-parse", "HEAD"])?.trim())
}

proc head_needs_a_release_only_when_its_hook_sources_drifted() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let repo = setup(scratch.host_path()?)?
  let matching = usr_hook_release.head_release(repo.root, repo.tag, repo.inputs)?
  expect(matching == null, "a head whose hook sources match the pin asked for a release")?
  same("no pin", usr_hook_release.head_release(repo.root, null, repo.inputs)? ?? "", head_tag(repo)?)?
  same("unknown pin", usr_hook_release.head_release(repo.root, "usr-hook-release-cccccccccccccccccccccccccccccccccccccccc", repo.inputs)? ?? "", head_tag(repo)?)?
  fp"{repo.root}/README".write("changed\n")?
  let _ = git(repo.root, ["commit", "-qam", "docs"])?
  expect(usr_hook_release.head_release(repo.root, repo.tag, repo.inputs)? == null, "an unrelated commit asked for a release")?
  fp"{repo.root}/tools/usr-hook/src/main.rs".write("edited\n")?
  let _ = git(repo.root, ["commit", "-qam", "hook"])?
  same("drifted", usr_hook_release.head_release(repo.root, repo.tag, repo.inputs)? ?? "", head_tag(repo)?)
}

proc the_pinned_release_commit_has_the_same_hook_sources_as_the_working_tree() -> Result[Unit, Error] {
  let root = Path(args[0])
  let read = sync_usr_hook.read_pin(fp"{root}/tools/sync/usr-hook.pin.json")?
  same("pin problem", read.problem, "")?
  let required = (env.get("USR_HOOK_REQUIRE_PIN") ?? "") == "1"
  guard let pinned = read.pin else {
    expect(!required, "the proposed merge must pin a usr-hook release")?
    print "SKIP no usr-hook release is pinned in tools/sync/usr-hook.pin.json"
    return Ok()
  }
  let drift = usr_hook_release.drifted_paths(root, pinned.tag, usr_hook_release.release_inputs(root)?)?
  guard let changed = drift else {
    expect(!required, "the proposed merge must include the pinned release commit in history")?
    print f"SKIP {pinned.tag} is not in local history; fetch it to compare"
    return Ok()
  }
  if !required and !changed.is_empty() and args.len() == 2 and args[1] == "--pending" {
    print "Hook release pending. Pin the PR build before merging."
    return Ok()
  }
  expect(changed.is_empty(), "native or reference hook sources changed since the pinned usr-hook release; cut a new release and bump tools/sync/usr-hook.pin.json: " + changed.join(separator: ", "))
}

proc release_inputs_exist() -> Result[Unit, Error] {
  let root = Path(args[0])
  for relative in usr_hook_release.release_inputs(root)? {
    expect(fs.stat(fp"{root}/{relative}", follow_symlinks: true) is Ok(_), f"release input {relative} does not exist")?
  }
  Ok()
}

proc release_lookup_uses_the_configured_forge() -> Result[Unit, Error] {
  expect(usr_hook_release.unpublished(NetError.Status("HTTP status 404 Not Found", status: 404)), "wait for an unpublished release")?
  for code in [401, 403, 410, 503] {
    expect(!usr_hook_release.unpublished(NetError.Status("not pending", status: code)), "do not wait on other statuses")?
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let asset = usr_hook_release.asset_name("aarch64-apple-darwin")
  let release_json = fp"{root}/release.json"
  release_json.write(f"{{\"assets\":[{{\"name\":\"{asset}\",\"size\":10}}]}}")?
  let sums_file = fp"{root}/SHA256SUMS"
  sums_file.write(sums_for(names()))?
  let github_api = f"https://api.github.com/repos/joshuarli/usr/releases/tags/{TAG}"
  let github_sums = usr_hook_release.release_url(TAG, "SHA256SUMS")
  let forge_api = f"https://forge.example/api/v3/repos/joshuarli/usr/releases/tags/{TAG}"
  let forge_sums = f"https://forge.example/joshuarli/usr/releases/download/{TAG}/SHA256SUMS"
  let forge_map = fp"{root}/forge-urls.json"
  forge_map.write(json.encode({
    [forge_api]: {path: release_json.display(), authorization: "Bearer forge-tok"},
    [forge_sums]: {path: sums_file.display(), authorization: "Bearer forge-tok"},
  })?)?
  let github_map = fp"{root}/github-urls.json"
  github_map.write(json.encode({
    [github_api]: {path: release_json.display(), authorization: ""},
    [github_sums]: {path: sums_file.display(), authorization: ""},
  })?)?
  let forge_env: Map[Str] = {GH_HOST: "forge.example", GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_TOKEN: "gh-tok", GH_TOKEN: "gh-tok", SYNC_XSH_OFFLINE_URLS: forge_map.display()}
  let sizes = env (forge_env) { usr_hook_release.release_sizes(TAG)? }?
  same("forge asset size", f"{sizes.get(asset)?}", "10")?
  let sums = env (forge_env) { usr_hook_release.release_sums(TAG)? }?
  same("forge sums", sums, sums_for(names()))?
  let awaited = env (forge_env) { usr_hook_release.await_sums(TAG)? }?
  same("forge awaited sums", awaited, sums_for(names()))?
  let fallback_env = forge_env.set("GH_ENTERPRISE_TOKEN", "").set("GITHUB_ENTERPRISE_TOKEN", "forge-tok")
  same("forge fallback token", env (fallback_env) { usr_hook_release.release_sums(TAG)? }?, sums_for(names()))?
  let bare: Map[Str] = {GH_HOST: "forge.example", SYNC_XSH_OFFLINE_URLS: forge_map.display()}
  match env (bare) { usr_hook_release.release_sums(TAG) }? {
    Ok(_) => Err(TestError.Failed("a missing forge token was accepted"))?
    Err(failure) => has("missing forge token", failure.message, "https://forge.example answered HTTP status 401 and no forge credential is set; set GH_ENTERPRISE_TOKEN")
  }
  # With no forge configured, GitHub URLs stay put and this module still sends no GitHub token.
  let plain: Map[Str] = {GITHUB_TOKEN: "gh-tok", GH_TOKEN: "gh-tok", GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_ENTERPRISE_TOKEN: "forge-tok", SYNC_XSH_OFFLINE_URLS: github_map.display()}
  for variables in [plain, plain.set("GH_HOST", "github.com")] {
    let github_sizes = env (variables) { usr_hook_release.release_sizes(TAG)? }?
    same("github asset size", f"{github_sizes.get(asset)?}", "10")?
    same("github sums", env (variables) { usr_hook_release.release_sums(TAG)? }?, sums_for(names()))?
  }
  Ok()
}

proc the_workflow_builds_and_publishes_every_pinned_target() -> Result[Unit, Error] {
  let workflow = fp"{args[0]}/.github/workflows/usr-hook-release.yml".read_text()?
  for triple in TRIPLES {
    has("target", workflow, triple)?
  }
  for needle in ["workflow_dispatch", "pull_request:", r"SOURCE_SHA: ${{ github.event.pull_request.head.sha || github.sha }}",
                 "sh tools/sync/usr-hook-release.sh drift", r"if: needs.preflight.outputs.release == 'true'", "sh tools/sync/github-release.sh publish",
                 r"usr-hook-${{ matrix.target }}", "--bin usr-hook", "--locked"] {
    has("workflow", workflow, needle)?
  }
  let publisher = fp"{args[0]}/tools/sync/github_release.xsh".read_text()?
  for needle in ["SHA256SUMS", ".tar.xz", "prerelease: true", "usr-hook-release-"] {
    has("publisher", publisher, needle)?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "well-formed-pin-has-no-problem" => well_formed_pin_has_no_problem()
    "each-malformed-pin-is-named" => each_malformed_pin_is_named()
    "read-pin-distinguishes-absent-from-unreadable" => read_pin_distinguishes_absent_from_unreadable()
    "build-pin-pins-every-target-from-the-release-sums" => build_pin_pins_every_target_from_the_release_sums()
    "build-pin-rejects-incomplete-or-malformed-releases" => build_pin_rejects_incomplete_or_malformed_releases()
    "an-unchanged-tree-has-no-drift" => an_unchanged_tree_has_no_drift()
    "unrelated-changes-do-not-drift" => unrelated_changes_do_not_drift()
    "each-release-input-drifts-when-it-changes" => each_release_input_drifts_when_it_changes()
    "uncommitted-and-new-files-drift" => uncommitted_and_new_files_drift()
    "a-commit-outside-local-history-is-unknown" => a_commit_outside_local_history_is_unknown()
    "head-needs-a-release-only-when-its-hook-sources-drifted" => head_needs_a_release_only_when_its_hook_sources_drifted()
    "the-pinned-release-commit-has-the-same-hook-sources-as-the-working-tree" => the_pinned_release_commit_has_the_same_hook_sources_as_the_working_tree()
    "release-inputs-exist" => release_inputs_exist()
    "the-workflow-builds-and-publishes-every-pinned-target" => the_workflow_builds_and_publishes_every_pinned_target()
    "release-lookup-uses-the-configured-forge" => release_lookup_uses_the_configured_forge()
    else => Err(TestError.Failed(f"unknown case: {name}"))
  }
}

proc report(name: Str, outcome: Result[Unit, Error]) -> Bool {
  match outcome {
    Ok(_) => {
      print f"PASS {name}"
      true
    }
    Err(failure) => {
      eprint f"FAIL {name}: {failure.message}"
      false
    }
  }
}

let cases = if args.len() > 1 and args[1] != "--pending" { args[1..] } else { [
  "well-formed-pin-has-no-problem", "each-malformed-pin-is-named", "read-pin-distinguishes-absent-from-unreadable",
  "build-pin-pins-every-target-from-the-release-sums", "build-pin-rejects-incomplete-or-malformed-releases",
  "an-unchanged-tree-has-no-drift", "unrelated-changes-do-not-drift", "each-release-input-drifts-when-it-changes",
  "uncommitted-and-new-files-drift", "a-commit-outside-local-history-is-unknown", "head-needs-a-release-only-when-its-hook-sources-drifted",
  "the-pinned-release-commit-has-the-same-hook-sources-as-the-working-tree", "release-inputs-exist",
  "the-workflow-builds-and-publishes-every-pinned-target", "release-lookup-uses-the-configured-forge",
] }
var failures = 0
for name in cases {
  if !report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
