##! Compose all four documentation pointer rules without reading the repository.

use markdown_links as links
use metadata
use pointer_docs
use prose_pointers
use source_comments

## Bounded source bytes and explicit docstring facts supplied by the caller.
export type Source = {file: Str, text: Str, explicit: List[prose_pointers.Comment]}

error PointerError = InvalidLabel(message: Str)

## Compile the requested label alternatives; a malformed regex is an input error.
export pure label_pattern(labels: List[Str]) -> Result[Regex?, Error] {
  if labels.is_empty() { return Ok(null) }
  match regex.compile(r"(?iu)\b(?:" + labels.join("|") + r")\b") {
    Ok(value) => Ok(value)
    Err(problem) => Err(PointerError.InvalidLabel("invalid --label expression: " + problem.message))
  }
}

## Check all pointer rules; the caller owns scope, inventory, and final report.
## Preserve repeat occurrences and file ordering; the shared reporter sorts findings.
export pure check(sources: List[Source], paths: List[Str], labels: List[Str]) -> Result[List[links.Finding], Error] {
  let custom = label_pattern(labels)?
  let inventory = pointer_docs.index_paths(paths)
  var findings: List[links.Finding] = []
  var seen: Map[Bool] = {}
  for item in sources {
    if item.file in seen or ! prose_pointers.eligible(item.file) { continue }
    seen = seen.set(item.file, true)
    let comments = source_comments.comments(item.file, item.text)? + item.explicit
    for block in prose_pointers.blocks(comments) {
      findings = findings + pointer_docs.documentation(
        metadata.Docstring(path: item.file, line: block.line, text: block.text),
        inventory,
      )
    }

    findings = findings + prose_pointers.check(item.file, comments, custom)
  }

  Ok(findings)
}
