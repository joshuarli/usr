##! Disposable differential driver for generic RST references.
use rst_anchors as rst
use rst_references as refs
use report

proc main() -> Result[Int, Error] {
  let text = Path(args[0]).read_text()?
  let scan = rst.scan(text)
  let headings = rst.headings(text)
  report.emit(refs.check("sample.rst", scan.clean, [heading.title for heading in headings.headings]), 1,
    report.Options(quiet: true, verbose: false, json_lines: true))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"{error.message}"
    exit 2
  }
}
