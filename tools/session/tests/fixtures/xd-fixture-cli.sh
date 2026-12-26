#!/bin/sh
# Fixture model of XD's operator CLI for usr backup/restore and unresolved-effect tests.
# State lives beside the store in <store>.xdstate as JSON:
#   {restored: 0|1|2, generation: Int, tasks: [...]}
# Each task carries the session.observe/v1 task fields plus a live_input field and
# effects with number, payload, attempts and result alongside the observe fields.
set -eu

state_of() { printf '%s.xdstate' "$1"; }

EFFECT_APPLIED='.tasks |= map(if .task_id == $task then .effects |= map(if .number == $number then .state = "applied" | .resolution = "applied" | .result = $result else . end) else . end)'
EFFECT_REJECTED='.tasks |= map(if .task_id == $task then .effects |= map(if .number == $number then .state = "rejected" | .resolution = "rejected" | .note = $note else . end) else . end)'
EFFECT_NOT_APPLIED='.tasks |= map(if .task_id == $task then .effects |= map(if .number == $number then .state = "pending" | .resolution = "not_applied" | .note = $note | .attempts = $next else . end) else . end)'
now_ms() { echo $(( $(date +%s) * 1000 )); }

require_state() {
  state=$(state_of "$1")
  if [ ! -f "$state" ]; then
    printf 'xd fixture: no store state at %s\n' "$state" >&2
    exit 1
  fi
}

ensure_open() {
  require_state "$1"
  restored=$(jaq -r '.restored' "$state")
  if [ "$restored" = "1" ]; then
    now=$(now_ms)
    jaq -c --argjson now "$now" '
      .generation as $gen
      | ([($gen + 1), $now] | max) as $next
      | .restored = 2
      | .generation = $next
      | .tasks |= map(
          .recovery.generation = $next
          | .effects |= map(if (.state == "pending" or .state == "inflight") then .state = "doubt" else . end)
        )
    ' "$state" > "$state.tmp"
    mv "$state.tmp" "$state"
  fi
}

command=${1:-}
shift || true
case "$command" in
  backup)
    store=$1 dest=$2
    if [ -e "$dest" ] || [ -e "$dest.partial" ]; then
      printf 'xd fixture: backup target exists: %s\n' "$dest" >&2
      exit 1
    fi
    if [ ! -f "$store" ]; then
      printf 'xd fixture: no store at %s\n' "$store" >&2
      exit 1
    fi
    require_state "$store"
    cp "$store" "$dest.partial"
    chmod 600 "$dest.partial"
    jaq -c '.restored = 1' "$state" > "$dest.partial.xdstate"
    mv "$dest.partial.xdstate" "$dest.xdstate"
    mv "$dest.partial" "$dest"
    ;;
  check)
    [ -f "$1" ] || exit 1
    ;;
  path)
    name=$1
    if [ -n "${XD_STATE_HOME:-}" ]; then root=$XD_STATE_HOME
    elif [ -n "${XDG_STATE_HOME:-}" ]; then root=$XDG_STATE_HOME/xd
    else root=${HOME:?}/.local/state/xd
    fi
    case "$name" in
      interactive|fleet) printf '%s/%s.sqlite\n' "$root" "$name" ;;
      *) printf 'xd fixture: unknown store %s\n' "$name" >&2; exit 2 ;;
    esac
    ;;
  observe)
    store=$1
    ensure_open "$store"
    jaq -c '.tasks[] | {task_id, kind, version, phase, verdict, wake_reason, waiting, recovery, revision, checkpoint_digest, effects: [.effects[] | {key, operation, state, note, resolution}]}' "$state"
    ;;
  unresolved)
    store=$1
    ensure_open "$store"
    jaq -c '.tasks[] as $task | $task.effects[] | select(.state == "unknown") | {task: $task.task_id, number, operation, payload, policy: (.policy // null), attempts: (.attempts // 0), delay: null, state, attempt: (.attempts // 0), probes: [], ticket: null, cleanup: null, result: (.result // null), note: (.note // null), digest: null}' "$state"
    ;;
  show)
    store=$1 task=$2
    ensure_open "$store"
    found=$(jaq -r --arg task "$task" '[.tasks[] | select(.task_id == $task)] | length' "$state")
    if [ "$found" -eq 0 ]; then
      printf 'xd fixture: no task %s\n' "$task" >&2
      exit 1
    fi
    jaq -c --arg task "$task" '{task: $task, effects: [.tasks[] | select(.task_id == $task) | .effects[] | {number, key, operation, state, payload, attempts, note, resolution, result}]}' "$state"
    ;;
  resolve)
    store=$1 task=$2 number=$3 mode=$4 arg=${5:-}
    ensure_open "$store"
    current=$(jaq -r --arg task "$task" --argjson number "$number" '.tasks[] | select(.task_id == $task) | .effects[] | select(.number == $number) | .state' "$state")
    if [ -z "$current" ]; then
      printf 'xd fixture: no effect %s %s\n' "$task" "$number" >&2
      exit 1
    fi
    if [ "$current" != "unknown" ]; then
      printf 'xd fixture: effect %s %s is %s, only unknown effects resolve\n' "$task" "$number" "$current" >&2
      exit 1
    fi
    attempts=$(jaq -r --arg task "$task" --argjson number "$number" '.tasks[] | select(.task_id == $task) | .effects[] | select(.number == $number) | (.attempts // 0)' "$state")
    case "$mode" in
      applied)
        jaq -c --arg task "$task" --argjson number "$number" --argjson result "$arg" "$EFFECT_APPLIED" "$state" > "$state.tmp"
        ;;
      rejected)
        jaq -c --arg task "$task" --argjson number "$number" --arg note "$arg" "$EFFECT_REJECTED" "$state" > "$state.tmp"
        ;;
      not-applied)
        if [ "$attempts" -ge 100 ]; then
          printf 'xd fixture: effect %s %s reached the 100 attempt bound\n' "$task" "$number" >&2
          exit 1
        fi
        jaq -c --arg task "$task" --argjson number "$number" --arg note "$arg" --argjson next "$((attempts + 1))" "$EFFECT_NOT_APPLIED" "$state" > "$state.tmp"
        ;;
      *)
        rm -f "$state.tmp"
        printf 'xd fixture: unknown resolve outcome %s\n' "$mode" >&2
        exit 2
        ;;
    esac
    mv "$state.tmp" "$state"
    ;;
  list)
    store=$1
    ensure_open "$store"
    jaq -c '.tasks[] | select(.live_input != null) | {task_id, phase, input: .live_input}' "$state"
    ;;
  *)
    printf 'xd fixture: unsupported command %s\n' "$command" >&2
    exit 2
    ;;
esac
