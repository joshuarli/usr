##! Where the tokens of Claude Code sessions went: one row per session and subagent, in units of one uncached input token.

use scan
use transcript
use tui
use view

## One report: a home directory, a half-open time window and the output form.
export type Request = {home: Path, since: Str, end: Str?, as_json: Bool}

type Totals = {calls: Int, input: Int, write: Int, read: Int, output: Int, over_200k: Int, wait_only: Int, rewrites: Int, context: Int,
               units: Float, share: Float}
type Agent = {session: Str, agent: Str?, cwd: Str?, transcript: Str, totals: Totals}
type Model = {model: Str, totals: Totals, context_share: Float, output_share: Float, rewrite_share: Float, wait_only_share: Float, agents: List[Agent]}
type Report = {weights: Map[Float], models: List[Model]}

const CALL = r"""select(.type == "assistant" and (.message.usage | type) == "object" and .message.model != "<synthetic>")
| .message as $message | $message.usage as $usage
| {id: $message.id, at: .timestamp, session: .sessionId, agent: .agentId, cwd, model: $message.model, transcript: $file,
   input: ($usage.input_tokens // 0), write: ($usage.cache_creation_input_tokens // 0),
   write_1h: ($usage.cache_creation.ephemeral_1h_input_tokens // 0), read: ($usage.cache_read_input_tokens // 0),
   output: ($usage.output_tokens // 0),
   tools: [$message.content[]? | select(.type == "tool_use") | .name], text: any($message.content[]?; .type == "text")}"""

const REPORT = r"""def most(f): map(f) | max;
def sum(f): map(f) | add // 0;
def part($whole): if $whole > 0 then . / $whole else 0 end;
{input: 1.0, write_5m: 1.25, write_1h: 2.0, read: 0.1, output: 5.0} as $weights
| def totals($whole):
    sum(.units) as $units
    | {calls: length, input: sum(.input), write: sum(.write), read: sum(.read), output: sum(.output),
       over_200k: (map(select(.context > 200000)) | length), wait_only: (map(select(.wait_only)) | length),
       rewrites: (map(select(.rewrite)) | length), context: (sum(.context) / length | floor),
       units: ($units * 1.0), share: ($units | part($whole) * 1.0)};
group_by(.id)
| map(.[0] + {input: most(.input), write: most(.write), write_1h: most(.write_1h), read: most(.read), output: most(.output),
              tools: (map(.tools) | add | unique), text: any(.[]; .text)}
      | .context = .input + .write + .read
      | .wait_only = ((.text | not) and .tools == ["Poll"])
      | .written = $weights.write_5m * (.write - .write_1h) + $weights.write_1h * .write_1h
      | .units = $weights.input * .input + .written + $weights.read * .read + $weights.output * .output)
| group_by([.session, .agent, .model])
| map(sort_by(.at) | [.[0] + {rewrite: false}] + (.[1:] | map(.rewrite = (.write > 40000))))
| add // []
| group_by(.model)
| map(sum(.units) as $whole
      | {model: .[0].model, totals: totals($whole),
         context_share: (sum(.units - $weights.output * .output) | part($whole) * 1.0),
         output_share: (sum($weights.output * .output) | part($whole) * 1.0),
         rewrite_share: (map(select(.rewrite)) | sum(.written) | part($whole) * 1.0),
         wait_only_share: (map(select(.wait_only)) | sum(.units) | part($whole) * 1.0),
         agents: (group_by([.session, .agent])
                  | map({session: .[0].session, agent: .[0].agent, cwd: .[0].cwd, transcript: .[0].transcript, totals: totals($whole)})
                  | sort_by(-.totals.units))})
| {weights: $weights, models: sort_by(-.totals.units)}"""

const HEADINGS = ["share", "calls", "context", "written", "read", "output", ">200k", "waits", "rewrites"]
const WIDTHS = [6, 7, 9, 9, 9, 9, 7, 7, 10]

proc percent(value: Float) -> Result[Str, Error] {
  Ok((value * 100.0).format_number("f", 0)? + "%")
}

proc tokens(count: Int) -> Result[Str, Error] {
  if count >= 1000000 { return Ok((count.float() / 1000000.0).format_number("f", 1)? + "M") }
  if count >= 1000 { return Ok((count.float() / 1000.0).format_number("f", 0)? + "k") }
  Ok(f"{count}")
}

proc columns(cells: List[Str], label: Str) -> Str {
  [tui.left_pad(cells[index], WIDTHS[index]) for index in range(0, cells.len())].join(separator: "") + "  " + label
}

proc row(totals: Totals, label: Str) -> Result[Str, Error] {
  Ok(columns([percent(totals.share)?, f"{totals.calls}", tokens(totals.context)?, tokens(totals.write)?, tokens(totals.read)?,
              tokens(totals.output)?, f"{totals.over_200k}", f"{totals.wait_only}", f"{totals.rewrites}"], label))
}

proc label_of(agent: Agent) -> Str {
  let session = agent.session.byte_slice(0, 8)
  guard let id = agent.agent else { return f"{session} {fp"{agent.cwd ?? "unknown"}".basename()}" }
  if let Ok(text) = fp"{agent.transcript}".with_ext("meta.json").read_text() {
    if let Ok(found) = json.decode(text) { return f"{session}   agent {view.text_member(found, "description") ?? id}" }
  }
  f"{session}   agent {id}"
}

proc rendered(report: Report) -> Result[Str, Error] {
  var lines: List[Str] = []
  for model in report.models {
    lines += [f"{model.model}: context {percent(model.context_share)?}, output {percent(model.output_share)?}, " +
              f"cache rewrites {percent(model.rewrite_share)?}, wait-only calls {percent(model.wait_only_share)?}",
              columns(HEADINGS, "session")]
    for agent in model.agents { lines += [row(agent.totals, label_of(agent))?] }
    lines += [row(model.totals, "total")?, ""]
  }
  if lines.is_empty() { return Ok("no model calls in this window\n") }
  Ok(lines.join(separator: "\n"))
}

## Print the report and return the number of transcripts read.
export proc report(request: Request) -> Result[Int, Error] {
  let window = scan.Request(harness: transcript.Claude, home: request.home, since: request.since, end: request.end,
                            literals: ["\"usage\""], filter: CALL)
  let names = scan.transcripts(window)?
  var calls = ""
  for name in names { calls += scan.rows(window, name)? }
  let scratch = fs.tempdir()?
  let gathered = fp"{scratch.host_path()?}/calls.jsonl"
  gathered.write(calls)
  let summary = run.text jaq -cs $REPORT -- $gathered
  if request.as_json { io.write_stdout(summary)? } else { io.write_stdout(rendered(json.decode(summary)?.require(Report)?)?)? }
  Ok(names.len())
}
