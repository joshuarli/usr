##! Render the POSIX sh that runs one Claude Code turn on a lane host, and the script that reads its state back.

use runner
use slots

## The standing line every claude brief gets: a headless run ends with the turn.
export const HEADLESS_NOTE = "agent-run: this is a headless run and your process exits when you end your turn. Wait inline for any background command (poll its output with bounded sleeps) and finish the work before you answer."

## How long a finished turn keeps its tmux session while lane processes are still running, in seconds.
## Closing a pane sends SIGHUP to its process group, so exiting at once would kill the very background work the
## guard reports; the session stays up (the turn's exit code is already recorded) until that work ends or this bound passes.
export const LINGER_SECONDS = 3600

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

# The slot reservation: try each slot in order, holding its ".lane" lock for the whole turn by running the script again inside flock.
const POOL_BLOCK = r"""
if [ -z "${AGENT_RUN_SLOT:-}" ]; then
  for n in @TRIES@; do
    lock=@PREFIX@$n@SUFFIX@
    AGENT_RUN_SLOT=$n AGENT_RUN_SLOT_LOCK=$lock flock -n -E 111 "$lock.lane" /bin/sh "$0"
    rc=$?
    if [ "$rc" -ne 111 ]; then
      [ -f "$run/exit_code" ] || finish "$rc"
      exit 0
    fi
  done
  printf 'no free slot in pool %s\n' @SPEC@ > "$run/launch-error"
  finish 75
  exit 0
fi
"""

const TURN_SCRIPT = r"""
#!/bin/sh
PATH=@PATH@
export PATH
run=@RUN@
finish() {
  printf '%s\n' "$1" > "$run/exit_code.tmp" && mv -f "$run/exit_code.tmp" "$run/exit_code"
}
@BG_SCAN@
cd @CWD@ || { printf 'cannot enter the lane working directory\n' > "$run/launch-error"; finish 127; exit 0; }
@POOL@
if [ -n "${AGENT_RUN_SLOT:-}" ]; then
  printf '%s\n' "$AGENT_RUN_SLOT" > "$run/slot.tmp" && mv -f "$run/slot.tmp" "$run/slot"
  export AGENT_RUN_SLOT AGENT_RUN_SLOT_LOCK
fi
printf '%s\n' "$$" >> "$run/script.pids"
pg=$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ')
[ -n "$pg" ] && printf '%s\n' "$pg" >> "$run/pgids"
{
  printf '%s\n' @HEADLESS@
  if [ -n "${AGENT_RUN_SLOT:-}" ]; then
    printf '%s\n' "agent-run: build slot $AGENT_RUN_SLOT is reserved for this lane (AGENT_RUN_SLOT=$AGENT_RUN_SLOT). Take sustained builds under: flock \"$AGENT_RUN_SLOT_LOCK\" COMMAND. Do not use another slot number."
  fi
  printf '\n'
  cat @BRIEF@
} > @PROMPT@
@CLAUDE@
rc=$?
bg_scan > "$run/bg.tmp"
if [ -s "$run/bg.tmp" ]; then
  sleep 2
  bg_scan > "$run/bg.tmp"
fi
mv -f "$run/bg.tmp" "$run/bg"
finish "$rc"
waited=0
while [ -s "$run/bg" ] && [ "$waited" -lt @LINGER@ ]; do
  sleep 2
  waited=$((waited + 2))
  bg_scan > "$run/live.tmp"
  [ -s "$run/live.tmp" ] || break
done
rm -f "$run/live.tmp"
exit 0
"""

const STATUS_SCRIPT = r"""
PATH=@PATH@
export PATH
run=@RUN@
@BG_SCAN@
tm=$(command -v tmux || true)
alive=0
if [ -n "$tm" ] && "$tm" has-session -t @SESSION@ 2>/dev/null; then alive=1; fi
printf '@@alive\n%s\n' "$alive"
for name in exit_code slot launch-error bg; do
  printf '@@%s\n' "$name"
  [ -f "$run/$name" ] && cat "$run/$name"
done
printf '@@live\n'
bg_scan
printf '@@stderr\n'
[ -f "$run/stderr.log" ] && tail -n 20 "$run/stderr.log"
printf '@@events\n'
[ -f "$run/events.jsonl" ] && grep -e '"subtype":"init"' -e '"type":"result"' "$run/events.jsonl"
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
  parts = parts + ["--permission-mode", "bypassPermissions", "--output-format", "stream-json", "--verbose"]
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

## The sh that runs one turn. A pool makes the script reserve a slot with flock, holding it for the turn
## (and for any background child that inherits the lock), then run itself again inside the lock.
export proc turn_script(spec: TurnSpec) -> Str {
  let events = spec.run_dir + "/events.jsonl"
  let stderr = spec.run_dir + "/stderr.log"
  let prompt = f"{spec.run_dir}/prompt-turn-{spec.turn}.md"
  let pool_text = if let pool = spec.pool { pool_block(pool, spec.preferred_slot) } else { "" }
  var script = TURN_SCRIPT.trim()
  script = fill(script, "PATH", runner.REMOTE_PATH)
  script = fill(script, "RUN", q(spec.run_dir))
  script = fill(script, "CWD", q(spec.cwd))
  script = fill(script, "HEADLESS", q(HEADLESS_NOTE))
  script = fill(script, "BRIEF", q(spec.brief))
  script = fill(script, "PROMPT", q(prompt))
  script = fill(script, "CLAUDE", claude_command(spec, prompt, events, stderr))
  script = fill(script, "POOL", pool_text.trim())
  script = fill(script, "LINGER", f"{LINGER_SECONDS}")
  fill(script, "BG_SCAN", BG_SCAN.trim()) + "\n"
}

## The sh that prints one lane's state as @@section blocks: tmux liveness, exit code, slot, launch error,
## background processes recorded at exit, live lane processes, the stderr tail, and the init and result events.
export proc status_script(run_dir: Str, tmux_session: Str) -> Str {
  var script = STATUS_SCRIPT.trim()
  script = fill(script, "PATH", runner.REMOTE_PATH)
  script = fill(script, "RUN", q(run_dir))
  script = fill(script, "SESSION", q(tmux_session))
  fill(script, "BG_SCAN", BG_SCAN.trim()) + "\n"
}
