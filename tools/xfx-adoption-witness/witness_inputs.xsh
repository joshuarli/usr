##! Resolves the packaged XFX archive the bridge-free witness drives: `XFX_REAL_ARTIFACT` when set,
##! else `~/repos/xfx/out/xfx-darwin-arm64.tar.xz`. The archive must ship the packaged XD delegation
##! adapter (`integrations/xd`) and the packaged XD module (`xd/xd.xsh`); an absent archive or one
##! built without that integration reports a skip with a diagnostic, and the witness needs no XD
##! checkout because it drives the archive's own `xd/` directory.

## The resolved inputs of one witness run: the packaged XFX archive to extract and drive.
export type Inputs = {archive: Str}

## Ready carries the resolved archive; Skip names why no usable archive is present.
export type Resolution = {ready: Bool, reason: Str, inputs: Inputs}

proc empty_inputs() -> Inputs {
  Inputs(archive: "")
}

proc chosen(name: Str, fallback: Str) -> Str {
  let given = env.get_or(name, "") ?? ""
  if given != "" { given } else { fallback }
}

## Resolve the packaged XFX archive that ships integrations/xd and xd/xd.xsh.
export proc discover() -> Result[Resolution, Error] {
  let home = env.get_or("HOME", "") ?? ""
  let chosen_path = chosen("XFX_REAL_ARTIFACT", f"{home}/repos/xfx/out/xfx-darwin-arm64.tar.xz")
  if !(fp"{chosen_path}".is_file() ?? false) {
    return Ok(Resolution(ready: false,
      reason: f"no packaged XFX archive at {chosen_path} (set XFX_REAL_ARTIFACT to a release built with XD delegation)",
      inputs: empty_inputs()))
  }
  let listed = run.capture --text --timeout=120s tar -tJf $chosen_path
  if !listed.status.ok {
    return Ok(Resolution(ready: false,
      reason: f"the packaged XFX archive {chosen_path} cannot be listed: {listed.stderr.trim()}",
      inputs: empty_inputs()))
  }
  var adapter = false
  var xd_module = false
  var runner = false
  for line in listed.stdout.split("\n") {
    let name = line.trim()
    if name == "integrations/xd/src/xd_delegate_cmd.xsh" { adapter = true }
    if name == "xd/xd.xsh" { xd_module = true }
    if name == "src/entry_subagent.xsh" { runner = true }
  }
  if !adapter or !xd_module or !runner {
    return Ok(Resolution(ready: false,
      reason: f"the packaged XFX archive {chosen_path} does not ship integrations/xd and xd/xd.xsh; the bridge-free witness needs a release built with the packaged XD delegation adapter",
      inputs: empty_inputs()))
  }
  Ok(Resolution(ready: true, reason: "", inputs: Inputs(archive: chosen_path)))
}
