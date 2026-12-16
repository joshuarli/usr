##! Disposable full-pointer differential driver.
use pointer_audit as pointers
use prose_pointers as prose
use report

proc main() -> Result[Int, Error] {
  let root = Path(args[0])
  let labels = if args[1] == "invalid" { ["["] } else { ["CUSTOM", r"Phase\s+2"] }
  var sources: List[pointers.Source] = []
  for file in args[2..] {
    if !prose.eligible(file) { continue }
    let text = fp"{root}/{file}".read_text()?
    let explicit = if file == "a.py" { [prose.Comment(line: 1, text: "Refer to docs/guide.rst chapter 11 and CUSTOM.")] } else { [] }
    sources = sources + [pointers.Source(file:, text:, explicit:)]
  }
  report.emit(pointers.check(sources, args[2..], labels)?, args.len() - 2,
    report.Options(quiet: true, verbose: false, json_lines: true))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
