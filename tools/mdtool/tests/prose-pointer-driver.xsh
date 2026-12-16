##! Disposable driver with the exact decoded spans of the differential fixture.
use prose_pointers as pointers
use report

let rows: List[pointers.Comment] = [
  {line: 3, text: " Phase 1: parse the input."},
  {line: 4, text: " Apple M1 hosts differ."},
  {line: 5, text: " TODO: drop this in Phase 2 of the rollout."},
  {line: 6, text: " Hosts are limited per RFC 1034"},
  {line: 7, text: " section 3.1, so trim."},
  {line: 8, text: " See section 2.1."},
  {line: 10, text: " “section 12” is a quotation."},
  {line: 12, text: " See ISO 5. Ordinary section 5 remains local."},
  {line: 1, text: "Refer to chapter 11 and CUSTOM."},
]
let rust: List[pointers.Comment] = [
  {line: 2, text: " See section 4."},
  {line: 4, text: " RFC 7523 (§2.1); it implements §2.2. "},
]
let labels = rx"(?iu)\b(?:CUSTOM|Phase\s+2)\b"
let findings = pointers.check("a.py", rows, labels) + pointers.check("b.rs", rust, labels)
match report.emit(findings, 2, report.Options(quiet: true, verbose: false, json_lines: true)) {
  Ok(code) => exit code
  Err(error) => { eprint f"{error.message}"; exit 2 }
}
