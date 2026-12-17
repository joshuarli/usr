#!/usr/bin/env python3
"""Generic deploy-rollout watcher (shell tier, no model).

Copy into the target repo's scratch dir (.work/tmp/), edit CONFIG below,
run once to seed a silent baseline, then schedule every 10-15 minutes
(e.g. OpenCode automation, shell action). Sends a macOS notification on
transitions only. State lives next to this script as deploy-watch-state.json.
Requires: pup (Datadog CLI, authenticated), gh, osascript (macOS).
"""
import json
import subprocess
import sys
import time
from pathlib import Path

# --- EDIT ME -------------------------------------------------------------
# Each query: metric counted per group tag value ("by {group}.as_count()").
QUERIES = [
    {
        "label": "system-token fallback reads",
        "query": "sum:sentry.options.store.get.count{source:store AND key:sentry:system-token} by {region}.as_count()",
        "group": "region",
        "groups": ["us", "de", "s4s2", "control", "geico", "goldmansachs", "ly"],
    },
]
# PRs whose state change must ping immediately (gate guards).
GUARDS = [
    {"repo": "getsentry/sentry", "number": 135022, "label": "sentry#135022 store guard"},
]
QUIET_MIN = 45        # minutes with zero nonzero points => quiet
REACTIVE_PTS = 10     # points in window needed to re-alert a quiet group
REACTIVE_TOTAL = 5000 # extrapolated count needed likewise
REMIND_H = 4          # re-notify still-active groups at most this often
WINDOW = "3h"         # pup lookback; must exceed QUIET_MIN comfortably
# -------------------------------------------------------------------------

HERE = Path(__file__).resolve().parent
STATE_PATH = HERE / "deploy-watch-state.json"
now = int(time.time())


def notify(title: str, msg: str) -> None:
    clean = lambda s: s.replace('"', " ").replace("\\", " ").replace("\n", " ")
    script = f'display notification "{clean(msg)}" with title "{clean(title)}" sound name "Glass"'
    subprocess.run(["osascript", "-e", script], capture_output=True, timeout=20)


def query_stats(query: str, group: str, groups: list[str]) -> dict:
    out = subprocess.run(
        ["pup", "metrics", "query", f"--query={query}", f"--from={WINDOW}", "--to=now"],
        capture_output=True, text=True, timeout=240, check=True,
    )
    stats = {g: {"total": 0.0, "pts": 0, "last_ts": None, "seen": False} for g in groups}
    for s in json.loads(out.stdout)["data"]["series"]:
        scope = s.get("scope", "")
        tags = scope.split(",(")[0].split(",") if scope else []
        # A series can carry the group tag twice (region:us + region:us-central1)
        # and the dual-tag series often carry most volume. Match the value that
        # is a known group; never require exactly one occurrence.
        vals = [t.split(":", 1)[1] for t in tags if t.startswith(f"{group}:")]
        vals = [v for v in vals if v in stats]
        if len(vals) != 1:
            continue
        st = stats[vals[0]]
        st["seen"] = True
        for ts_ms, v in s.get("pointlist", []):
            if not v:
                continue
            ts = ts_ms / 1000
            st["last_ts"] = ts if st["last_ts"] is None else max(st["last_ts"], ts)
            if ts >= now - QUIET_MIN * 60:
                st["total"] += v
                st["pts"] += 1
    return stats


def guard_state(g: dict) -> dict:
    out = subprocess.run(
        ["gh", "pr", "view", str(g["number"]), "--repo", g["repo"], "--json", "state,isDraft"],
        capture_output=True, text=True, timeout=60, check=True,
    )
    return json.loads(out.stdout)


def main() -> int:
    first_run = not STATE_PATH.exists()
    state = {} if first_run else json.loads(STATE_PATH.read_text())
    lines = []

    for q in QUERIES:
        stats = query_stats(q["query"], q["group"], q["groups"])
        for name in q["groups"]:
            key = f"{q['label']}:{name}"
            st, prev = stats[name], state.get(key)
            # No series at all != quiet: the group may report to another org
            # your pup login cannot see. Track it as unknown, never as cut over.
            status = "unknown" if not st["seen"] else ("quiet" if st["pts"] == 0 else "active")
            quiet = status == "quiet"
            last = time.strftime("%H:%M", time.gmtime(st["last_ts"])) if st["last_ts"] else "--:--"
            lines.append(f"{q['label']} [{name}]: {status} "
                         f"(pts={st['pts']} total={st['total']:.0f} last={last}Z)")
            if prev:
                if prev["status"] == "active" and quiet:
                    notify("Deploy watch", f"{q['label']}: {name} quiet for {QUIET_MIN}m — looks cut over.")
                elif prev["status"] == "quiet" and not quiet and (
                        st["pts"] >= REACTIVE_PTS or st["total"] >= REACTIVE_TOTAL):
                    notify("Deploy watch", f"{q['label']}: {name} resumed "
                           f"({st['pts']} pts, {st['total']:.0f} in {QUIET_MIN}m) — regression?")
                elif prev["status"] == "unknown" and status == "active" and (
                        st["pts"] >= REACTIVE_PTS or st["total"] >= REACTIVE_TOTAL):
                    notify("Deploy watch", f"{q['label']}: {name} series appeared "
                           f"({st['pts']} pts, {st['total']:.0f} in {QUIET_MIN}m) — was unobservable.")
                elif status == "active" and prev["status"] == "active" and now - prev.get("last_remind", 0) >= REMIND_H * 3600:
                    notify("Deploy watch", f"{q['label']}: {name} still active "
                           f"({st['pts']} pts in {QUIET_MIN}m, last {last}Z).")
                    prev["last_remind"] = now
            state[key] = {"status": status,
                          "last_ts": st["last_ts"],
                          "last_remind": (prev or {}).get("last_remind", 0)}

    for g in GUARDS:
        key, cur = f"guard:{g['repo']}#{g['number']}", guard_state(g)
        prev = state.get(key)
        if prev and prev != cur:
            note = "MERGED — check its gates NOW." if cur["state"] == "MERGED" else "Re-check gates."
            notify("Deploy watch", f"{g['label']} changed: state={cur['state']} draft={cur['isDraft']}. {note}")
        state[key] = cur
        lines.append(f"guard {g['label']}: {cur}")

    STATE_PATH.write_text(json.dumps(state, indent=1))
    print(("BASELINE SEEDED\n" if first_run else "") + "\n".join(lines))
    return 0


if __name__ == "__main__":
    sys.exit(main())
