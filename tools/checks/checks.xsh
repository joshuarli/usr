##! `sync check`: plans and runs the repository checks. See docs/development.md.

use check_driver as driver

error EntryError = Usage

proc run_entry() -> Result[Int, Error] {
  let script = process.script_path()?.resolve()?
  let root = script.dirname().dirname().dirname()
  let code = cd (root) { driver.drive(args, root, driver.terminal())? }?
  Ok(code)
}

match run_entry() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"{failure.message}"
    exit 1
  }
}
