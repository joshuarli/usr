##! Resolves the inputs of the replacement-configuration qualification: the XFX and XD checkouts,
##! the pinned XFX archive for this host, XFX's XMCP modules and the pinned runtime cache.
##! Environment overrides (XFX_SRC, XD_SRC, XFX_REAL_ARTIFACT, XFX_MODULES, XFX_XD_RUNTIME_CACHE,
##! SYNC_XSH_CACHE, XDG_CACHE_HOME) win; otherwise the local checkouts and caches under $HOME are used.

## The resolved inputs of one replacement-configuration qualification run.
export type Inputs = {xfx_src: Str, xd_src: Str, artifact: Str, modules: Str, cache: Str}

## Ready carries the resolved inputs; Skip names the absent checkout, archive or host so a host without
## them reports a skip rather than a failure.
export type Resolution = {ready: Bool, reason: Str, inputs: Inputs}

proc empty_inputs() -> Inputs {
  Inputs(xfx_src: "", xd_src: "", artifact: "", modules: "", cache: "")
}

proc chosen(name: Str, fallback: Str) -> Str {
  let given = env.get_or(name, "") ?? ""
  if given != "" { given } else { fallback }
}

proc host_asset() -> Result[Str?, Error] {
  let host = system.uname()?
  if host.sysname == "Darwin" and host.machine == "arm64" { return Ok("xfx-darwin-arm64.tar.xz") }
  if host.sysname == "Linux" and host.machine == "x86_64" { return Ok("xfx-linux-x64.tar.xz") }
  if host.sysname == "Linux" and host.machine in ["aarch64", "arm64"] { return Ok("xfx-linux-arm64.tar.xz") }
  Ok(null)
}

proc module_candidates(xfx: Str, home: Str) -> Result[List[Str], Error] {
  var candidates: List[Str] = [f"{xfx}/modules"]
  let buildlib_cache = f"{xfx}/.work/tmp/x3-modules-cache/buildlib-xsh"
  if (fp"{buildlib_cache}").is_dir() ?? false {
    let names = [entry.name for entry in fs.children(fp"{buildlib_cache}")?] |> sort
    for name in names {
      if name.starts_with("buildlib-") { candidates += [f"{buildlib_cache}/{name}/modules"] }
    }
  }
  let buildlib_home = f"{home}/.local/share/buildlib/cache/xfx"
  if (fp"{buildlib_home}").is_dir() ?? false {
    let names = [entry.name for entry in fs.children(fp"{buildlib_home}")?] |> sort
    for name in names {
      candidates += [f"{buildlib_home}/{name}/modules"]
    }
  }
  Ok(candidates)
}

## Resolve the checkouts, the pinned archive for this host, the XMCP module tree and the runtime cache.
export proc discover() -> Result[Resolution, Error] {
  let home = env.get("HOME")?
  let asset = host_asset()?
  if asset == null {
    let host = system.uname()?
    return Ok(Resolution(ready: false, reason: f"unsupported XSH host: {host.sysname} {host.machine}", inputs: empty_inputs()))
  }
  let xfx_text = chosen("XFX_SRC", f"{home}/repos/xfx")
  let xd_text = chosen("XD_SRC", f"{home}/repos/laputa-systems/xd")
  let xfx_driver = (fp"{xfx_text}" / "integrations/xd/src/xd_driver.xsh").is_file() ?? false
  let xd_runtime = (fp"{xd_text}" / "xd/runtime.xsh").is_file() ?? false
  if !xfx_driver or !xd_runtime {
    return Ok(Resolution(ready: false,
      reason: f"the XFX and XD checkouts are required (looked at {xfx_text} and {xd_text}; set XFX_SRC and XD_SRC)",
      inputs: empty_inputs()))
  }
  let archive = f"{xfx_text}/out/{asset}"
  let artifact_text = chosen("XFX_REAL_ARTIFACT", archive)
  if !((fp"{artifact_text}").is_file() ?? false) {
    return Ok(Resolution(ready: false,
      reason: f"the pinned XFX archive is required (looked at {artifact_text}; set XFX_REAL_ARTIFACT)",
      inputs: empty_inputs()))
  }
  let xfx = fp"{xfx_text}".resolve()?
  let xd = fp"{xd_text}".resolve()?
  let artifact = fp"{artifact_text}".resolve()?
  let given_modules = chosen("XFX_MODULES", "")
  var modules = ""
  if given_modules != "" {
    modules = fp"{given_modules}".resolve()?.display()
  } else {
    for candidate in module_candidates(xfx.display(), home)? {
      if (fp"{candidate}" / "mcp.xsh").is_file() ?? false {
        modules = candidate
        break
      }
    }
  }
  var cache = chosen("XFX_XD_RUNTIME_CACHE", "")
  if cache == "" { cache = chosen("SYNC_XSH_CACHE", "") }
  if cache == "" { cache = f"{chosen("XDG_CACHE_HOME", f"{home}/.cache")}/usr-xsh" }
  Ok(Resolution(ready: true, reason: "",
    inputs: Inputs(xfx_src: xfx.display(), xd_src: xd.display(), artifact: artifact.display(), modules: modules, cache: cache)))
}
