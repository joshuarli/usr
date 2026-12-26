##! How the bridge runs the one program that needs Node: the process that holds a Pi SDK session.

let source = module.path() ?? p"node_program.xsh"
const PROGRAM = "sdk-worker.mjs"

# The managed Node of this host, or whichever one PATH finds.
proc node() -> Str {
  let managed = fp"{env.get("HOME") ?? "/"}/.local/share/nodejs/current/bin/node"
  match fs.stat(managed, follow_symlinks: true) {
    Ok(found) => if found.kind == "file" and fs.executable(found.mode) { managed.display() } else { "node" }
    Err(_) => "node"
  }
}

## The words that run the Pi SDK process.
export proc argv() -> List[Str] {
  [node(), (source.parent() / PROGRAM).display()]
}

## The caller's environment without the module path of the bridge's own XSH programs, which a worker must not inherit.
export proc environment() -> Result[Map[Bytes], Error] {
  var variables: Map[Bytes] = {}
  for entry in env.entries()? {
    let name = entry.name.utf8() ?? ""
    if name not in ["", "XSH_MODULE_PATH"] { variables[name] = entry.value }
  }
  Ok(variables)
}
