error PinError = Invalid

proc capture(source: Str, pattern: Str) -> Result[Str, Error] {
  let found = regex.compile(pattern)?.captures(source)
  if found.len() != 2 { return Err(PinError.Invalid(f"sync_node.xsh pin does not match {pattern}")) }
  Ok(found[1])
}

let repo = Path(args[0])
let target = args[1]
let source = fp"{repo}/tools/sync/sync_node.xsh".read_text()?
let version_pattern = "[0-9]+\\.[0-9]+\\.[0-9]+"
let mirror = capture(source, "(?m)^const MIRROR_BASE = \"(https://[^\"\\s]+)\"$")?
let override = capture(source, "(?ms)^pure node_version\\(target: Str\\) -> Str \\{\\n  if target == \"linux-arm64-musl\" \\{ \"(" + version_pattern + ")\" \\} else \\{ NODEJS_VERSION \\}\\n\\}$")?
let digests = capture(source, "(?ms)^pure node_digest\\(target: Str\\) -> Str \\{\\n  match target \\{\\n(.*?)\\n  \\}\\n\\}$")?
let version = match target {
  "linux-arm64-musl" => override
  "linux-x64-musl" => capture(source, "(?m)^const NODEJS_VERSION = \"(" + version_pattern + ")\"$")?
  else => { eprint "FX experiment: unsupported Node mirror target"; exit 2 }
}
let x64_pin = regex.compile("(?m)^    \"linux-x64-musl\" => \"([0-9a-f]{64})\"$")?.captures(digests)
let digest = if target == "linux-arm64-musl" {
  capture(digests, "(?m)^    \"linux-arm64-musl\" => \"([0-9a-f]{64})\"$")?
} else if x64_pin.len() == 2 {
  x64_pin[1]
} else {
  capture(digests, "(?m)^    else => \"([0-9a-f]{64})\"$")?
}
let asset = f"node-v{version}-{target}.tar.xz"
print f"{asset}\n{mirror}/{asset}\n{digest}"
