import { inspectStored, type InspectionDeps, type Snapshot } from "./inspect.ts"
import { isSessionId } from "./session.ts"
import { resolveSessionLocation } from "./session-location.ts"

export const WATCH_POLL_MS = 15_000
const TEXT_LIMIT = 2000

export const EXIT_STALLED = 2
export const EXIT_GONE = 3
export const EXIT_UNINSPECTABLE = 4
export const EXIT_QUESTION = 5

export type Clock = {
  now: () => number
  sleep: (milliseconds: number) => Promise<void>
}
export const systemClock: Clock = {
  now: () => Date.now(),
  sleep: (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds)),
}
export type WatchOptions = { idleMinutes: number; stateOnly: boolean; pollMs?: number; clock?: Clock }

export function text(value: unknown): string {
  if (value === null || value === undefined) return ""
  return typeof value === "string" ? value : JSON.stringify(value)
}

function activityMs(snapshot: Snapshot): number | null {
  return snapshot.last_activity === "unknown" ? null : Date.parse(snapshot.last_activity)
}

export async function watchSession(
  path: string, id: string, options: WatchOptions, deps: InspectionDeps, stdout: (text: string) => void,
): Promise<number> {
  const clock = options.clock ?? systemClock, pollMs = options.pollMs ?? WATCH_POLL_MS
  const refuse = (reason: string) => {
    if (options.stateOnly) { stdout("unknown\n"); return 0 }
    stdout(id + ": " + reason + "; inspect worker_status\n")
    return EXIT_UNINSPECTABLE
  }
  if (!isSessionId(id)) return refuse("not a worker session ID")
  let location: ReturnType<typeof resolveSessionLocation>
  try { location = resolveSessionLocation(path, id) } catch (error) { return refuse(error instanceof Error ? error.message : String(error)) }
  const directory = location.stateDirectory
  let previousActivity: string | undefined, delay = pollMs, lastToolNotice = ""
  for (;;) {
    const snapshot = await inspectStored(directory, id, deps, { omitRunningWorktree: true, settleLease: true })
    const state = snapshot.execution_state
    if (options.stateOnly) { stdout(state + "\n"); return 0 }
    const question = snapshot.pending_questions[0]
    if (question) {
      const body = question.body.trim().replace(/\s+/g, " ").slice(0, 400)
      stdout("pending question " + question.id + " (" + question.reason + "): " + body + "\n")
      stdout("answer: pi-subagent-bridge reply " + JSON.stringify(location.worktree) + " " + id + " " + question.id + " REPLY_FILE\n")
      return EXIT_QUESTION
    }
    if (snapshot.attention === "unknown" || snapshot.attention === "needs_attention")
      return refuse(snapshot.reason ?? (text(snapshot.error) || state))
    if (snapshot.attention === "finished") {
      const evidence = snapshot.last_assistant_text === "unknown" ? null : snapshot.last_assistant_text
      stdout("finished: " + state + "\n" + (text(evidence) || text(snapshot.error)).slice(0, TEXT_LIMIT) + "\n")
      return 0
    }
    if (snapshot.attention === "gone") {
      stdout("exited without terminal result (pid " + snapshot.pid + "); last event: " + snapshot.last_event + "\n")
      return EXIT_GONE
    }
    const activity = activityMs(snapshot)
    if (activity !== null) {
      const quietSeconds = Math.max(0, Math.floor((clock.now() - activity) / 1000))
      const tool = snapshot.tool
      if (quietSeconds >= options.idleMinutes * 60) {
        if (tool) {
          const key = tool.pid + ":" + tool.command
          if (key !== lastToolNotice) {
            lastToolNotice = key
            stdout("tool running for " + Math.floor(tool.running_ms / 60_000) + " min (pid " + tool.pid + "): " + tool.command + "\n")
          }
        } else {
          stdout("stalled: no executor output for " + Math.floor(quietSeconds / 60) + " min; last event: " + snapshot.last_event + "\n")
          return EXIT_STALLED
        }
      }
    }
    const activityKey = snapshot.last_activity + "\n" + snapshot.last_event
    delay = previousActivity === undefined || previousActivity !== activityKey ? pollMs : Math.min(delay * 2, 60_000)
    previousActivity = activityKey
    await clock.sleep(delay)
  }
}
