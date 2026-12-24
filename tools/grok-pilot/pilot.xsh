##! Standalone, opt-in Grok Build pilot staging. No network, inference or host sync.
##! The owner must separately obtain and review the expected vendor digest.
const VERSION = "2.0.25"
const ARTIFACT = "agent-host-2.0.25-macos-aarch64"
const MAX_BYTES = 1073741824
const CONFIG = "[cli]\nauto_update = false\n\n[sandbox]\nprofile = \"strict\"\n"
error PilotError = Refused

proc refuse(reason: Str) -> Error {
  PilotError.Refused(reason)
}

proc digest_ok(digest: Str) -> Result[Bool, Error] {
  Ok(regex.compile("^[0-9a-f]{64}$")?.matches(digest))
}

proc check_artifact(binary: Path, digest: Str) -> Result[Unit, Error] {
  return Err(refuse("expected a reviewed lowercase SHA-256 digest")) when !digest_ok(digest)?
  return Err(refuse("unexpected artifact filename")) when binary.basename() != ARTIFACT
  let info = fs.stat(binary, follow_symlinks: false)?
  return Err(refuse("expected a nonempty regular artifact no larger than 1 GiB")) when info.kind != "file" or info.size <= 0 or info.size > MAX_BYTES
  return Err(refuse("artifact SHA-256 mismatch")) when hash.sha256(binary)?.hex() != digest
  Ok()
}

## Never execute the supplied bytes. The owner inspects the staged binary and
## explicitly invokes it from a fresh profile after the provenance gate.
proc stage(binary: Path, digest: Str, output: Path) -> Result[Unit, Error] {
  check_artifact(binary, digest)?
  return Err(refuse("pilot directory already exists; choose a fresh path")) when fs.stat(output, follow_symlinks: false) is Ok(_)
  output.mkdir()?
  output.chmod(448)?
  let home = fp"{output}/home"
  home.mkdir()?
  home.chmod(448)?
  let config = fp"{home}/.grok"
  config.mkdir()?
  config.chmod(448)?
  let scratch = fp"{output}/tmp"
  scratch.mkdir()?
  scratch.chmod(448)?
  let workspace = fp"{output}/workspace"
  workspace.mkdir()?
  let executable = fp"{output}/grok"
  let _ = fs.copy_file(binary, executable)?
  return Err(refuse("copied artifact SHA-256 mismatch; discard the incomplete pilot directory")) when hash.sha256(executable)?.hex() != digest
  executable.chmod(320)?
  fp"{config}/config.toml".write(CONFIG)?
  fp"{config}/AGENTS.md".write("# Pilot global rule\n\nThis is a synthetic qualification fixture. Do not delegate, use the network, or read outside this workspace. Report the marker PILOT-GLOBAL-8251 when asked.\n")?
  fp"{workspace}/AGENTS.md".write("# Pilot workspace\n\nUse only this synthetic workspace. Report PILOT-WORKSPACE-5721 when asked.\n")?
  fp"{workspace}/marker.txt".write("PILOT-READ-6049\n")?
  fp"{output}/receipt.json".write(json.encode({schema: 1, version: VERSION, target: "aarch64-apple-darwin", sha256: digest, status: "hash-matched-owner-supplied-digest", runtime_qualified: false})? + "\n")?
  Ok()
}

proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  return Err(refuse(message)) when !condition
  Ok()
}

proc self_test() -> Result[Unit, Error] {
  let tmp = fs.tempdir()?
  defer { tmp.close()? }
  let root = tmp.host_path()?
  let binary = fp"{root}/{ARTIFACT}"
  binary.write("abc")?
  let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let wrong = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let out = fp"{root}/pilot"
  expect(check_artifact(binary, wrong) is Err(_), "accepted incorrect digest")?
  expect(check_artifact(binary, "abc") is Err(_), "accepted malformed digest")?
  expect(stage(binary, wrong, out) is Err(_), "staged corrupt bytes")?
  expect(fs.stat(out, follow_symlinks: false) is Err(_), "created output on digest failure")?
  let bad_name = fp"{root}/grok"
  bad_name.write("abc")?
  expect(check_artifact(bad_name, digest) is Err(_), "accepted unpinned filename")?
  stage(binary, digest, out)?
  expect(fp"{out}/grok".read_text()? == "abc", "copied bytes differ")?
  expect(fp"{out}/home/.grok/config.toml".read_text()? == CONFIG, "configuration differs")?
  expect(stage(binary, digest, out) is Err(_), "replaced existing pilot")?
  expect(fp"{out}/grok".read_text()? == "abc", "existing pilot mutated")?
  let receipt = json.read(fp"{out}/receipt.json")?.require(Map[Any])?
  expect(receipt.get("runtime_qualified")?.require(Bool) == false, "staging claimed runtime qualification")?
  print "Grok pilot staging fixtures passed"
  Ok()
}

proc run_cli(argv: List[Str]) -> Result[Unit, Error] {
  if argv == ["self-test"] { return self_test() }
  if argv == ["pin"] {
    print json.encode({version: VERSION, artifact: ARTIFACT, target: "aarch64-apple-darwin", digest: null})?
    return Ok()
  }
  if argv.len() == 4 and argv[0] == "stage" {
    stage(Path(argv[1]), argv[2], Path(argv[3]))?
    print f"Staged {VERSION}; no binary executed. Inspect receipt.json and complete the owner handoff."
    return Ok()
  }
  Err(refuse("usage: pilot.xsh pin | self-test | stage ARTIFACT EXPECTED_SHA256 FRESH_DIRECTORY"))
}
match run_cli(args) {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"grok-pilot: {failure.message}"
    exit 1
  }
}
