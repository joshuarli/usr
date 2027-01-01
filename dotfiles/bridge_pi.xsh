##! Pi for the bridge's tests: a home directory with the approved agents, and a fake Node that speaks for the Pi SDK process.

use xsh_test

const PROFILE = "dotfiles/base/.pi/agent"
const PREFIXES: Map[Str] = {openrouter: "openrouter-", "vercel-ai-gateway": "token-pass-"}
const SWITCHES: Map[Str] = {"opencode-go": "opencode-go", openrouter: "openrouter", "vercel-ai-gateway": "vercel-token-pass"}

## The start of a fake `sdk-worker.mjs`, which reads the setup and says that its session is ready. take waits for the next request and sets
## id, method and line; answer, refuse and finish reply to one or end the run; begin_run takes the ping and the dispatch, which it leaves in line.
export const FAKE = r"""[ "${1##*/}" = sdk-worker.mjs ] || exit 2
if [ "$2" = --check-direct ]; then
  [ "$#" = 4 ] && [ -n "$3" ] && [ -n "$4" ] && [ -z "$PI_CODEX_API_KEY_FD" ] || exit 2
  exit 0
fi
[ "$#" = 1 ] || exit 2
IFS= read -r setup
session=$(printf '%s' "$setup" | sed 's/.*"sessionDir":"\([^"]*\)".*/\1/')/one.jsonl
take() {
  IFS= read -r line || exit 0
  id=${line#*'"id":'}
  id=${id%%[,\}]*}
  method=${line#*'"method":"'}
  method=${method%%'"'*}
}
answer() { printf '{"type":"reply","id":%s,"reply":{"success":true,"data":%s}}\n' "$id" "$1"; }
refuse() { printf '{"type":"reply","id":%s,"reply":{"success":false,"error":{"message":"%s"}}}\n' "$id" "$1"; }
ready() { printf '{"type":"ready","sessionFile":"%s"}\n' "${1:-$session}"; }
begin_run() {
  take
  answer '{"version":1}'
  take
  dispatched=$line
}
admit() { answer '{"details":{"asyncId":"run-1"}}'; }
finish() {
  printf '{"type":"complete","event":{"runId":"run-1","success":%s,"results":[{"success":%s,"output":%s,"error":%s}]}}\n' "$1" "$1" "$2" "$3"
  while :; do take; done
}
take_steer() {
  while take; do
    [ "$method" = steer ] && return
    answer '{"details":{"state":"running"}}'
  done
}
"""

## Copies the approved Pi profile into a test's home directory.
export proc install(source: Path, home: Path) -> Result[Unit, Error] {
  let agent = home / ".pi/agent"
  (agent / "extensions/subagent").mkdir(parents: true)?
  (agent / "agents").mkdir()?
  for name in ["settings.json", "models.json", "extensions/subagent/config.json"] { (source / PROFILE / name).copy(to: agent / name)? }
  for entry in fs.children(source / PROFILE / "agents")? { entry.path.copy(to: agent / "agents" / entry.name)? }
  Ok()
}

pure belongs(name: Str, provider: Str) -> Bool {
  let prefix = PREFIXES.get(provider) ?? ""
  if prefix != "" { name.starts_with(prefix) } else { !(["openrouter-", "token-pass-"] |> any { |other| name.starts_with(other) }) }
}

pure without(table: Map[Any], providers: List[Str]) -> Map[Any] {
  {name: value for {key: name, value} in table if !(providers |> any { |provider| belongs(name, provider) })}
}

## Removes from the profile the agents of every provider that harnesses.json turns off, as the policy generator does.
export proc project(source: Path, checkout: Path, home: Path) -> Result[Unit, Error] {
  let switches = json.read(checkout / "harnesses.json")?.require(Map[Any])?
  let off = [provider for {key: provider, value: name} in SWITCHES if switches[name] != true]
  let settings = json.read(source / PROFILE / "settings.json")?
  let subagents = json.get(settings, ["subagents"], null).require(Map[Any])?
  let scope = subagents["modelScope"].require(Map[Any])?
  let allow = [model for model in scope["allow"].require(List[Str])? if !(off |> any { |provider| model.starts_with(f"{provider}/") })]
  let agents = without(scope["agents"].require(Map[Any])?, off)
  let changed = subagents.set("agentOverrides", without(subagents["agentOverrides"].require(Map[Any])?, off)).set("modelScope", scope.set("allow", allow).set("agents", agents))
  (home / ".pi/agent/settings.json").write(json.encode(json.set(settings, ["subagents"], changed)?)?)?
  Ok()
}

## Writes Pi's own logins: a provider and its key.
export proc logins(home: Path, keys: Map[Str]) -> Result[Unit, Error] {
  let saved = {provider: {type: "api_key", key} for {key: provider, value: key} in keys}
  (home / ".pi/agent/auth.json").write(json.encode(saved)?)?
  Ok()
}
