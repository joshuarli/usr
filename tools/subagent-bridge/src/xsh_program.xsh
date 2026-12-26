##! How the bridge starts one of its own XSH programs.

let source = module.path() ?? p"xsh_program.xsh"

## The words that run a program of this directory in the pinned runtime.
export proc argv(name: Str, given: List[Str] = []) -> Result[List[Str], Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  let triple = if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" }
  let bootstrap = path.absolute(source.parent() / "../../../bootstrap")?
  Ok(["/bin/sh", (bootstrap / "xsh-run").display(), triple, (bootstrap / "xsh-runtime.lock").display(), path.absolute(source.parent() / name)?.display(), "--", @given])
}
