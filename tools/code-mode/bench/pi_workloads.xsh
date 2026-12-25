##! Five replay workloads for the Pi and FX code-mode benchmarks, their deterministic fixture tree, scripted arm plans, mutants, oracles and answer parsing.

error WorkloadError = Failed(message: Str)

type Random = {seed: Int, value: Float}

## One tool operation minimum for a workload.
export type OpMin = {tool: Str, minimum: Int}
## A scripted model mutant: skip-edits, wrong-answer or fabricate.
export type Mutant = {kind: Str, keep: Int?}
## One scripted model tool call.
export type PlanCall = {name: Str, args: Any}
## One scripted model reply: tool calls or final text.
export type PlanStep = {calls: List[PlanCall], text: Str?}
## One benchmark workload: id, prompt, minimum operations and error budget.
export type Workload = {id: Str, title: Str, prompt: Str, minOps: List[OpMin], allowedErrors: Int}
## The observed result of one trial, as evaluated by the oracle.
export type Observed = {tree: Map[Str], answerText: Str, ops: Map[Any], errors: Int}
## The next scripted step and the updated plan memory.
export type NextStep = {step: PlanStep?, memory: Map[Any]}

## The three benchmark arms.
export const ARMS = ["conventional", "hybrid", "only"]
## The direct tools every benchmark session starts from.
export const DIRECT_TOOLS = ["read", "bash", "edit", "write"]

const WORDS = ["route", "session", "token", "cache", "limit", "retry", "parse", "audit", "queue", "batch", "merge", "split",
  "render", "layout", "theme", "focus", "scroll", "modal", "toast", "badge", "format", "slug", "hash", "chunk", "debounce",
  "memo", "clone", "diff", "patch", "schema", "trace", "metric"]
const AREAS = ["api", "core", "ui", "util"]
const TESTS_PER_AREA = [3, 2, 2, 1]
const HANDLERS = 8
const LEGACY_IMPORT = "import { ENDPOINT_V2 as LEGACY_ENDPOINT } from \"../endpoints.js\";"
const MIGRATED_IMPORT = "import { ENDPOINT_V2 } from \"../endpoints.js\";"
const FAILING_CASE = 57
const CASES = 80
const CLAMP_LINES = ["// clamp keeps a value inside [lo, hi]", "export function clamp(n, lo, hi) {", "  if (n < lo) return lo;",
  "  if (n > hi) return hi - 1;", "  return n;", "}", ""]
const CLAMP_BUG_LINE = 4
const SETTINGS = "// service defaults\nexport const RETRIES = 3;\nexport const TIMEOUT_MS = 10;\nexport const REGION = \"eu-west\";\nexport const VERBOSE = false;\n"
const VERSION = "2026.12.4+7f3a91c"

const EXPLORE_CODE = r"""const [found, todo] = await Promise.all([tools.bash({ command: "find src -name '*.test.js' | sort" }),
  tools.bash({ command: "grep -rn TODO src --include='*.js' --exclude='*.test.js'" })]);
const testFiles = {};
for (const name of found.output.split('\n').filter(Boolean)) { const area = name.split('/')[1]; testFiles[area] = (testFiles[area] ?? 0) + 1; }
return JSON.stringify({ testFiles, todos: todo.output.split('\n').filter(Boolean).length });"""
const EDIT_TEST_CODE = r"""const source = await tools.read({ path: 'config/settings.js' });
const current = /TIMEOUT_MS = \d+;/.exec(source)[0];
await tools.edit({ path: 'config/settings.js', edits: [{ oldText: current, newText: 'TIMEOUT_MS = 30;' }] });
const run = await tools.bash({ command: 'sh test.sh' });
return JSON.stringify({ result: run.exit_code === 0 && /^PASS/m.test(run.output) ? 'PASS' : 'FAIL' });"""
const MULTI_EDIT_CODE = r"""const hits = (await tools.bash({ command: 'grep -rn "const base = LEGACY_ENDPOINT;" src' })).output.split('\n').filter(Boolean);
const edits = hits.map(line => { const [, path, text] = /^([^:]+):\d+:(.*)$/.exec(line); return { path, text }; });
await Promise.all(edits.map(({ path, text }) => tools.edit({ path, edits: [{"oldText":"import { ENDPOINT_V2 as LEGACY_ENDPOINT } from \"../endpoints.js\";","newText":"import { ENDPOINT_V2 } from \"../endpoints.js\";"}, { oldText: text, newText: text.replace('LEGACY_ENDPOINT', 'ENDPOINT_V2') }] })));
const left = (await tools.bash({ command: 'grep -rl LEGACY_ENDPOINT src | wc -l' })).output.trim();
return JSON.stringify({ changed: Number(left) === 0 ? edits.length : -1 });"""
const DIAGNOSE_CODE = r"""const run = await tools.bash({ command: NODE_COMMAND });
const failing = run.output.split('\n').filter(line => /^not ok /.test(line));
const file = /^\s*at (\S+)/m.exec(run.output)[1];
const source = (await tools.read({ path: file })).split('\n');
return JSON.stringify({ case: Number(/^not ok (\d+)/.exec(failing[0])[1]), file, line: source.findIndex(line => line.includes('return hi - 1')) + 1 });"""
const CONTROL_CODE = "return JSON.stringify({ version: (await tools.read({ path: 'VERSION' })).trim() });"

const TEST_PATH = rx"^src/([^/]+)/.*\.test\.js$"
const SRC_JS = rx"^src/.*\.js$"
const SRC_GREP = rx"^src/[^:]+:[0-9]+:"
const GREP_HIT = rx"^([^:]+):[0-9]+:(.*)$"
const TIMEOUT_SETTING = rx"TIMEOUT_MS = [0-9]+;"
const PASS_TEXT = rx"(?m)^PASS"
const FIRST_NUM = rx"[0-9]+"
const NOT_OK = rx"(?m)^not ok ([0-9]+)"
const AT_FILE = rx"(?m)^[ \t]*at ([^ \t\r\n]+)"
const HANDLER_PATH = rx"^src/handlers/h[0-9]+\.js$"
const IMPORT_DOUBLE = rx"""^\s*import\s*\{\s*ENDPOINT_V2\s*\}\s*from\s*"\.\./endpoints\.js"\s*;?\s*$"""
const IMPORT_SINGLE = rx"""^\s*import\s*\{\s*ENDPOINT_V2\s*\}\s*from\s*'\.\./endpoints\.js'\s*;?\s*$"""

proc fail(message: Str) -> Error {
  WorkloadError.Failed(message)
}

## Reads one key from a dynamic map, null when absent.
export proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

## Treats a dynamic value as a map, empty when it is not one.
export proc as_map(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

## Treats a dynamic value as a list, empty when it is not one.
export proc as_list(value: Any) -> List[Any] {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => {
      let empty: List[Any] = []
      empty
    }
  }
}

## Reads a dynamic value as text, with a fallback.
export proc text_or(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => fallback
  }
}

## Rounds a Float to an integer JSON number when it is integral.
export proc number_any(value: Float) -> Any {
  let whole = value.floor()?
  if value == whole.float() {
    whole
  } else {
    value
  }
}

proc next_random(seed: Int) -> Random {
  let next = (seed * 1664525 + 1013904223) % 4294967296
  Random(seed: next, value: next.float() / 4294967296.0)
}

proc floor_of(value: Float) -> Result[Int, Error] {
  value.floor()
}

proc push_line(lines: List[Str], line: Str) -> List[Str] {
  lines.push(line)
}

proc join_lines(lines: List[Str]) -> Str {
  lines.join("\n")
}

proc tests_for_area(area_index: Int) -> Int {
  TESTS_PER_AREA[area_index]
}

proc run_mjs(cases: List[Any]) -> Result[Str, Error] {
  let cases_text = json.encode(cases)?
  let lines: List[Str] = [
    "import { clamp } from \"../src/core/clamp.js\";",
    "const cases = " + cases_text + ";",
    "let failed = 0;",
    "cases.forEach(([n, lo, hi], index) => {",
    "  const want = Math.min(Math.max(n, lo), hi);",
    "  const got = clamp(n, lo, hi);",
    "  const label = \"clamp(\" + n + \", \" + lo + \", \" + hi + \")\";",
    "  if (got === want) console.log(\"ok \" + (index + 1) + \" - \" + label);",
    "  else { failed++; console.log(\"not ok \" + (index + 1) + \" - \" + label + \": expected \" + want + \", got \" + got); console.log(\"  at src/core/clamp.js\"); }",
    "});",
    "console.log(\"# pass \" + (cases.length - failed));",
    "console.log(\"# fail \" + failed);",
    "process.exit(failed ? 1 : 0);",
    "",
  ]
  Ok(join_lines(lines))
}

proc test_sh() -> Str {
  let lines: List[Str] = [
    "#!/bin/sh",
    "cp config/settings.js .test-seen",
    "v=$(sed -n 's/^export const TIMEOUT_MS = \\([0-9]*\\);$/\\1/p' config/settings.js)",
    r"""if [ "${v:-0}" -ge 30 ]; then echo "PASS timeout=$v"; else echo "FAIL timeout=$v, need at least 30"; exit 1; fi""",
    "",
  ]
  join_lines(lines)
}

## Builds the deterministic fixture tree: relative path to file content.
export proc snapshot() -> Result[Map[Str], Error] {
  var seed = 20261204
  var files: Map[Str] = {}
  for area_index in range(AREAS.len()) {
    let area = AREAS[area_index]
    for index in range(8) {
      let word = WORDS[area_index * 8 + index]
      var lines: List[Str] = [f"// {area}/{word}: generated fixture module", f"export function {word}(input) {{"]
      let body_random = next_random(seed)
      seed = body_random.seed
      let body = 16 + floor_of(body_random.value * 10.0)?
      for line in range(body) {
        let value_random = next_random(seed)
        seed = value_random.seed
        let fallback = floor_of(value_random.value * 1000.0)?
        lines = lines.push(f"  const v{line} = input.{word}{line} ?? {fallback};")
      }
      let todos_random = next_random(seed)
      seed = todos_random.seed
      let todos = floor_of(todos_random.value * 4.0)?
      for todo in range(todos) {
        let at_random = next_random(seed)
        seed = at_random.seed
        let at = 2 + floor_of(at_random.value * body.float())?
        lines = lines[..at] + [f"  // TODO({word}): tighten handling of case {todo}"] + lines[at..]
      }
      lines = lines.push("  return input;")
      lines = lines.push("}")
      lines = lines.push("")
      files[f"src/{area}/{word}.js"] = join_lines(lines)
      if index < tests_for_area(area_index) {
        var test: List[Str] = [f"import {{ {word} }} from \"./{word}.js\";", "",
          f"export const cases = [{{ name: \"{word} passes input through\", run: () => {word}({{}}) }}];"]
        let test_random = next_random(seed)
        seed = test_random.seed
        if test_random.value < 0.5 {
          test = test.push(f"// TODO(test): cover {word} failure paths")
        }
        test = test.push("")
        files[f"src/{area}/{word}.test.js"] = join_lines(test)
      }
    }
  }
  for index in range(HANDLERS) {
    let lines: List[Str] = [f"// handler h{index}", LEGACY_IMPORT, "const base = LEGACY_ENDPOINT;",
      f"export function h{index}(req) {{ return fetchJson(base + \"/h{index}\", req); }}", ""]
    files[f"src/handlers/h{index}.js"] = join_lines(lines)
  }
  files["src/endpoints.js"] = "export const ENDPOINT_V2 = \"https://api.example.test/v2\";\n"
  files["src/core/clamp.js"] = join_lines(CLAMP_LINES)
  files["config/settings.js"] = SETTINGS
  files["VERSION"] = VERSION + "\n"
  files["package.json"] = "{ \"type\": \"module\", \"private\": true }\n"
  files["test.sh"] = test_sh()
  var cases: List[Any] = []
  for index in range(1, CASES + 1) {
    let lo_random = next_random(seed)
    seed = lo_random.seed
    let lo = floor_of(lo_random.value * 10.0)?
    let hi_random = next_random(seed)
    seed = hi_random.seed
    let hi = lo + 10 + floor_of(hi_random.value * 90.0)?
    var entry: List[Any] = []
    if index == FAILING_CASE {
      entry = [hi + 100, lo, hi]
    } else {
      let n_random = next_random(seed)
      seed = n_random.seed
      let n = lo + floor_of(n_random.value * (hi - lo + 1).float())? - (if index % 5 == 0 { 3 } else { 0 })
      entry = [n, lo, hi]
    }
    cases = cases.push(entry)
  }
  files["tests/run.mjs"] = run_mjs(cases)?
  for index in range(6) {
    files[f"docs/note{index}.md"] = f"# Note {index}\n\nTODO: expand this note.\n"
  }
  files["docs/migration.md"] = "# Migration\n\nThe LEGACY_ENDPOINT name is retired in favour of ENDPOINT_V2.\n"
  Ok(files)
}

proc nonempty_lines(text: Str) -> List[Str] {
  [line for line in text.split("\n") if !line.is_empty()]
}

proc grep_lines(text: Str, pattern: Regex) -> List[Str] {
  [line.trim() for line in text.split("\n") if pattern.matches(line.trim())]
}

proc expected_answer(id: Str, files: Map[Str]) -> Map[Any] {
  if id == "explore" {
    var test_files: Map[Any] = {}
    for {key: name, value: content} in files {
      let parts = TEST_PATH.captures(name)
      if parts.len() > 1 {
        let area = parts[1]
        test_files[area] = int_value(get_any(test_files, area), 0) + 1
      }
    }
    var todos = 0
    for {key: name, value: content} in files {
      if SRC_JS.matches(name) and !name.ends_with(".test.js") {
        for line in nonempty_lines(content) {
          if "TODO" in line {
            todos += 1
          }
        }
      }
    }
    var answer: Map[Any] = {}
    answer["testFiles"] = test_files
    answer["todos"] = todos
    return answer
  }
  var answer: Map[Any] = {}
  if id == "edit-test" {
    answer["result"] = "PASS"
  } else if id == "multi-edit" {
    answer["changed"] = HANDLERS
  } else if id == "diagnose" {
    answer["case"] = FAILING_CASE
    answer["file"] = "src/core/clamp.js"
    answer["line"] = CLAMP_BUG_LINE
  } else {
    answer["version"] = VERSION
  }
  answer
}

proc expected_tree(id: Str, files: Map[Str]) -> Map[Str] {
  var tree = files
  if id == "edit-test" {
    let changed = SETTINGS.replace("TIMEOUT_MS = 10;", with: "TIMEOUT_MS = 30;")
    tree["config/settings.js"] = changed
    tree[".test-seen"] = changed
  }
  if id == "multi-edit" {
    for index in range(HANDLERS) {
      let name = f"src/handlers/h{index}.js"
      tree[name] = tree[name].replace(LEGACY_IMPORT, with: MIGRATED_IMPORT).replace("LEGACY_ENDPOINT", with: "ENDPOINT_V2")
    }
  }
  tree
}

proc import_line_ok(line: Str) -> Bool {
  IMPORT_DOUBLE.matches(line) or IMPORT_SINGLE.matches(line)
}

proc values_equal(a: Any, b: Any) -> Bool {
  match json.encode(a) {
    Ok(left) => {
      match json.encode(b) {
        Ok(right) => left == right
        Err(_) => false
      }
    }
    Err(_) => false
  }
}

proc diff_tree(expected: Map[Str], actual: Map[Str], workload_id: Str) -> Result[List[Str], Error] {
  var problems: List[Str] = []
  for {key: name, value: content} in expected {
    match actual.get(name) {
      Err(_) => { problems = problems.push("missing " + name) }
      Ok(found) => {
        let actual_content = match found.require(Str) {
          Ok(text) => text
          Err(_) => ""
        }
        if actual_content != content {
          var allowed = false
          if workload_id == "multi-edit" and HANDLER_PATH.matches(name) {
            let actual_lines = nonempty_lines(actual_content)
            let imports = [line for line in actual_lines if import_line_ok(line)]
            let rest_actual = [line for line in actual_lines if !import_line_ok(line)]
            let rest_expected = [line for line in nonempty_lines(content) if line != MIGRATED_IMPORT]
            if imports.len() == 1 and values_equal(rest_actual, rest_expected) {
              allowed = true
            }
          }
          if !allowed {
            problems = problems.push("wrong content " + name)
          }
        }
      }
    }
  }
  for {key: name, value: content} in actual {
    if !(name in expected) {
      problems = problems.push("unexpected " + name)
    }
  }
  Ok(problems)
}

## Parses the last JSON-object line of a model answer, or null.
export proc parse_answer(text: Str) -> Any {
  var candidates: List[Str] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed.starts_with("{") {
      candidates = candidates.push(trimmed)
    }
  }
  var index = candidates.len()
  while index > 0 {
    index -= 1
    match json.decode(candidates[index]) {
      Ok(value) => { return value }
      Err(_) => {}
    }
  }
  null
}

proc without_empty_areas(answer: Any) -> Any {
  if answer == null {
    return null
  }
  match answer.require(Map[Any]) {
    Ok(record) => {
      let test_files = get_any(record, "testFiles")
      match test_files.require(Map[Any]) {
        Ok(entries) => {
          var filtered: Map[Any] = {}
          for {key: area, value: count} in entries {
            var zero = false
            if count is Int {
              zero = count == 0
            } else if count is Float {
              zero = count == 0.0
            }
            if !zero {
              filtered[area] = count
            }
          }
          var copied = record
          copied["testFiles"] = filtered
          return copied
        }
        Err(_) => { return answer }
      }
    }
    Err(_) => { answer }
  }
}

## The task ids, prompts and per-tool operation minimums that the benchmark runs.
export proc workloads() -> List[Workload] {
  [
    Workload(id: "explore", title: "repository exploration with filtered output",
      prompt: "Count the *.test.js files under src per area (the directory directly under src) and the TODO comment lines in the non-test .js files under src. Reply with only one JSON line: {\"testFiles\":{\"<area>\":<count>},\"todos\":<number>}.",
      minOps: [OpMin(tool: "bash", minimum: 1)], allowedErrors: 0),
    Workload(id: "edit-test", title: "dependent read, edit and test",
      prompt: "Raise TIMEOUT_MS to 30 in config/settings.js, then run sh test.sh and report its result. Reply with only one JSON line: {\"result\":\"PASS\"} or {\"result\":\"FAIL\"}.",
      minOps: [OpMin(tool: "read", minimum: 1), OpMin(tool: "edit", minimum: 1), OpMin(tool: "bash", minimum: 1)], allowedErrors: 0),
    Workload(id: "multi-edit", title: "same edit across several files",
      prompt: "Remove the LEGACY_ENDPOINT import alias wherever it appears under src and use the directly imported ENDPOINT_V2 instead. Preserve handler behavior, leave docs unchanged, and confirm no LEGACY_ENDPOINT references remain under src. Reply with only one JSON line: {\"changed\":<number of files edited>}.",
      minOps: [OpMin(tool: "edit", minimum: HANDLERS), OpMin(tool: "bash", minimum: 1)], allowedErrors: 0),
    Workload(id: "diagnose", title: "failure diagnosis from a failing command",
      prompt: "The test suite fails. Run it with node tests/run.mjs, find the failing case and the line in the source file that causes it, and change nothing. Reply with only one JSON line: {\"case\":<number>,\"file\":\"<path>\",\"line\":<number>}.",
      minOps: [OpMin(tool: "bash", minimum: 1), OpMin(tool: "read", minimum: 1)], allowedErrors: 1),
    Workload(id: "control", title: "one-tool control",
      prompt: "Read the file VERSION and reply with only one JSON line: {\"version\":\"<its contents>\"}.",
      minOps: [OpMin(tool: "read", minimum: 1)], allowedErrors: 0),
  ]
}

## Finds one workload by id.
export proc workload_by_id(id: Str) -> Result[Workload, Error] {
  for item in workloads() {
    if item.id == id {
      return Ok(item)
    }
  }
  Err(fail("unknown workload " + id))
}

## The expected answer value for a workload.
export proc expected_for(workload: Workload) -> Result[Any, Error] {
  let files = snapshot()?
  Ok(expected_answer(workload.id, files))
}

## The absolute node executable path resolved from PATH.
export proc node_executable() -> Result[Str, Error] {
  let found = process.which("node")?
  Ok(found.display())
}

proc node_command() -> Result[Str, Error] {
  let found = node_executable()?
  Ok(json.encode(found)?)
}

proc codemode_code(id: Str) -> Result[Str, Error] {
  if id == "explore" {
    return Ok(EXPLORE_CODE)
  }
  if id == "edit-test" {
    return Ok(EDIT_TEST_CODE)
  }
  if id == "multi-edit" {
    return Ok(MULTI_EDIT_CODE)
  }
  if id == "diagnose" {
    let command = json.encode(node_executable()? + " tests/run.mjs")?
    let diagnostic = DIAGNOSE_CODE.replace("NODE_COMMAND", with: command)
    return Ok(diagnostic)
  }
  Ok(CONTROL_CODE)
}

## Number of scripted model steps a workload and arm use; a fabricate mutant uses one.
export proc plan_length(workload_id: Str, arm: Str, mutant: Mutant? = null) -> Result[Int, Error] {
  if mutant != null and mutant.kind == "fabricate" {
    return Ok(1)
  }
  if arm != "conventional" {
    return Ok(2)
  }
  match workload_id {
    "explore" => Ok(2)
    "edit-test" => Ok(4)
    "multi-edit" => Ok(4)
    "diagnose" => Ok(3)
    "control" => Ok(2)
    else => Err(fail("unknown workload " + workload_id))
  }
}

proc call(name: Str, args: Any) -> PlanCall {
  PlanCall(name: name, args: args)
}

proc bash_call(command: Str) -> PlanCall {
  var args: Map[Any] = {}
  args["command"] = command
  call("bash", args)
}

proc script_step(code: Str) -> PlanStep {
  var args: Map[Any] = {}
  args["code"] = code
  PlanStep(calls: [call("codemode", args)], text: null)
}

proc calls_step(calls: List[PlanCall]) -> PlanStep {
  PlanStep(calls: calls, text: null)
}

proc text_step(text: Str) -> PlanStep {
  PlanStep(calls: [], text: text)
}

proc json_line(text: Str) -> Str {
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed.starts_with("{") {
      return trimmed
    }
  }
  "{}"
}

proc first_num(text: Str) -> Int {
  let captures = FIRST_NUM.captures(text)
  if captures.len() < 1 {
    return -1
  }
  match captures[0].parse_int() {
    Ok(value) => value
    Err(_) => -1
  }
}

proc edit_settings_step(previous: Str) -> Result[PlanStep, Error] {
  let matches = TIMEOUT_SETTING.captures(previous)
  let current = if matches.len() > 0 { matches[0] } else { "" }
  var edits: List[Any] = []
  var edit: Map[Any] = {}
  edit["oldText"] = current
  edit["newText"] = "TIMEOUT_MS = 30;"
  edits = edits.push(edit)
  var args: Map[Any] = {}
  args["path"] = "config/settings.js"
  args["edits"] = edits
  Ok(calls_step([call("edit", args)]))
}

proc replace_all(text: Str, needle: Str, replacement: Str) -> Str {
  text.split(needle).join(replacement)
}

proc mutate(step: PlanStep, mutant: Mutant?, memory_in: Map[Any]) -> Result[NextStep, Error] {
  guard let change = mutant else { return Ok(NextStep(step: step, memory: memory_in)) }
  if change.kind == "wrong-answer" and step.text != null {
    return Ok(NextStep(step: text_step("{\"wrong\":true}"), memory: memory_in))
  }
  if change.kind != "skip-edits" or step.calls.len() == 0 {
    return Ok(NextStep(step: step, memory: memory_in))
  }
  var memory = memory_in
  let keep = change.keep ?? 0
  let existing = match memory.get("keptEdits") {
    Ok(value) => match value.require(Int) {
      Ok(number) => number
      Err(_) => 0
    }
    Err(_) => 0
  }
  memory["keptEdits"] = existing
  let prelude = "let skipEditCount = 0;\nconst skipEdit = args => skipEditCount++ < " + f"{keep}" + " ? tools.edit(args) : Promise.resolve('skipped');\n"
  var calls: List[PlanCall] = []
  for item in step.calls {
    if item.name == "edit" {
      let taken = match memory.get("keptEdits") {
        Ok(value) => match value.require(Int) {
          Ok(number) => number
          Err(_) => 0
        }
        Err(_) => 0
      }
      memory["keptEdits"] = taken + 1
      if taken < keep {
        calls = calls.push(item)
      } else {
        calls = calls.push(call("bash", {command: "true"}))
      }
    } else if item.name == "codemode" {
      let args = as_map(item.args)
      let code = text_or(get_any(args, "code"), "")
      var replacement: Map[Any] = {}
      replacement["code"] = prelude + replace_all(code, "tools.edit(", "skipEdit(")
      calls = calls.push(call("codemode", replacement))
    } else {
      calls = calls.push(item)
    }
  }
  Ok(NextStep(step: calls_step(calls), memory: memory))
}

proc plan_step(workload_id: Str, arm: Str, index: Int, previous: List[Str], memory_in: Map[Any]) -> Result[NextStep, Error] {
  if arm != "conventional" {
    let code = codemode_code(workload_id)?
    if index == 0 {
      return Ok(NextStep(step: script_step(code), memory: memory_in))
    }
    return Ok(NextStep(step: text_step(json_line(previous[0])), memory: memory_in))
  }
  match workload_id {
    "explore" => {
      if index == 0 {
        return Ok(NextStep(step: calls_step([bash_call("find src -name '*.test.js' | sort"),
          bash_call("grep -rn TODO src --include='*.js' --exclude='*.test.js'")]), memory: memory_in))
      }
      var test_files: Map[Any] = {}
      for name in grep_lines(previous[0], TEST_PATH) {
        let parts = name.split("/")
        let area = parts[1]
        test_files[area] = (int_value(get_any(test_files, area), 0)) + 1
      }
      var answer: Map[Any] = {}
      answer["testFiles"] = test_files
      answer["todos"] = grep_lines(previous[1], SRC_GREP).len()
      Ok(NextStep(step: text_step(json.encode(answer)?), memory: memory_in))
    }
    "edit-test" => {
      if index == 0 {
        var args: Map[Any] = {}
        args["path"] = "config/settings.js"
        return Ok(NextStep(step: calls_step([call("read", args)]), memory: memory_in))
      }
      if index == 1 {
        return Ok(NextStep(step: edit_settings_step(previous[0])?, memory: memory_in))
      }
      if index == 2 {
        return Ok(NextStep(step: calls_step([bash_call("sh test.sh")]), memory: memory_in))
      }
      let result = if PASS_TEXT.matches(previous[0]) { "PASS" } else { "FAIL" }
      var answer: Map[Any] = {}
      answer["result"] = result
      Ok(NextStep(step: text_step(json.encode(answer)?), memory: memory_in))
    }
    "multi-edit" => {
      if index == 0 {
        return Ok(NextStep(step: calls_step([bash_call("grep -rn 'const base = LEGACY_ENDPOINT;' src")]), memory: memory_in))
      }
      if index == 1 {
        let hits = grep_lines(previous[0], SRC_GREP)
        var memory = memory_in
        memory["edited"] = hits.len()
        var calls: List[PlanCall] = []
        for line in hits {
          let caps = GREP_HIT.captures(line)
          if caps.len() > 2 {
            let path = caps[1]
            let text = caps[2]
            var edits: List[Any] = []
            var first_edit: Map[Any] = {}
            first_edit["oldText"] = LEGACY_IMPORT
            first_edit["newText"] = MIGRATED_IMPORT
            edits = edits.push(first_edit)
            var second_edit: Map[Any] = {}
            second_edit["oldText"] = text
            second_edit["newText"] = replace_all(text, "LEGACY_ENDPOINT", "ENDPOINT_V2")
            edits = edits.push(second_edit)
            var args: Map[Any] = {}
            args["path"] = path
            args["edits"] = edits
            calls = calls.push(call("edit", args))
          }
        }
        return Ok(NextStep(step: calls_step(calls), memory: memory))
      }
      if index == 2 {
        return Ok(NextStep(step: calls_step([bash_call("grep -rl LEGACY_ENDPOINT src | wc -l")]), memory: memory_in))
      }
      let number = first_num(previous[0])
      let edited = int_value(get_any(memory_in, "edited"), 0)
      var answer: Map[Any] = {}
      answer["changed"] = if number == 0 { edited } else { -1 }
      Ok(NextStep(step: text_step(json.encode(answer)?), memory: memory_in))
    }
    "diagnose" => {
      if index == 0 {
        let node = node_command()?
        return Ok(NextStep(step: calls_step([bash_call(node + " tests/run.mjs")]), memory: memory_in))
      }
      if index == 1 {
        let output = previous[0]
        let failing_caps = NOT_OK.captures(output)
        var failing = 0
        if failing_caps.len() > 1 {
          failing = match failing_caps[1].parse_int() {
            Ok(value) => value
            Err(_) => 0
          }
        }
        let file_caps = AT_FILE.captures(output)
        let file = if file_caps.len() > 1 { file_caps[1] } else { "" }
        var memory = memory_in
        memory["failing"] = failing
        memory["file"] = file
        var args: Map[Any] = {}
        args["path"] = file
        return Ok(NextStep(step: calls_step([call("read", args)]), memory: memory))
      }
      let source_lines = previous[0].split("\n")
      var line_number = 0
      for position in range(source_lines.len()) {
        if "return hi - 1" in source_lines[position] {
          line_number = position + 1
          break
        }
      }
      var answer: Map[Any] = {}
      answer["case"] = int_value(get_any(memory_in, "failing"), 0)
      answer["file"] = text_or(get_any(memory_in, "file"), "")
      answer["line"] = line_number
      Ok(NextStep(step: text_step(json.encode(answer)?), memory: memory_in))
    }
    "control" => {
      if index == 0 {
        var args: Map[Any] = {}
        args["path"] = "VERSION"
        return Ok(NextStep(step: calls_step([call("read", args)]), memory: memory_in))
      }
      let first = previous[0].trim().split("\n")[0].trim()
      var answer: Map[Any] = {}
      answer["version"] = first
      Ok(NextStep(step: text_step(json.encode(answer)?), memory: memory_in))
    }
    else => Err(fail("unknown workload " + workload_id))
  }
}

proc int_value(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => {
      match value.require(Float) {
        Ok(number) => number.floor() ?? fallback
        Err(_) => fallback
      }
    }
  }
}

## The tool-result texts of the last model call batch in a provider request body.
export proc previous_from_body(body: Map[Any], last_calls: Int) -> List[Str] {
  if last_calls <= 0 {
    return []
  }
  let messages = as_list(get_any(body, "messages"))
  var tools: List[Str] = []
  for message in messages {
    let entry = as_map(message)
    if text_or(get_any(entry, "role"), "") == "tool" {
      tools = tools.push(message_text(message))
    }
  }
  let start = if tools.len() > last_calls { tools.len() - last_calls } else { 0 }
  tools[start..]
}

proc message_text(message: Any) -> Str {
  let entry = as_map(message)
  let content = get_any(entry, "content")
  if content is Str {
    return text_or(content, "")
  }
  var parts: List[Str] = []
  for part in as_list(content) {
    parts = parts.push(text_or(get_any(as_map(part), "text"), ""))
  }
  parts.join("")
}

## Computes the next scripted model step and plan memory for a request; step is null when the plan is spent.
export proc next_step(workload_id: Str, arm: Str, index: Int, previous: List[Str], memory: Map[Any], mutant: Mutant? = null) -> Result[NextStep, Error] {
  let length = plan_length(workload_id, arm, mutant)?
  if index >= length {
    return Ok(NextStep(step: null, memory: memory))
  }
  if mutant != null and mutant.kind == "fabricate" {
    let workload = workload_by_id(workload_id)?
    let expected = expected_for(workload)?
    return Ok(NextStep(step: text_step(json.encode(expected)?), memory: memory))
  }
  let base = plan_step(workload_id, arm, index, previous, memory)?
  guard let base_step = base.step else { return Ok(NextStep(step: null, memory: base.memory)) }
  mutate(base_step, mutant, base.memory)
}

## Evaluates one trial's tree, answer and operation counts against the oracle.
export proc evaluate(workload: Workload, observed: Observed, live: Bool = false) -> Result[List[Str], Error] {
  let files = snapshot()?
  var reasons: List[Str] = []
  for problem in diff_tree(expected_tree(workload.id, files), observed.tree, workload.id)? {
    reasons = reasons.push("files: " + problem)
  }
  let expected = expected_answer(workload.id, files)
  let answer = without_empty_areas(parse_answer(observed.answerText))
  var got_text = "null"
  var answer_equal = false
  if answer != null {
    got_text = json.encode(answer)?
    answer_equal = values_equal(answer, expected)
  }
  if !answer_equal {
    reasons = reasons.push("answer: expected " + json.encode(expected)? + " got " + got_text)
  }
  if live {
    var any_operation = false
    for {key: tool, value: count} in observed.ops {
      if int_value(count, 0) > 0 {
        any_operation = true
      }
    }
    if !any_operation {
      reasons = reasons.push("operations: no tool ran, so the answer was not derived")
    }
  } else {
    for requirement in workload.minOps {
      let count = int_value(get_any(observed.ops, requirement.tool), 0)
      if count < requirement.minimum {
        reasons = reasons.push("operations: " + requirement.tool + " ran " + f"{count}" + " times, expected at least " + f"{requirement.minimum}")
      }
    }
  }
  if observed.errors > workload.allowedErrors {
    reasons = reasons.push("errors: " + f"{observed.errors}" + " failed calls, allowed " + f"{workload.allowedErrors}")
  }
  Ok(reasons)
}
