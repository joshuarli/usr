use xsh_test

type Rejection = {name: Str, license: Str}

let source = p".".resolve()?
let notice_script = fp"{source}/tools/usr-hook/notices.xsh"
let module_path = fp"{source}/tools/usr-hook".display()
let xsh = applet.current_exe()?
let adapter_dir = fs.tempdir()?
let adapter_file = fp"{adapter_dir.host_path()?}/notices-adapter.xsh"
const adapter = r"""use notices

proc fail_message(message: Str) -> Int {
  match io.write_stderr(message + "\n") {
    Ok(_) => 0
    Err(_) => 1
  }
}

let mode = args[0]
if mode == "order" {
  let root = Path(args[1])
  let crates = [
    notices.Crate(name: "zeta", version: "1.0.0", license: "MIT", directory: fp"{root}/zeta"),
    notices.Crate(name: "alpha", version: "1.0.0", license: "Unlicense OR MIT", directory: fp"{root}/alpha"),
  ]
  match notices.render(crates, "musl notice\n") {
    Ok(text) => {
      match io.write_stdout(text) {
        Ok(_) => exit 0
        Err(_) => exit 1
      }
    }
    Err(failure) => exit fail_message(failure.message)
  }
}
if mode == "reject" {
  let crate = notices.Crate(name: args[1], version: "1.0.0", license: args[2], directory: Path(args[3]))
  match notices.render([crate], "musl\n") {
    Ok(_) => {
      let _ = io.write_stderr("unexpected success\n")
      exit 1
    }
    Err(failure) => exit fail_message(failure.message)
  }
}
exit 2
"""
adapter_file.write(adapter)

proc run_adapter(argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([xsh.display(), adapter_file.display()] + argv, source,
                overlay: xsh_test.single("XSH_MODULE_PATH", module_path), limit: 60s)
}

proc temporary_directory() -> Result[Path, Error] {
  let scratch = fs.tempdir()?
  Ok(scratch.host_path()?.resolve()?)
}

proc render_order() -> Result[Unit, Error] {
  let root = temporary_directory()?
  fp"{root}/zeta".mkdir()?
  fp"{root}/zeta/LICENSE-MIT".write("zeta notice\n")?
  fp"{root}/alpha".mkdir()?
  fp"{root}/alpha/LICENSE-MIT".write("alpha notice\n")?
  let result = run_adapter(["order", root.display()])?
  xsh_test.same_int(f"adapter: {result.err}", result.code, 0)?
  let alpha = "alpha 1.0.0 (Unlicense OR MIT, used under MIT)\n\nalpha notice"
  let zeta = "zeta 1.0.0 (MIT, used under MIT)\n\nzeta notice"
  let alpha_at = result.out.find(alpha) ?? -1
  let zeta_at = result.out.find(zeta) ?? -1
  xsh_test.expect(alpha_at >= 0, f"missing alpha notice section in {json.encode(result.out)?}")?
  xsh_test.expect(zeta_at >= 0, f"missing zeta notice section in {json.encode(result.out)?}")?
  xsh_test.expect(alpha_at < zeta_at, f"alpha section did not precede zeta section in {json.encode(result.out)?}")?
  xsh_test.has("Rust standard library", result.out, "Rust standard library")?
  xsh_test.expect(result.out.ends_with("musl notice\n"), f"expected musl section at the end, got {json.encode(result.out)?}")
}

proc reject_license(name: Str, license: Str) -> Result[Unit, Error] {
  let root = temporary_directory()?
  let directory = fp"{root}/{name}"
  directory.mkdir()?
  fp"{directory}/LICENSE-MIT".write("license notice\n")?
  let result = run_adapter(["reject", name, license, directory.display()])?
  xsh_test.same_int(f"{license}: {result.out}", result.code, 0)?
  xsh_test.same(f"reject {license}", result.err, f"{name} 1.0.0 does not offer MIT alone: {license}\n")
}

proc reject_licenses() -> Result[Unit, Error] {
  let cases = [
    Rejection(name: "c10", license: "Apache-2.0"),
    Rejection(name: "c35", license: "(MIT OR Apache-2.0) AND Unicode-3.0"),
    Rejection(name: "c5", license: "MIT-0"),
    Rejection(name: "c0", license: ""),
  ]
  for item in cases {
    reject_license(item.name, item.license)?
  }
  Ok()
}

proc reject_missing_license() -> Result[Unit, Error] {
  let root = temporary_directory()?
  let directory = fp"{root}/bare"
  directory.mkdir()?
  let result = run_adapter(["reject", "bare", "MIT OR Apache-2.0", directory.display()])?
  xsh_test.same_int(f"missing license: {result.out}", result.code, 0)?
  xsh_test.same("missing LICENSE-MIT", result.err,
                f"bare 1.0.0 has no readable LICENSE-MIT: [Errno 2] No such file or directory: '{directory}/LICENSE-MIT'\n")
}

proc checked_in_notices() -> Result[Unit, Error] {
  let result = xsh_test.exec([xsh.display(), notice_script.display(), "--check"], source, limit: 120s)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("check stdout", result.out, "")
}

proc reject_unknown_arguments() -> Result[Unit, Error] {
  for argv in [["--bogus"], ["--check", "--extra"], ["unexpected"]] {
    let label = argv.join(" ")
    let result = xsh_test.exec([xsh.display(), notice_script.display()] + argv, source, limit: 30s)?
    xsh_test.same_int(f"{label}: {result.err}", result.code, 2)?
    xsh_test.same(f"{label} stdout", result.out, "")?
    xsh_test.same(f"{label} stderr", result.err, "usage: notices.xsh [--check]\n")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "includes-each-crate-license-text-in-name-order" => render_order()
    "rejects-a-crate-that-does-not-offer-mit-alone" => reject_licenses()
    "rejects-a-crate-without-license-mit" => reject_missing_license()
    "rejects-unknown-arguments" => reject_unknown_arguments()
    "checked-in-notices-match-cargo-lock" => {
      match process.which("cargo") {
        Err(_) => {
          print "SKIP checked-in-notices-match-cargo-lock: cargo is not installed"
          Ok()
        }
        Ok(_) => checked_in_notices()
      }
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "includes-each-crate-license-text-in-name-order", "rejects-a-crate-that-does-not-offer-mit-alone",
  "rejects-a-crate-without-license-mit", "rejects-unknown-arguments", "checked-in-notices-match-cargo-lock",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
