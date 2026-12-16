##! Disposable differential driver; Python docstrings are explicit fixture metadata.
use source_comments as lexical
use prose_pointers as pointers
use markdown_links as links
use report

proc main() -> Result[Int, Error] {
  let root = Path(args[0])
  var findings: List[links.Finding] = []
  for file in args[1..] {
    let text = fp"{root}/{file}".read_text()?
    let explicit = if file == "a.py" { [pointers.Comment(line: 1, text: "Refer to chapter 11 and CUSTOM.")] } else { [] }
    findings = findings + pointers.check(file, lexical.comments(file, text) + explicit, rx"(?iu)\b(?:CUSTOM|Phase\s+2)\b")
  }
  report.emit(findings, args.len() - 1, report.Options(quiet: true, verbose: false, json_lines: true))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"{error.message}"
    exit 2
  }
}
