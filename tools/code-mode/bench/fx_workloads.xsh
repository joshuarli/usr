##! FX benchmark commands, permissions and scripted call plans for the four-arm replay on the shared workloads.

use fx_harness
use pi_workloads

error PlanError = Failed(message: Str)

## Commands, permission table and node path shared by FX plans.
export type FxBench = {binary: Str, repo_root: Path, node: Str, commands: Map[Any], permission: Map[Any]}
## The next FX plan step with its updated memory.
export type FxNext = {step: fx_harness.Step, memory: Map[Any]}

const TIMEOUT_SETTING = rx"TIMEOUT_MS = [0-9]+;"
const PASS_TEXT = rx"(?m)^PASS"
const SRC_GREP = rx"^src/[^:]+:[0-9]+:"
const GREP_HIT = rx"^([^:]+):[0-9]+:(.*)$"
const HANDLER_PATH = rx"^src/handlers/h[0-9]+\.js$"
const NOT_OK = rx"(?m)^not ok ([0-9]+)"
const AT_FILE = rx"(?m)^[ \t]*at ([^ \t\r\n]+)"
const FIRST_NUM = rx"[0-9]+"
const LINE_NUMBER = rx"^[0-9]+\t"
const EXPLORE_COMPOSED_TEMPLATE = r"""BINARY_PLACEHOLDER mcp call mcp_fixture_files '{"root":"src"}' | jaq -c '[.[] | select(.path | startswith("src/"))] as $f | {testFiles: ($f | map(select(.path | endswith(".test.js"))) | group_by(.path | split("/")[1]) | map({key: (.[0].path | split("/")[1]), value: length}) | from_entries), todos: ($f | map(select((.path | endswith(".js")) and ((.path | endswith(".test.js")) | not)) | .text | split("\n") | map(select(contains("TODO"))) | length) | add // 0)}'"""
const MULTI_COMPOSED_TEMPLATE = r"""BINARY_PLACEHOLDER mcp call mcp_fixture_files '{"root":"src/handlers"}' | jaq -r '.[] | select(.text | contains("LEGACY_ENDPOINT")) | .path'"""
const DIAGNOSE_COMPOSED_SUFFIX = r""" tests/run.mjs | grep -E '^(not ok|  at )'"""

proc fail(message: Str) -> Error {
  PlanError.Failed(message)
}

proc get_any(table: Map[Any], key: Str) -> Any {
  pi_workloads.get_any(table, key)
}

proc as_map(value: Any) -> Map[Any] {
  pi_workloads.as_map(value)
}

proc text_or(value: Any, fallback: Str) -> Str {
  pi_workloads.text_or(value, fallback)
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

proc replace_all(text: Str, needle: Str, replacement: Str) -> Str {
  text.split(needle).join(replacement)
}

proc quote(value: Str) -> Str {
  "'" + replace_all(value, "'", r"""'\''""") + "'"
}

proc first_json_line(text: Str) -> Str {
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed.starts_with("{") {
      return trimmed
    }
  }
  "{}"
}

proc read_file_text(content: Str) -> Result[Str, Error] {
  let pattern = regex.compile("(?s)<content>\n(.*?)\n</content>")?
  let captures = pattern.captures(content)
  let body = if captures.len() > 1 { captures[1] } else { content }
  var lines: List[Str] = []
  for line in body.split("\n") {
    lines = lines.push(LINE_NUMBER.replace(line, with: ""))
  }
  Ok(lines.join("\n"))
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

proc shell_step(command: Str) -> fx_harness.Step {
  var args: Map[Any] = {}
  args["action"] = "run"
  args["command"] = command
  fx_harness.calls_step([fx_harness.call("shell", args)])
}

proc read_step(path: Str) -> fx_harness.Step {
  var args: Map[Any] = {}
  args["path"] = path
  fx_harness.calls_step([fx_harness.call("read_file", args)])
}

proc edit_pairs(paths: List[Str]) -> List[fx_harness.Call] {
  var calls: List[fx_harness.Call] = []
  for path in paths {
    var first_args: Map[Any] = {}
    first_args["path"] = path
    first_args["old_string"] = "import { ENDPOINT_V2 as LEGACY_ENDPOINT } from \"../endpoints.js\";"
    first_args["new_string"] = "import { ENDPOINT_V2 } from \"../endpoints.js\";"
    calls = calls.push(fx_harness.call("edit_file", first_args))
    var second_args: Map[Any] = {}
    second_args["path"] = path
    second_args["old_string"] = "const base = LEGACY_ENDPOINT;"
    second_args["new_string"] = "const base = ENDPOINT_V2;"
    calls = calls.push(fx_harness.call("edit_file", second_args))
  }
  calls
}

proc unique_sorted(values: List[Str]) -> List[Str] {
  var unique: List[Str] = []
  for value in values {
    if !(value in unique) {
      unique = unique.push(value)
    }
  }
  unique = unique |> sort()
  unique
}

proc settings_edit_step(previous: Str) -> Result[fx_harness.Step, Error] {
  let captures = TIMEOUT_SETTING.captures(previous)
  if captures.len() < 1 {
    return Err(fail("settings.js did not contain TIMEOUT_MS"))
  }
  var args: Map[Any] = {}
  args["path"] = "config/settings.js"
  args["old_string"] = captures[0]
  args["new_string"] = "TIMEOUT_MS = 30;"
  Ok(fx_harness.calls_step([fx_harness.call("edit_file", args)]))
}

proc selected_lines(text: Str, pattern: Regex) -> List[Str] {
  var found: List[Str] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if pattern.matches(trimmed) {
      found = found.push(trimmed)
    }
  }
  found
}

proc parse_list_lines(text: Str) -> List[Str] {
  var found: List[Str] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed != "" {
      found = found.push(trimmed)
    }
  }
  found
}

proc multiple_paths(previous: Str) -> Result[List[Str], Error] {
  let lines = selected_lines(previous, SRC_GREP)
  var paths: List[Str] = []
  for line in lines {
    let captures = GREP_HIT.captures(line)
    if captures.len() > 1 {
      paths = paths.push(captures[1])
    }
  }
  Ok(unique_sorted(paths))
}

proc composed_paths(previous: Str) -> Result[List[Str], Error> {
  let paths = unique_sorted(selected_lines(previous, HANDLER_PATH))
  if paths.len() != 8 {
    return Err(fail("expected 8 handler paths, got " + f"{paths.len()}"))
  }
  Ok(paths)
}

proc diagnosis_file(output: Str) -> Result[Map[Any], Error> {
  var state: Map[Any] = {}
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
  state["failing"] = failing
  state["file"] = file
  Ok(state)
}

proc source_line(previous: Str) -> Result[Int, Error] {
  let source = read_file_text(previous)?
  let lines = source.split("\n")
  for position in range(lines.len()) {
    if "return hi - 1" in lines[position] {
      return Ok(position + 1)
    }
  }
  Ok(0)
}

proc changed_answer(previous: Str, memory: Map[Any]) -> Result[Str, Error] {
  let count = first_num(previous)
  let edited = int_value(get_any(memory, "edited"), 0)
  var answer: Map[Any] = {}
  answer["changed"] = if count == 0 { edited } else { -1 }
  json.encode(answer)
}

proc plan_valid_workload(workload_id: Str) -> Bool {
  workload_id in ["explore", "edit-test", "multi-edit", "diagnose", "control"]
}

## Number of scripted steps for an FX arm and workload.
export proc plan_length(workload_id: Str, arm: Str) -> Result[Int, Error] {
  if arm != "fx-conventional" and arm != "fx-shell-composed" {
    return Err(fail("unknown FX arm " + arm))
  }
  if !plan_valid_workload(workload_id) {
    return Err(fail("unknown FX workload " + workload_id))
  }
  match workload_id {
    "explore" => Ok(2)
    "edit-test" => Ok(4)
    "multi-edit" => Ok(4)
    "diagnose" => Ok(3)
    else => Ok(2)
  }
}

proc conventional_step(bench: FxBench, workload_id: Str, index: Int, previous: List[Str], memory: Map[Any]) -> Result[FxNext, Error] {
  let commands = bench.commands
  match workload_id {
    "explore" => {
      if index == 0 {
        return Ok(FxNext(step: fx_harness.calls_step([shell_step(text_or(get_any(commands, "findTests"), "")).calls[0],
          shell_step(text_or(get_any(commands, "grepTodos"), "")).calls[0]]), memory: memory))
      }
      var test_files: Map[Any] = {}
      for name in parse_list_lines(fx_harness.shell_output(previous[0])) {
        if name.starts_with("src/") and name.ends_with(".test.js") {
          let parts = name.split("/")
          let area = parts[1]
          test_files[area] = int_value(get_any(test_files, area), 0) + 1
        }
      }
      let todos = selected_lines(fx_harness.shell_output(previous[1]), SRC_GREP).len()
      var answer: Map[Any] = {}
      answer["testFiles"] = test_files
      answer["todos"] = todos
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    "edit-test" => {
      if index == 0 {
        return Ok(FxNext(step: read_step("config/settings.js"), memory: memory))
      }
      if index == 1 {
        return Ok(FxNext(step: settings_edit_step(fx_harness.shell_output(previous[0]))?, memory: memory))
      }
      if index == 2 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "test"), "")), memory: memory))
      }
      let result = if PASS_TEXT.matches(fx_harness.shell_output(previous[0])) { "PASS" } else { "FAIL" }
      var answer: Map[Any] = {}
      answer["result"] = result
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    "multi-edit" => {
      if index == 0 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "multiGrep"), "")), memory: memory))
      }
      if index == 1 {
        let paths = multiple_paths(fx_harness.shell_output(previous[0]))?
        var updated = memory
        updated["edited"] = paths.len()
        return Ok(FxNext(step: fx_harness.calls_step(edit_pairs(paths)), memory: updated))
      }
      if index == 2 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "multiCount"), "")), memory: memory))
      }
      Ok(FxNext(step: fx_harness.text_step(changed_answer(fx_harness.shell_output(previous[0]), memory)?), memory: memory))
    }
    "diagnose" => {
      if index == 0 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "diagnose"), "")), memory: memory))
      }
      if index == 1 {
        let state = diagnosis_file(fx_harness.shell_output(previous[0]))?
        let file = text_or(get_any(state, "file"), "")
        var updated = memory
        updated["failing"] = get_any(state, "failing")
        updated["file"] = file
        return Ok(FxNext(step: read_step(file), memory: updated))
      }
      let line = source_line(previous[0])?
      var answer: Map[Any] = {}
      answer["case"] = int_value(get_any(memory, "failing"), 0)
      answer["file"] = text_or(get_any(memory, "file"), "")
      answer["line"] = line
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    "control" => {
      if index == 0 {
        return Ok(FxNext(step: read_step("VERSION"), memory: memory))
      }
      let version = read_file_text(previous[0])?.trim().split("\n")[0].trim()
      var answer: Map[Any] = {}
      answer["version"] = version
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    else => Err(fail("unknown FX workload " + workload_id))
  }
}

proc composed_step(bench: FxBench, workload_id: Str, index: Int, previous: List[Str], memory: Map[Any]) -> Result[FxNext, Error] {
  let commands = bench.commands
  match workload_id {
    "explore" => {
      if index == 0 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "exploreComposed"), "")), memory: memory))
      }
      Ok(FxNext(step: fx_harness.text_step(first_json_line(fx_harness.shell_output(previous[0]))), memory: memory))
    }
    "edit-test" => {
      if index == 0 {
        return Ok(FxNext(step: read_step("config/settings.js"), memory: memory))
      }
      if index == 1 {
        return Ok(FxNext(step: settings_edit_step(fx_harness.shell_output(previous[0]))?, memory: memory))
      }
      if index == 2 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "testComposed"), "")), memory: memory))
      }
      let result = if PASS_TEXT.matches(fx_harness.shell_output(previous[0])) { "PASS" } else { "FAIL" }
      var answer: Map[Any] = {}
      answer["result"] = result
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    "multi-edit" => {
      if index == 0 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "multiComposed"), "")), memory: memory))
      }
      if index == 1 {
        let paths = composed_paths(fx_harness.shell_output(previous[0]))?
        var updated = memory
        updated["edited"] = paths.len()
        return Ok(FxNext(step: fx_harness.calls_step(edit_pairs(paths)), memory: updated))
      }
      if index == 2 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "multiCount"), "")), memory: memory))
      }
      Ok(FxNext(step: fx_harness.text_step(changed_answer(fx_harness.shell_output(previous[0]), memory)?), memory: memory))
    }
    "diagnose" => {
      if index == 0 {
        return Ok(FxNext(step: shell_step(text_or(get_any(commands, "diagnoseComposed"), "")), memory: memory))
      }
      if index == 1 {
        let state = diagnosis_file(fx_harness.shell_output(previous[0]))?
        let file = text_or(get_any(state, "file"), "")
        var updated = memory
        updated["failing"] = get_any(state, "failing")
        updated["file"] = file
        return Ok(FxNext(step: read_step(file), memory: updated))
      }
      let line = source_line(previous[0])?
      var answer: Map[Any] = {}
      answer["case"] = int_value(get_any(memory, "failing"), 0)
      answer["file"] = text_or(get_any(memory, "file"), "")
      answer["line"] = line
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    "control" => {
      if index == 0 {
        return Ok(FxNext(step: read_step("VERSION"), memory: memory))
      }
      let version = read_file_text(previous[0])?.trim().split("\n")[0].trim()
      var answer: Map[Any] = {}
      answer["version"] = version
      Ok(FxNext(step: fx_harness.text_step(json.encode(answer)?), memory: memory))
    }
    else => Err(fail("unknown FX workload " + workload_id))
  }
}

## Computes the next FX scripted step for a request index.
export proc next_step(bench: FxBench, workload_id: Str, arm: Str, index: Int, previous: List[Str], memory: Map[Any]) -> Result[FxNext, Error] {
  let length = plan_length(workload_id, arm)?
  if index >= length {
    return Err(fail("provider fixture received an unplanned request"))
  }
  if arm == "fx-conventional" {
    conventional_step(bench, workload_id, index, previous, memory)
  } else {
    composed_step(bench, workload_id, index, previous, memory)
  }
}

## Builds the FX commands, permission table and shared node path for one benchmark run.
export proc create_fx_bench(binary: Str, repo_root: Path) -> Result[FxBench, Error] {
  let node = pi_workloads.node_executable()?
  let capture = repo_root / "tools/code-mode/capture"
  let binary_quoted = json.encode(binary)?
  let capture_quoted = json.encode(capture.display())?
  let diagnose_command = quote(node) + " tests/run.mjs"
  var commands: Map[Any] = {}
  commands["findTests"] = "find src -name '*.test.js'"
  commands["grepTodos"] = "grep -rn TODO src --include='*.js' --exclude='*.test.js'"
  commands["test"] = "sh test.sh"
  commands["multiGrep"] = "grep -rn 'const base = LEGACY_ENDPOINT;' src"
  commands["multiCount"] = "grep -rl LEGACY_ENDPOINT src | wc -l"
  commands["diagnose"] = diagnose_command
  commands["exploreComposed"] = EXPLORE_COMPOSED_TEMPLATE.replace("BINARY_PLACEHOLDER", with: binary_quoted)
  commands["testComposed"] = capture_quoted + " sh test.sh | jaq -r '.stdout'"
  commands["multiComposed"] = MULTI_COMPOSED_TEMPLATE.replace("BINARY_PLACEHOLDER", with: binary_quoted)
  commands["diagnoseComposed"] = diagnose_command + DIAGNOSE_COMPOSED_SUFFIX
  var bash_permissions: Map[Any] = {}
  for {key: name, value: command} in commands {
    bash_permissions[text_or(command, "")] = "allow"
  }
  var permission: Map[Any] = {}
  permission["*"] = "deny"
  permission["read"] = "allow"
  permission["edit"] = "allow"
  permission["shell"] = "allow"
  permission["bash"] = bash_permissions
  permission["toolbox"] = "deny"
  permission["capability_search"] = "deny"
  permission["skill"] = "deny"
  permission["mcp_select_tool"] = "deny"
  permission["subagent"] = "deny"
  permission["web_fetch"] = "deny"
  permission["mcp_fixture_echo"] = "allow"
  permission["mcp_fixture_data"] = "allow"
  permission["mcp_fixture_files"] = "allow"
  permission["mcp_fixture_touch"] = "deny"
  Ok(FxBench(binary: binary, repo_root: repo_root, node: node, commands: commands, permission: permission))
}
