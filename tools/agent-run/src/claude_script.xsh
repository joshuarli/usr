##! Render the POSIX sh that runs one Claude Code turn on a lane host, and the script that reads its state back.

use resources
use runner
use slots

## The standing line every claude brief gets: a headless run ends with the turn.
export const HEADLESS_NOTE = "agent-run: this is a headless run and your process exits when you end your turn. Wait inline for any background command (poll its output with bounded sleeps) and finish the work before you answer."

## How long a finished turn keeps its tmux session while lane processes are still running, in seconds.
## Closing a pane sends SIGHUP to its process group, so exiting at once would kill the very background work the
## guard reports; the session stays up (the turn's exit code is already recorded) until that work ends or this bound passes.
export const LINGER_SECONDS = 3600

## The MCP servers that are an agent's only tools: the file that declares them, and their names.
export type OnlyMcp = {
  config: Str,
  servers: List[Str],
}

# Claude Code tells its model the working directory and the state of the repository around it. An agent whose tools act
# elsewhere gets an empty directory that says nothing. It also puts files of the working directory into a prompt that
# names them with @, so this is never a directory above others. Claude Code finds a session only in the directory where
# it began, so a lane keeps the one that it made.
const NOWHERE = r"""nowhere=/var/empty
if [ ! -d "$nowhere" ] || [ -n "$(ls -A "$nowhere" 2>&1)" ]; then
  [ -s "$run/nowhere" ] || mktemp -d /tmp/agent-run.XXXXXX > "$run/nowhere"
  nowhere=$(cat "$run/nowhere")
  # Others can write to /tmp, and make something else there once the directory is gone.
  [ ! -L "$nowhere" ] && [ -O "$nowhere" ] || nowhere=
fi
[ -n "$nowhere" ] && cd "$nowhere" """

## What one turn needs to run.
export type TurnSpec = {
  claude: Str,
  run_dir: Str,
  cwd: Str,
  brief: Str,
  turn: Int,
  model: Str,
  effort: Str?,
  resume: Str?,
  only_mcp: OnlyMcp?,
  pool: slots.Pool?,
  preferred_slot: Str?,
}

# Lists the lane's live processes (pid and command), one per line: every process in a lane process group
# except the lane scripts (script.pids), their ancestors and direct children, this shell's ancestors, zombies, and ps.
# Work the lane left behind is orphaned and reparented, so it is never a direct child of a lane script. Its ps snapshot is per pid so concurrent scans cannot collide.
const BG_SCAN = r"""
bg_scan() {
  snap="$run/ps.$$"
  ps -A -o pid=,ppid=,pgid=,stat=,comm= > "$snap" 2>/dev/null || { rm -f "$snap"; return 0; }
  pgs=$(tr '\n' ' ' < "$run/pgids" 2>/dev/null)
  spids=$(tr '\n' ' ' < "$run/script.pids" 2>/dev/null)
  awk -v pgs="$pgs" -v spids="$spids" -v me="$$" '
    BEGIN {
      n = split(pgs, a, " "); for (i = 1; i <= n; i++) want[a[i]] = 1
      n = split(spids, b, " "); for (i = 1; i <= n; i++) script[b[i]] = 1
    }
    {
      pid = $1; parent[pid] = $2; grp[pid] = $3; state[pid] = $4
      name = $5; for (i = 6; i <= NF; i++) name = name " " $i
      comm[pid] = name; order[++count] = pid
    }
    END {
      script[me] = 1
      for (s in script) {
        x = s; k = 0
        while ((x in parent) && k < 64) { ancestor[x] = 1; x = parent[x]; k++ }
      }
      for (i = 1; i <= count; i++) {
        p = order[i]
        if (!(grp[p] in want) || (p in ancestor) || (parent[p] in script) || state[p] ~ /^Z/ || comm[p] ~ /(^|\/)ps$/) continue
        print p, comm[p]
      }
    }' "$snap"
  rm -f "$snap"
}
"""

# The slot reservation, run by the outer script only: try each slot in order, running the script again (as the inner script) inside flock on the slot's ".lane" file.
# The inner script runs claude and records the turn; the lock is held while it and anything that inherits the lock run. Exit 111 with no "started" marker is a busy slot; any other exit before "started" means flock itself failed (an unopenable lock file, say), and the search goes on.
const POOL_BLOCK = r"""
if [ -z "${AGENT_RUN_INNER:-}" ]; then
  broken=""
  for n in @TRIES@; do
    lock=@PREFIX@$n@SUFFIX@
    AGENT_RUN_INNER=1 AGENT_RUN_SLOT=$n AGENT_RUN_SLOT_LOCK=$lock flock -n -E 111 "$lock.lane" /bin/sh "$0"
    rc=$?
    if [ -f "$turn/started" ]; then
      [ -f "$turn/exit_code" ] || finish "$rc"
      linger
      exit 0
    fi
    if [ "$rc" -ne 111 ]; then broken="$broken $n(flock exit $rc)"; fi
  done
  msg="no free slot in pool "@SPEC@
  if [ -n "$broken" ]; then msg="$msg; could not lock slot(s):$broken"; fi
  printf '%s\n' "$msg" > "$turn/launch-error"
  finish 75
  exit 0
fi
"""

# One turn. All of its state lives in its own turn directory, so a later turn never changes what an earlier turn's script still reads.
# The outer script (a pool's inner script has AGENT_RUN_INNER set) keeps the tmux session open while lane processes still run: closing a pane sends SIGHUP to its process group, which would kill the very work the guard reports.
const TURN_SCRIPT = r"""
#!/bin/sh
PATH=@PATH@
export PATH
run=@RUN@
turn=@TURNDIR@
finish() {
  printf '%s\n' "$1" > "$turn/exit_code.tmp" && mv -f "$turn/exit_code.tmp" "$turn/exit_code"
}
@BG_SCAN@
linger() {
  waited=0
  while [ -s "$turn/bg" ] && [ "$waited" -lt @LINGER@ ]; do
    sleep 2
    waited=$((waited + 2))
    bg_scan > "$turn/live.tmp"
    [ -s "$turn/live.tmp" ] || break
  done
  rm -f "$turn/live.tmp"
}
mkdir -p "$turn"
printf '%s\n' "$$" >> "$run/script.pids"
pg=$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ')
[ -n "$pg" ] && printf '%s\n' "$pg" >> "$run/pgids"
@ENTER@ || { printf 'cannot enter the lane working directory\n' > "$turn/launch-error"; finish 127; exit 0; }
@POOL@
: > "$turn/started"
if [ -n "${AGENT_RUN_SLOT:-}" ]; then
  printf '%s\n' "$AGENT_RUN_SLOT" > "$turn/slot.tmp" && mv -f "$turn/slot.tmp" "$turn/slot"
  export AGENT_RUN_SLOT AGENT_RUN_SLOT_LOCK
fi
{
  printf '%s\n' @HEADLESS@
  if [ -n "${AGENT_RUN_SLOT:-}" ]; then
    printf '%s\n' "agent-run: build slot $AGENT_RUN_SLOT is reserved for this lane (AGENT_RUN_SLOT=$AGENT_RUN_SLOT). Take sustained builds under: flock \"$AGENT_RUN_SLOT_LOCK\" COMMAND. Do not use another slot number."
  fi
  printf '\n'
  cat @BRIEF@
} > @PROMPT@
@REGISTER@
@CLAUDE@
rc=$?
@COMPLETE@
bg_scan > "$turn/bg.tmp"
if [ -s "$turn/bg.tmp" ]; then
  sleep 2
  bg_scan > "$turn/bg.tmp"
fi
mv -f "$turn/bg.tmp" "$turn/bg"
finish "$rc"
if [ -z "${AGENT_RUN_INNER:-}" ]; then linger; fi
exit 0
"""

const STATUS_SCRIPT = r"""
PATH=@PATH@
export PATH
run=@RUN@
turn=@TURNDIR@
@BG_SCAN@
tm=$(command -v tmux || true)
alive=0
if [ -n "$tm" ] && "$tm" has-session -t @SESSION@ 2>/dev/null; then alive=1; fi
printf '@@alive\n%s\n' "$alive"
for name in exit_code slot launch-error bg; do
  printf '@@%s\n' "$name"
  [ -f "$turn/$name" ] && cat "$turn/$name"
done
printf '@@live\n'
bg_scan
printf '@@stderr\n'
[ -f "$turn/stderr.log" ] && tail -n 20 "$turn/stderr.log"
printf '@@events\n'
[ -f "$turn/events.jsonl" ] && grep -e '"subtype":"init"' -e '"type":"result"' "$turn/events.jsonl"
exit 0
"""

pure q(text: Str) -> Str {
  runner.sh_quote(text)
}

pure fill(body: Str, name: Str, value: Str) -> Str {
  body.replace("@" + name + "@", with: value)
}

proc claude_command(spec: TurnSpec, prompt: Str, events: Str, stderr: Str) -> Str {
  var parts: List[Str] = [q(spec.claude), "-p", "--model", q(spec.model)]
  if let effort = spec.effort { parts = parts + ["--effort", q(effort)] }
  if let only = spec.only_mcp {
    # --restricted drops the user's and project's settings, whose hooks would run on this machine, and refuses bypassPermissions.
    parts += ["--restricted", "--tools", "''", "--strict-mcp-config", "--mcp-config", q(only.config), "--disable-slash-commands", "--permission-mode", "dontAsk"]
    parts += ["--allowedTools", q([f"mcp__{server}" for server in only.servers].join(","))]
  } else {
    parts += ["--permission-mode", "bypassPermissions"]
  }
  parts += ["--output-format", "stream-json", "--verbose"]
  if let session = spec.resume { parts = parts + ["--resume", q(session)] }
  parts.join(separator: " ") + f" < {q(prompt)} >> {q(events)} 2>> {q(stderr)}"
}

proc pool_block(pool: slots.Pool, preferred: Str?) -> Str {
  var tries: List[Str] = []
  for n in slots.order(pool, preferred) {
    tries = tries.push(f"{n}")
  }
  let filled = fill(POOL_BLOCK, "TRIES", tries.join(separator: " "))
  let with_prefix = fill(filled, "PREFIX", q(pool.lock_prefix))
  let with_suffix = fill(with_prefix, "SUFFIX", q(pool.lock_suffix))
  fill(with_suffix, "SPEC", q(pool.spec))
}

## The directory holding one turn's own state (exit_code, bg, slot, launch-error, events.jsonl, stderr.log) under the lane directory.
export pure turn_dir(run_dir: Str, turn: Int) -> Str {
  f"{run_dir}/turn-{turn}"
}

## The sh that runs one turn. A pool makes the script reserve a slot with flock, holding it for the turn
## (and for any background child that inherits the lock), then run itself again inside the lock.
export proc turn_script(spec: TurnSpec) -> Str {
  let dir = turn_dir(spec.run_dir, spec.turn)
  let events = dir + "/events.jsonl"
  let stderr = dir + "/stderr.log"
  let prompt = f"{spec.run_dir}/prompt-turn-{spec.turn}.md"
  let pool_text = if let pool = spec.pool { pool_block(pool, spec.preferred_slot) } else { "" }
  var script = TURN_SCRIPT.trim()
  script = fill(script, "PATH", runner.REMOTE_PATH)
  script = fill(script, "RUN", q(spec.run_dir))
  script = fill(script, "TURNDIR", q(dir))
  script = fill(script, "ENTER", if spec.only_mcp == null { f"cd {q(spec.cwd)}" } else { NOWHERE.trim() })
  script = fill(script, "HEADLESS", q(HEADLESS_NOTE))
  script = fill(script, "BRIEF", q(spec.brief))
  script = fill(script, "PROMPT", q(prompt))
  script = fill(script, "CLAUDE", claude_command(spec, prompt, events, stderr))
  script = fill(script, "REGISTER", resources.register_script(q(dir + "/pid"), "claude", q(Path(spec.run_dir).parent().basename()), q(Path(spec.cwd).basename()), null))
  script = fill(script, "COMPLETE", resources.complete_script(q(events)))
  script = fill(script, "POOL", pool_text.trim())
  script = fill(script, "LINGER", f"{LINGER_SECONDS}")
  fill(script, "BG_SCAN", BG_SCAN.trim()) + "\n"
}

## The sh that prints one turn's state as @@section blocks: tmux liveness (an exact session name match), exit code, slot, launch error,
## background processes recorded at exit, live lane processes, the stderr tail, and the init and result events.
export proc status_script(run_dir: Str, turn: Int, tmux_session: Str) -> Str {
  var script = STATUS_SCRIPT.trim()
  script = fill(script, "PATH", runner.REMOTE_PATH)
  script = fill(script, "RUN", q(run_dir))
  script = fill(script, "TURNDIR", q(turn_dir(run_dir, turn)))
  script = fill(script, "SESSION", q("=" + tmux_session))
  fill(script, "BG_SCAN", BG_SCAN.trim()) + "\n"
}
