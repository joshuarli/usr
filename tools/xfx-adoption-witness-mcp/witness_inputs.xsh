##! Resolves the inputs of the bridge-free witness MCP fixture: the XD checkout and an XFX executable
##! (XFX_EXEC, an XFX_REAL_ARTIFACT archive, or xfx on PATH). Environment overrides (XD_SRC, XFX_EXEC,
##! XFX_REAL_ARTIFACT) win; otherwise the local XD checkout under $HOME and xfx on PATH are used.

## The resolved inputs of one witness fixture run.
export type Inputs = {xd_src: Str}

## Ready carries the resolved inputs; Skip names the absent checkout or executable so a host without
## them reports a skip rather than a failure.
export type Resolution = {ready: Bool, reason: Str, inputs: Inputs}

proc empty_inputs() -> Inputs {
  Inputs(xd_src: "")
}

proc chosen(name: Str, fallback: Str) -> Str {
  let given = env.get_or(name, "") ?? ""
  if given != "" { given } else { fallback }
}

## Resolve the XD checkout and the XFX executable the fixture drives.
export proc discover() -> Result[Resolution, Error] {
  let home = env.get_or("HOME", "") ?? ""
  let xd_text = chosen("XD_SRC", f"{home}/repos/laputa-systems/xd")
  let xd_ok = ((fp"{xd_text}" / "xd.xsh").is_file() ?? false) and ((fp"{xd_text}" / "xd/runtime.xsh").is_file() ?? false)
  if !xd_ok {
    return Ok(Resolution(ready: false,
      reason: f"the XD checkout is required (looked at {xd_text}; set XD_SRC)",
      inputs: empty_inputs()))
  }
  let given_exec = env.get_or("XFX_EXEC", "") ?? ""
  var have_xfx = given_exec != ""
  if !have_xfx {
    let artifact = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
    if artifact != "" and ((fp"{artifact}").is_file() ?? false) { have_xfx = true }
  }
  if !have_xfx {
    match process.which("xfx") {
      Ok(_) => have_xfx = true
      Err(_) => {}
    }
  }
  if !have_xfx {
    return Ok(Resolution(ready: false,
      reason: "no XFX executable (set XFX_EXEC, XFX_REAL_ARTIFACT, or put xfx on PATH)",
      inputs: empty_inputs()))
  }
  let xd = fp"{xd_text}".resolve()?
  Ok(Resolution(ready: true, reason: "", inputs: Inputs(xd_src: xd.display())))
}
