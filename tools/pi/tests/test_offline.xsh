##! True offline Pi acceptance: the real pinned release closure installed from a seeded cache with the network unreachable, then exercised under a hostile npm environment.

use sync_pi
use pi_tui
use sdk_cases
use xsh_test

const UNREACHABLE = "http://127.0.0.1:9/"
const NO_NPM = "http://127.0.0.1:9"
const NODE_MAJOR = 26
const MODIFIED_LINE = "export PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_PROGRAM_STATUS=1"
const MAINTAINER_CACHE = ".work/cache/pi-releases"
const EXECUTABLE = 493

enum Profile: Str {
  Full = "full",
  HeadlessUsr = "headless-usr",
}

type World = {root: Path, home: Path, pin: sync_pi.Pin, profile: Profile, key: Str, prefix: Path, cache: Path, generation: Path, runtime: Path}

proc profile_of(name: Str) -> Result[Profile, Error] {
  match name {
    "full" => Ok(.Full)
    "headless-usr" => Ok(.HeadlessUsr)
    else => Err(xsh_test.TestError.Failed(f"unknown Pi profile {name}"))
  }
}

proc seed(root: Path, pin: sync_pi.Pin, key: Str, cache: Path) -> Result[Unit, Error] {
  let pinned = sync_pi.acquire(pin, key, fp"{root}/{MAINTAINER_CACHE}")?
  cache.mkdir(parents: true)?
  let seeded = fp"{cache}/{pinned.basename()}"
  if !seeded.exists()? {
    match pinned.hardlink(at: seeded) {
      Ok(_) => {}
      Err(_) => { pinned.copy(to: seeded)? }
    }
  }
  Ok()
}

proc setup(root: Path, home: Path) -> Result[World, Error] {
  let pinned = sync_pi.load_pin(fp"{root}/tools/pi/runtime.pin.json")?
  let key = if let found = sync_pi.host_key() { found } else { return Err(xsh_test.TestError.Failed("no Pi runtime exists for this host")) }
  let cache = fp"{home}/.cache/usr/pi-releases"
  seed(root, pinned, key, cache)?
  let offline = fp"{home}/offline.pin.json"
  offline.write(json.encode(json.set(pinned.value, ["release_url"], UNREACHABLE)?)?)?
  let pin = sync_pi.load_pin(offline)?
  let prefix = sync_pi.runtime_dir(home.display(), fp"{home}/.local/share".display())?
  let generation = sync_pi.install_release(prefix, pin, key, cache)?
  Ok(World(root: root, home: home, pin: pin, profile: profile_of(pin.profile)?, key: key, prefix: prefix, cache: cache,
           generation: generation, runtime: fp"{prefix}/current"))
}

proc base_overlay(world: World) -> Map[Str] {
  var table: Map[Str] = {}
  table = table.set("HOME", world.home.display())
  table.set("npm_config_registry", NO_NPM)
}

proc with_pi_offline(world: World) -> Map[Str] {
  base_overlay(world).set("PI_OFFLINE", "1")
}

proc node_loader(world: World, script: Path, arguments: List[Str]) -> List[Str] {
  let node = process.which("node") ?? p"node"
  let head = [node.display()]
  match world.profile {
    Full => head + ["--import", fp"{world.runtime}/node_modules/tsx/dist/loader.mjs".display(), script.display()] + arguments
    HeadlessUsr => head + [script.display()] + arguments
  }
}

proc node_unavailable() -> Result[Str, Error] {
  let node = match process.which("node") {
    Ok(found) => found
    Err(_) => { return Ok("Node not available") }
  }
  let probed = xsh_test.exec([node.display(), "-p", "process.versions.node"], p"/", limit: 20s)?
  let major = probed.out.split(".")[0].parse_uint() ?? 0
  if major < NODE_MAJOR { return Ok(f"Node {NODE_MAJOR} required") }
  Ok("")
}

proc succeeded(label: Str, result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(label + "\n" + result.out + result.err, result.code, 0)
}

proc test_cli_manifest_and_idempotence(world: World) -> Result[Unit, Error] {
  xsh_test.expect(sync_pi.version_matches(world.runtime, world.pin.profile), "the installed closure does not match the pinned packages")?
  let again = sync_pi.install_release(world.prefix, world.pin, world.key, world.cache)?
  xsh_test.same("second install", again.display(), world.generation.display())?
  let receipt = json.decode(fp"{world.runtime}/{sync_pi.RECEIPT}".read_text()?)?
  xsh_test.same("receipt pin", json.encode(json.get(receipt, ["pin"])?)?, json.encode(world.pin.value)?)?
  let target: Any = json.get(receipt, ["target"])?
  xsh_test.same("receipt target", target.require(Str)?, world.key)
}

proc test_bridge_single_closure_and_foreign_preservation(world: World) -> Result[Unit, Error] {
  let legacy = fp"{world.home}/legacy-pi"
  let project = fp"{world.home}/project/tools/subagent-bridge"
  xsh_test.expect(sync_pi.link_bridge(project, world.prefix, legacy)?, "the first link did not change the bridge")?
  xsh_test.expect(sync_pi.bridge_current(project, world.prefix), "the bridge does not follow the selected closure")?
  xsh_test.expect(!sync_pi.link_bridge(project, world.prefix, legacy)?, "the second link changed the bridge")?
  xsh_test.same("bridge closure", fp"{project}/node_modules".resolve()?.display(), fp"{world.generation}/node_modules".resolve()?.display())?
  let foreign = fp"{world.home}/foreign/node_modules/.pnpm"
  foreign.mkdir(parents: true)?
  fp"{foreign}/sentinel".write("keep")?
  match sync_pi.link_bridge(foreign.parent().parent(), world.prefix, legacy) {
    Ok(_) => { return Err(xsh_test.TestError.Failed("a foreign dependency tree was replaced")) }
    Err(failure) => {
      xsh_test.expect(failure is sync_pi.PiError.Refused, f"unexpected failure: {failure.message}")?
      xsh_test.has("refusal", failure.message, "unmanaged")?
    }
  }
  xsh_test.same("foreign sentinel", fp"{foreign}/sentinel".read_text()?, "keep")
}

proc test_bridge_link_to_legacy_runtime_migrates_and_foreign_link_is_kept(world: World) -> Result[Unit, Error] {
  let legacy = fp"{world.home}/legacy-pi"
  fp"{legacy}/bin".mkdir(parents: true)?
  fp"{legacy}/node_modules".mkdir()?
  fp"{legacy}/bin/pi".write("#!/bin/sh\n")?
  fp"{legacy}/{sync_pi.LEGACY_STAMP}".write("{}")?
  let migrated = fp"{world.home}/migrated"
  migrated.mkdir()?
  fp"{migrated}/node_modules".symlink(to: fp"{legacy}/node_modules")?
  xsh_test.expect(sync_pi.link_bridge(migrated, world.prefix, legacy)?, "the legacy link was not migrated")?
  xsh_test.same("migrated link", fp"{migrated}/node_modules".readlink()?.display(), fp"{world.prefix}/current/node_modules".display())?
  xsh_test.expect(fp"{legacy}/bin/pi".is_file()?, "the legacy runtime was removed")?
  let kept = fp"{world.home}/kept"
  kept.mkdir()?
  let elsewhere = fp"{world.home}/elsewhere"
  fp"{kept}/node_modules".symlink(to: elsewhere)?
  match sync_pi.link_bridge(kept, world.prefix, legacy) {
    Ok(_) => { return Err(xsh_test.TestError.Failed("a foreign bridge link was replaced")) }
    Err(failure) => {
      xsh_test.expect(failure is sync_pi.PiError.Refused, f"unexpected failure: {failure.message}")?
      xsh_test.has("refusal", failure.message, "unmanaged bridge symlink")?
    }
  }
  xsh_test.same("kept link", fp"{kept}/node_modules".readlink()?.display(), elsewhere.display())
}

proc test_modified_generation_fails_closed_and_is_preserved(world: World) -> Result[Unit, Error] {
  let launcher = fp"{world.runtime}/bin/pi"
  let original = launcher.read_text()?
  defer {
    let _ = launcher.write(original)
    let _ = launcher.chmod(EXECUTABLE)
  }
  launcher.write(original.replace(MODIFIED_LINE, with: ""))?
  xsh_test.expect(sync_pi.current(world.prefix, world.pin, world.key)? == null, "a modified generation was trusted")?
  match sync_pi.install_release(world.prefix, world.pin, world.key, world.cache) {
    Ok(_) => { return Err(xsh_test.TestError.Failed("a modified generation was reinstalled")) }
    Err(failure) => {
      xsh_test.expect(failure is sync_pi.PiError.Refused, f"unexpected failure: {failure.message}")?
      xsh_test.has("refusal", failure.message, "modified")?
    }
  }
  xsh_test.lacks("preserved launcher", launcher.read_text()?, "PI_OFFLINE=1")?
  launcher.write(original)?
  launcher.chmod(EXECUTABLE)?
  let restored = sync_pi.current(world.prefix, world.pin, world.key)?
  xsh_test.expect(restored != null, "the restored generation is not current")?
  xsh_test.same("restored generation", (restored ?? p"").display(), world.generation.display())
}

proc test_corrupt_cached_archive_is_not_trusted(world: World) -> Result[Unit, Error] {
  let cache = fp"{world.home}/corrupt-cache"
  cache.mkdir()?
  let entry = sync_pi.pin_entry(world.pin, world.key)?
  fp"{cache}/{entry.sha256}.tar.xz".write("corrupt")?
  match sync_pi.acquire(world.pin, world.key, cache) {
    Ok(_) => { Err(xsh_test.TestError.Failed("a corrupt cached archive was trusted")) }
    Err(failure) => { xsh_test.expect(failure is sync_pi.PiError.Network, f"expected a download attempt, got: {failure.message}") }
  }
}

proc test_managed_pi_launcher_uses_only_bundle(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  let bin = fp"{world.home}/fake-bin"
  bin.mkdir()?
  let marker = fp"{bin}/npm-called"
  xsh_test.write_exec(fp"{bin}/npm", f"#!/bin/sh\nprintf bad > '{marker}'\nexit 99\n")?
  let overlay = base_overlay(world).set("PATH", bin.display() + ":" + env.get_or("PATH", "")?)
  let result = xsh_test.exec([fp"{world.runtime}/bin/pi".display(), "--version"], world.home, overlay: overlay, limit: 25s)?
  succeeded("pi --version", result)?
  xsh_test.has("version", result.out, world.pin.version)?
  xsh_test.expect(!marker.exists()?, "Pi launcher invoked npm")?
  Ok("")
}

const IMPORT_EXTENSION = "const { pathToFileURL } = await import('node:url'); await import(pathToFileURL(process.env.EXTENSION).href); console.log('extension-ok')"

proc test_bundled_cli_and_subagent_extension_import_without_npm(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  let node = process.which("node")?.display()
  let bundle = fp"{world.runtime}/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
  let version = xsh_test.exec([node, bundle.display(), "--version"], world.home, overlay: base_overlay(world), limit: 25s)?
  succeeded("bundled cli", version)?
  xsh_test.has("version", version.out, world.pin.version)?
  let overlay = base_overlay(world)
  match world.profile {
    HeadlessUsr => {
      let result = xsh_test.exec([node, "--input-type=module", "-e", IMPORT_EXTENSION], world.runtime,
                              overlay: overlay.set("EXTENSION", fp"{world.runtime}/node_modules/pi-subagents/index.js".display()), limit: 25s)?
      succeeded("subagents extension", result)?
      xsh_test.has("subagents extension", result.out, "extension-ok")?
    }
    Full => {
      let loader = fp"{world.runtime}/node_modules/tsx/dist/loader.mjs".display()
      let result = xsh_test.exec([node, "--import", loader, "--input-type=module", "-e", IMPORT_EXTENSION], world.runtime,
                              overlay: overlay.set("EXTENSION", fp"{world.runtime}/node_modules/pi-subagents/index.ts".display()), limit: 25s)?
      succeeded("subagents extension", result)?
      xsh_test.has("subagents extension", result.out, "extension-ok")?
    }
  }
  Ok("")
}

proc test_real_muse_msp_host_opens_scoped_workspace_before_turn(world: World) -> Result[Str, Error] {
  let muse = fp"{env.get_or("HOME", "/nonexistent")?}/.local/bin/muse"
  if !(muse.exists() ?? false) or !(muse.executable() ?? false) {
    return Ok("Separately installed Muse executable unavailable; live host bootstrap unverified")
  }
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  let fixture = fp"{world.root}/tools/pi/test_runtime_protocol.mjs"
  let result = xsh_test.exec(node_loader(world, fixture, [world.runtime.display(), muse.display()]), world.runtime, overlay: with_pi_offline(world), limit: 120s)?
  succeeded("muse protocol", result)?
  xsh_test.has("muse protocol", result.out, "installed Muse accepted scoped session/start")?
  Ok("")
}

proc test_delegated_sdk_workers_inherit_no_package_network_mode(world: World) -> Result[Unit, Error] {
  let port = fp"{world.root}/tools/subagent-bridge/src/pi-port.ts".read_text()?
  let sdk = fp"{world.root}/tools/subagent-bridge/src/sdk-worker.ts".read_text()?
  xsh_test.has("pi-port", port, "PI_OFFLINE: \"1\"")?
  xsh_test.has("pi-port", port, "PI_SKIP_VERSION_CHECK: \"1\"")?
  xsh_test.has("sdk-worker", sdk, "process.env.PI_OFFLINE = \"1\"")
}

proc modes() -> List[pi_tui.Mode] {
  [.Session, .Interrupt, .ColdStart]
}

proc test_direct_api_profiles_with_fixture_transport(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  let node = process.which("node")?.display()
  for filename in ["test_codex_api_runtime.mjs", "test_codex_api_interactive_runtime.mjs"] {
    let result = xsh_test.exec([node, fp"{world.root}/tools/pi/{filename}".display(), world.runtime.display()], world.home, overlay: with_pi_offline(world), limit: 360s)?
    succeeded(filename, result)?
  }
  for mode in modes() {
    let scratch = fs.tempdir()?
    defer { scratch.close()? }
    pi_tui.drive(world.runtime, world.root, mode, scratch.host_path()?)?
  }
  Ok("")
}

proc test_pi_update_cannot_invoke_online_package_manager(world: World) -> Result[Unit, Error] {
  for subcommand in ["update", "install"] {
    let result = xsh_test.exec([fp"{world.runtime}/bin/pi".display(), subcommand, "npm:untrusted@latest"], world.home, overlay: base_overlay(world), limit: 15s)?
    xsh_test.same_int(subcommand, result.code, 64)?
    xsh_test.has(subcommand, result.err, "/pi-update")?
  }
  Ok()
}

proc test_sdk_protocol(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  sdk_cases.test_sdk_protocol(world.root, world.runtime)?
  Ok("")
}

proc test_provider_switches_sdk(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  sdk_cases.test_provider_switches(world.root, world.runtime)?
  Ok("")
}

proc test_sdk_resolves_and_initializes_its_extensions_offline(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  sdk_cases.verify_extensions(world.root, world.runtime)?
  Ok("")
}

proc test_opencode_go_protocols_and_bedrock_rejection(world: World) -> Result[Str, Error] {
  let missing = node_unavailable()?
  if missing != "" { return Ok(missing) }
  let checker = fp"{world.root}/tools/pi/test_provider_protocols.mjs"
  let node = process.which("node")?.display()
  let result = xsh_test.exec([node, checker.display(), world.runtime.display(), world.pin.profile], world.runtime, overlay: with_pi_offline(world), limit: 60s)?
  succeeded("provider protocols", result)?
  for api in ["openai-completions", "anthropic-messages", "google-generative-ai", "openai-responses"] {
    xsh_test.has(api, result.out, f"ok: OpenCode Go {api} returned fixture completion")?
  }
  match world.profile {
    HeadlessUsr => { xsh_test.has("bedrock", result.out, "ok: Bedrock fails explicitly")? }
    Full => {}
  }
  Ok("")
}

proc held(outcome: Result[Unit, Error]) -> Result[Str, Error] {
  outcome?
  Ok("")
}

proc run_case(name: Str, world: World) -> Result[Str, Error] {
  match name {
    "cli-manifest-and-idempotence" => held(test_cli_manifest_and_idempotence(world))
    "bridge-single-closure-and-foreign-preservation" => held(test_bridge_single_closure_and_foreign_preservation(world))
    "bridge-link-to-legacy-runtime-migrates-and-foreign-link-is-kept" => held(test_bridge_link_to_legacy_runtime_migrates_and_foreign_link_is_kept(world))
    "modified-generation-fails-closed-and-is-preserved" => held(test_modified_generation_fails_closed_and_is_preserved(world))
    "corrupt-cached-archive-is-not-trusted" => held(test_corrupt_cached_archive_is_not_trusted(world))
    "managed-pi-launcher-uses-only-bundle" => test_managed_pi_launcher_uses_only_bundle(world)
    "bundled-cli-and-subagent-extension-import-without-npm" => test_bundled_cli_and_subagent_extension_import_without_npm(world)
    "real-muse-msp-host-opens-scoped-workspace-before-turn" => test_real_muse_msp_host_opens_scoped_workspace_before_turn(world)
    "delegated-sdk-workers-inherit-no-package-network-mode" => held(test_delegated_sdk_workers_inherit_no_package_network_mode(world))
    "direct-api-profiles-with-fixture-transport" => test_direct_api_profiles_with_fixture_transport(world)
    "pi-update-cannot-invoke-online-package-manager" => held(test_pi_update_cannot_invoke_online_package_manager(world))
    "sdk-protocol" => test_sdk_protocol(world)
    "provider-switches-sdk" => test_provider_switches_sdk(world)
    "sdk-resolves-and-initializes-its-extensions-offline" => test_sdk_resolves_and_initializes_its_extensions_offline(world)
    "opencode-go-protocols-and-bedrock-rejection" => test_opencode_go_protocols_and_bedrock_rejection(world)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["cli-manifest-and-idempotence", "bridge-single-closure-and-foreign-preservation",
               "bridge-link-to-legacy-runtime-migrates-and-foreign-link-is-kept", "modified-generation-fails-closed-and-is-preserved",
               "corrupt-cached-archive-is-not-trusted", "managed-pi-launcher-uses-only-bundle",
               "bundled-cli-and-subagent-extension-import-without-npm", "real-muse-msp-host-opens-scoped-workspace-before-turn",
               "delegated-sdk-workers-inherit-no-package-network-mode", "direct-api-profiles-with-fixture-transport",
               "pi-update-cannot-invoke-online-package-manager", "sdk-protocol", "provider-switches-sdk",
               "sdk-resolves-and-initializes-its-extensions-offline", "opencode-go-protocols-and-bedrock-rejection"]

let root = Path(args[0])
let selected = if args.len() > 1 { args[1..] } else { CASES }
let scratch = fs.tempdir()?
defer { scratch.close()? }
let world = setup(root, scratch.host_path()?)?
var failures = 0
var skipped = 0
for name in selected {
  match run_case(name, world) {
    Ok(reason) => {
      if reason == "" {
        print f"PASS {name}"
      } else {
        skipped += 1
        print f"SKIP {name}: {reason}"
      }
    }
    Err(failure) => {
      eprint f"FAIL {name}: {failure.message}"
      failures += 1
    }
  }
}
if failures > 0 {
  eprint f"{failures} of {selected.len()} cases failed"
  exit 1
}
print f"{selected.len() - skipped} cases passed, {skipped} skipped"
