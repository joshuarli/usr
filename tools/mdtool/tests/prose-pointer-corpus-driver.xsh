##! Disposable source-only corpus driver for pointer parity.
use pointer_audit as pointers
use report

proc main() -> Result[Int, Error] {
  let root = Path(args[0])
  let paths = Path(args[1]).read_text()?.lines()
  let selected = Path(args[2]).read_text()?.lines()
  let out: List[pointers.Source] = collect {
    for path in selected {
      yield pointers.Source(file: path, text: fp"{root}/{path}".read_text()?, explicit: [])
    }
  }
  report.emit(pointers.check(out, paths, [])?, selected.len(), report.Options(quiet: true, verbose: false, json_lines: true))
}
match main() {
  Ok(status) => exit status
  Err(error) => {
    eprint f"{error.message}"
    exit 2
  }
}
