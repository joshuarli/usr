##! Offline contract for the OMP signed-manifest parser and the native config policy. Signature and installer journeys need separate fixtures.
use sync_omp
use sync_inventory
use sync_links
use xsh_prepared as xp

const VERSION = "19.8.3"
const SOURCE = "can1357/oh-my-pi@15fa4caa8e0e0d6ac55de904a615846b316f1ab0"
const DIGEST = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const TARGET = "linux-musl-x86_64"
const NAME = "omp-linux-musl-x64"

let header = f"product omp\nversion {VERSION}\nchannel stable\nsource {SOURCE}\n"
let row = f"file {DIGEST} 123 {TARGET} {NAME}\n"
let manifest = header + row
let asset = sync_omp.manifest_asset(manifest, VERSION, SOURCE, TARGET, NAME)?
xp.same("digest", asset.sha256, DIGEST)?
xp.same_int("size", asset.size, 123)?
for invalid in [
  header,
  manifest + row,
  manifest + "version 19.8.3\n",
  manifest.replace("channel stable", with: "channel canary"),
  manifest.replace("version 19.8.3", with: "version 19.8.2"),
  manifest.replace(SOURCE, with: "can1357/oh-my-pi@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
  manifest.replace(TARGET, with: "linux-x86_64"),
  manifest.replace(NAME, with: "other"),
  manifest.replace(DIGEST, with: "not-a-digest"),
  manifest.replace(" 123 ", with: " 0 "),
  manifest.replace(" 123 ", with: " 536870913 "),
] {
  xp.expect(sync_omp.manifest_asset(invalid, VERSION, SOURCE, TARGET, NAME) is Err(_), f"accepted invalid manifest: {invalid}")?
}
## The native config policy every installed generation must carry: Glimmer 1.5
## at a role-rationalized effort, no fallback, no unsolicited inference, and a
## quiet native interface. Keys and defaults audited against the pinned
## v19.8.3 `omp config list` schema; efforts against the Stencil catalog
## (low, medium, high, xhigh).
proc config_policy() -> Result[Unit, Error] {
  let root = fs.cwd()?
  let policy = yaml.decode(fp"{root}/tools/sync/omp-config.yml".read_text()?)?.require(Map[Any])?
  let roles = policy.get("modelRoles")?.require(Map[Any])?
  let prefix = "stencil/meta/muse-glimmer-1.5:"
  let want: Map[Str] = {
    default: "xhigh", smol: "medium", slow: "xhigh", vision: "medium",
    plan: "xhigh", commit: "low", tiny: "low", memory: "low",
    task: "high", advisor: "high", widget: "low", judge: "medium",
  }
  for entry in want {
    xp.same(f"modelRoles.{entry.key}", roles.get(entry.key)?.require(Str) ?? "", prefix + entry.value)?
  }
  let enabled = policy.get("enabledModels")?.require(List[Str])?
  xp.expect(enabled == ["stencil/meta/muse-glimmer-1.5"], f"enabledModels: {json.encode(enabled)?}")?
  let retries = policy.get("retry")?.require(Map[Any])?
  xp.expect((retries.get("modelFallback")?.require(Bool) ?? true) == false, "retry.modelFallback is not false")?
  let chains = retries.get("fallbackChains")?.require(Map[Any])?
  xp.expect(chains.len() == 16, f"fallbackChains roles: {chains.len()}")?
  for entry in chains {
    xp.expect(entry.value.require(List[Any])?.len() == 0, f"fallbackChains.{entry.key} is not empty")?
  }
  let want_sections: Map[Map[Any]] = {
    advisor: {enabled: false}, memory: {backend: "off"},
    autolearn: {enabled: false}, compaction: {enabled: true},
    task: {crossInstance: false}, computer: {enabled: false},
    speech: {enabled: false}, stt: {enabled: false},
    startup: {quiet: true, changelogMode: "hidden", checkUpdate: false},
    statusLine: {preset: "compact"}, tui: {motion: "reduced"},
    display: {toolActivity: "concise", pinnedAgents: "collapsed",
      subagentLivePreview: false, stepSummaries: false},
    update: {auto: false}, marketplace: {autoUpdate: "off"},
  }
  for entry in want_sections {
    let section = policy.get(entry.key)?.require(Map[Any])?
    for field in entry.value {
      let got = section.get(field.key)?.require(Any) ?? null
      xp.expect(got == field.value, f"{entry.key}.{field.key}: expected {json.encode(field.value)?}, got {json.encode(got)?}")?
    }
  }
  let disabled = policy.get("disabledProviders")?.require(List[Str])?
  xp.expect(["claude", "codex", "opencode", "agents", "claude-md", "claude-plugins",
    "agent-plugins", "mcp-json", "omp-plugins"] == disabled, f"disabledProviders: {json.encode(disabled)?}")?
  Ok()
}

## Default selection is a host property, not an existing installation receipt.
proc default_inventory() -> Result[Unit, Error] {
  let root = fs.cwd()?
  let switches = sync_links.read_switches(root)?
  let server_tools = fp"{root}/host/alpine/tools-server.txt"
  for profile in ["", "server"] {
    for arch in ["x86_64", "aarch64"] {
      let musl = sync_inventory.Host(platform: "linux", arch: arch, profile: profile, rustup: false, musl: true)
      let glibc = sync_inventory.Host(platform: "linux", arch: arch, profile: profile, rustup: false, musl: false)
      xp.expect("omp" in sync_inventory.default_tools(musl, server_tools, switches)?, f"OMP missing from {profile} Linux musl {arch}")?
      xp.expect("omp" not in sync_inventory.default_tools(glibc, server_tools, switches)?, f"OMP selected on unqualified glibc {arch}")?
      xp.expect("agy" not in sync_inventory.default_tools(musl, server_tools, switches)?, f"agy selected on {profile} Linux musl {arch}, which has no build")?
    }
  }
  let workstation = sync_inventory.Host(platform: "linux", arch: "x86_64", profile: "", rustup: false, musl: false)
  xp.expect("agy" in sync_inventory.default_tools(workstation, server_tools, switches)?, "agy missing from glibc Linux defaults")?
  let mac = sync_inventory.Host(platform: "darwin", arch: "aarch64", profile: "", rustup: false, musl: false)
  let intel = sync_inventory.Host(platform: "darwin", arch: "x86_64", profile: "", rustup: false, musl: false)
  xp.expect("omp" in sync_inventory.default_tools(mac, server_tools, switches)?, "OMP missing from macOS ARM64 defaults")?
  xp.expect("agy" in sync_inventory.default_tools(mac, server_tools, switches)?, "agy missing from macOS ARM64 defaults")?
  xp.expect("omp" not in sync_inventory.default_tools(intel, server_tools, switches)?, "OMP selected on unsupported Intel macOS")?
  Ok()
}

default_inventory()?
config_policy()?
print "OMP manifest contract passed"
