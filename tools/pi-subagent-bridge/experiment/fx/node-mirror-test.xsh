let repo = Path(args[0])
let scratch = fs.tempdir()?
defer { scratch.close()? }
let fixture = scratch.host_path()?
fp"{fixture}/tools/sync".mkdir(parents: true)?
let source = fp"{fixture}/tools/sync/sync_node.xsh"
let arm64 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
let x64 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
source.write(f"""
const NODEJS_VERSION = "28.2.0"
const MIRROR_BASE = "https://mirror.example.test/node"

pure node_digest(target: Str) -> Str {{
  match target {{
    "linux-arm64" => "unpinned"
    "linux-arm64-musl" => "{arm64}"
    else => "{x64}"
  }}
}}

pure node_version(target: Str) -> Str {{
  if target == "linux-arm64-musl" {{ "28.1.0" }} else {{ NODEJS_VERSION }}
}}
""")?

let xsh = applet.current_exe()?
let entry = fp"{repo}/tools/pi-subagent-bridge/experiment/fx/node-mirror.xsh"
for row in [["linux-arm64-musl", "28.1.0", arm64], ["linux-x64-musl", "28.2.0", x64]] {
  let target = row[0]
  let result = run.capture --text $xsh $entry -- $fixture $target
  let name = f"node-v{row[1]}-{row[0]}.tar.xz"
  let expected = f"{name}\nhttps://mirror.example.test/node/{name}\n{row[2]}\n"
  if !result.status.exited_with(0) or result.stdout != expected {
    eprint f"incorrect Node mirror pin for {row[0]}: {result.stdout}{result.stderr}"
    exit 1
  }
}
print "FX Node mirror pins match both target-specific fixture records"
