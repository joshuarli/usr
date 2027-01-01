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

## The direct adapter and its child tools have a private home and no ambient provider or loader settings.
export proc isolated(home: Path) -> Result[Map[Bytes], Error] {
  let cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  let user = env.get("HOME")?
  Ok({
    CARGO_HOME: bytes.from_text(env.get("CARGO_HOME") ?? f"{user}/.cargo"), RUSTUP_HOME: bytes.from_text(env.get("RUSTUP_HOME") ?? f"{user}/.rustup"),
    PATH: bytes.from_text(env.get("PATH")?), HOME: bytes.from_text(home.display()), TMPDIR: bytes.from_text(home.display()),
    SYNC_XSH_CACHE: bytes.from_text(cache), USR_SCOPED_WORKER: b"1", PI_OFFLINE: b"1", PI_SKIP_VERSION_CHECK: b"1",
    PI_CODING_AGENT_DIR: bytes.from_text(f"{home}/agent"),
  })
}

## Check the installed SDK's actual catalog without a credential or network access.
export proc supports(model: Str, effort: Str) -> Result[Bool, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let command = argv()
  let ran = process.capture(process.command_argv(command[0], [@command, "--check-direct", model, effort],
    env: isolated(scratch.host_path()?)?, env_clear: true, stdin: b"", timeout: 20s))?
  Ok(ran.status.ok)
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
