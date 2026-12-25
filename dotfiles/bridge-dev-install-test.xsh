##! Installing the development packages of the bridge's Pi adapter, with a fake npm.

use xsh_test

type Lab = {root: Path, checkout: Path, runtime: Path}

const CASES = ["the-installed-runtime-is-linked", "the-data-directory-has-a-default", "a-correct-link-is-kept", "a-real-directory-is-refused", "a-missing-runtime-is-reported"]
const PACKAGES = "@earendil-works/pi-coding-agent@1.10.0 pi-subagents@0.90.0 yaml@2.8.3 @types/node@26.6.6 tsrs@0.22.0-ts7.1.0-beta"

let source = p"tools/subagent-bridge".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc new_lab(name: Str) -> Result[Lab, Error] {
  let root = temp / name
  let checkout = root / "checkout"
  for directory in [checkout, root / "home", root / "bin"] { directory.mkdir()? }
  for name in ["dev-install.sh", "package.json"] { (source / name).copy(to: checkout / name)? }
  xsh_test.write_exec(root / "bin/npm", f"#!/bin/sh\nprintf '%s\\n' \"$*\" >'{root}/npm'\n")?
  Ok(Lab(root:, checkout:, runtime: root / "data/pi-runtime/current/node_modules"))
}

proc install(lab: Lab, data = true) -> Result[xsh_test.Run, Error] {
  let given: Map[Str] = {HOME: f"{lab.root}/home", PATH: f"{lab.root}/bin:/usr/bin:/bin"}
  # /bin/sh rather than the first sh of PATH: a user's shell shim may rewrite XDG variables.
  xsh_test.exec(["/bin/sh", f"{lab.checkout}/dev-install.sh"], lab.checkout, overlay: if data { given.set("XDG_DATA_HOME", f"{lab.root}/data") } else { given },
                drop: if data { [] } else { ["XDG_DATA_HOME"] })
}

proc linked(lab: Lab, runtime: Path, ran: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(ran.err, ran.code, 0)?
  xsh_test.same("the link", (lab.checkout / "node_modules").readlink()?.display(), runtime.display())?
  xsh_test.same("npm", (lab.root / "npm").read_text()?.trim(), f"install --global --prefix {lab.checkout}/.dev --no-audit --no-fund {PACKAGES}")
}

proc refused(lab: Lab, ran: xsh_test.Run, reason: Str) -> Result[Unit, Error] {
  xsh_test.same_int("status", ran.code, 1)?
  xsh_test.has("reason", ran.err, reason)?
  xsh_test.expect(!(lab.root / "npm").exists()?, "npm was called")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let lab = new_lab(name)?
  let link = lab.checkout / "node_modules"
  match name {
    "the-installed-runtime-is-linked" => {
      lab.runtime.mkdir()?
      linked(lab, lab.runtime, install(lab)?)
    }
    "the-data-directory-has-a-default" => {
      let runtime = lab.root / "home/.local/share/pi-runtime/current/node_modules"
      runtime.mkdir()?
      linked(lab, runtime, install(lab, data: false)?)
    }
    "a-correct-link-is-kept" => {
      lab.runtime.mkdir()?
      run ln -s ${lab.runtime} $link
      linked(lab, lab.runtime, install(lab)?)
    }
    "a-real-directory-is-refused" => {
      link.mkdir()?
      refused(lab, install(lab)?, "is not the usual runtime symlink")
    }
    "a-missing-runtime-is-reported" => {
      refused(lab, install(lab)?, "run sh sync first")?
      xsh_test.expect(!link.exists()?, "a link was made")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
