##! Report the same ordered findings in each mdtool output format.

use markdown_links as links

## Output controls shared by the ordinary Markdown links pilot.
export type Options = {quiet: Bool, verbose: Bool, json_lines: Bool}

type FindingKey = {a_file: Str, b_line: Int, c_col: Int, d_code: Str, e_target: Str}

pure finding_key(item: links.Finding) -> FindingKey {
  {a_file: item.file, b_line: item.line, c_col: item.col, d_code: item.code, e_target: item.target}
}

pure severity_rank(severity: Str) -> Int {
  if severity == "error" { 0 } else if severity == "warn" { 1 } else { 2 }
}

type FindingGroup = {severity: Str, code: Str, message: Str, targets: Map[List[links.Finding]], count: Int}

type GroupKey = {a_severity: Int, b_code: Str, c_message: Str}

pure group_key(row: FindingGroup) -> GroupKey {
  {a_severity: severity_rank(row.severity), b_code: row.code, c_message: row.message}
}

proc grouped(findings: List[links.Finding]) {
  var groups: Map[FindingGroup] = {}
  for item in findings {
    let id = item.severity + "\0" + item.code + "\0" + item.message
    var bucket = groups.get(id) ?? {severity: item.severity, code: item.code, message: item.message, targets: {}, count: 0}
    let items = bucket.targets.get(item.target) ?? []
    bucket.targets = bucket.targets.set(item.target, items + [item])
    bucket.count += 1
    groups = groups.set(id, bucket)
  }

  var hidden = 0
  let ordered = [groups[id] for id in groups.keys()] |> sort-by(group_key) |> collect()
  for bucket in ordered {
    print f"{bucket.severity} {bucket.code} {bucket.message} ({bucket.count})"
    for target in bucket.targets.keys() |> sort() {
      let items = bucket.targets[target]
      var files: List[Str] = []
      var locations: Map[List[Str]] = {}
      for item in items[..if items.len() > 8 { 8 } else { items.len() }] {
        if item.file not in locations { files = files + [item.file] }
        let previous = locations.get(item.file) ?? []
        locations = locations.set(item.file, previous + [f"{item.line}:{item.col}"])
      }

      var location_text = [file + ":" + locations[file].join(",") for file in files].join("; ")
      if items.len() > 8 {
        let omitted = items.len() - 8
        location_text += f"; +{omitted} occurrences"
        hidden += omitted
      }

      print f"  {target} — {location_text}"
    }
  }

  if hidden > 0 { print f"{hidden} locations omitted; use --verbose or --json for all locations" }
}

proc json_row(item: links.Finding) -> Result[Str, Error] {
  let fields = [
    "\"code\": " + json.encode(item.code)?,
    "\"severity\": " + json.encode(item.severity)?,
    "\"file\": " + json.encode(item.file)?,
    f"\"line\": {item.line}",
    f"\"col\": {item.col}",
    "\"message\": " + json.encode(item.message)?,
    "\"target\": " + json.encode(item.target)?,
  ]
  Ok("{" + fields.join(", ") + "}")
}

## Render findings and return the established exit status (errors alone fail).
export proc emit(findings: List[links.Finding], total_files: Int, opts: Options) -> Result[Int, Error] {
  emit_with_summary(findings, total_files, opts, "")
}

## Emit the shared report with an optional command-specific summary suffix.
export proc emit_with_summary(findings: List[links.Finding], total_files: Int, opts: Options, extra: Str) -> Result[Int, Error] {
  let ordered = findings |> sort-by(finding_key) |> collect()
  if opts.json_lines {
    for item in ordered { print json_row(item)? }
  } else if opts.verbose {
    for item in ordered {
      print f"{item.file}:{item.line}:{item.col}: {item.severity} {item.code} {item.message}: {item.target}"
    }
  } else {
    grouped(ordered)
  }
  var errors = 0
  var warnings = 0
  var notes = 0
  var files: Map[Bool] = {}
  for item in ordered {
    files = files.set(item.file, true)
    if item.severity == "error" { errors += 1 } else if item.severity == "warn" { warnings += 1 } else { notes += 1 }
  }
  if !opts.quiet {
    eprint f"{ordered.len()} findings ({errors} errors, {warnings} warnings, {notes} notes); files checked: {total_files}, files with findings: {files.len()}{extra}"
  }
  Ok(if errors > 0 { 1 } else { 0 })
}
