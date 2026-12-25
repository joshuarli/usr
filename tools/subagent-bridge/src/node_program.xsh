##! How the bridge's XSH programs run the worker lifecycle, which is still a Node program.

let source = module.path() ?? p"node_program.xsh"

# The managed Node of this host, or whichever one PATH finds.
proc node() -> Str {
  let managed = fp"{env.get("HOME") ?? "/"}/.local/share/nodejs/current/bin/node"
  match fs.stat(managed, follow_symlinks: true) {
    Ok(found) => if found.kind == "file" and fs.executable(found.mode) { managed.display() } else { "node" }
    Err(_) => "node"
  }
}

## The words that run one of the bridge's Node programs with an operand.
export proc argv(operand: Str, program = "cli.ts") -> List[Str] {
  [node(), "--experimental-strip-types", (source.parent() / program).display(), operand]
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
