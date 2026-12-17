#!/usr/bin/env python3
"""Generic deploy-rollout watcher (shell tier, no model).

Copy into the target repo's scratch dir (.work/tmp/), edit CONFIG below,
run once to seed a silent baseline, then schedule every 10-15 minutes
(e.g. OpenCode automation, shell action). Sends a macOS notification on
transitions only. State lives next to this script as deploy-watch-state.json.
Requires: pup (Datadog CLI, authenticated), gh, osascript (macOS).

Covers: per-group traffic silence + decay vs seeded baseline, gated-PR
state guards, pin containment in a deploy branch, and watcher
self-health (a failing pup/gh must surface as "watch blind", not silence).
Downstream-consumer probes fit the same QUERIES shape — e.g. group
sentry.events.symbolicator.status_code by {status_code} with groups
["200", "503", "401"]; interpret "quiet" per group (the 200s going quiet
is an outage, the 401s going quiet is health).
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
# Required commits that must be ancestors of a deploy branch (pin landed).
# status ahead|equal from compare/<sha>...<branch> means contained.
PINS = [
    # {"repo": "getsentry/getsentry", "sha": "<full-required-sha>",
    #  "branch": "master", "label": "getsentry pin"},
]
QUIET_MIN = 45        # minutes with zero nonzero points => quiet
REACTIVE_PTS = 10     # points in window needed to re-alert a quiet group
REACTIVE_TOTAL = 5000 # extrapolated count needed likewise
REMIND_H = 4          # re-notify still-active groups at most this often
WINDOW = "3h"         # pup lookback; must exceed QUIET_MIN comfortably
FLIP_PCT = 10         # window total <= this % of seeded baseline => flipping
FLIP_MIN_BASE = 5000  # ignore decay % when the baseline itself was tiny
# -------------------------------------------------------------------------

HERE = Path(__file__).resolve().parent
STATE_PATH = HERE / "deploy-watch-state.json"
now = int(time.time())


def notify(title: str, msg: str) -> None:
    clean = lambda s: s.replace('"', " ").replace("\\", " ").replace("\n", " ")
    script = f'display notification "{clean(msg)}" with title "{clean(title)}" sound name "Glass"'
    subprocess.run(["osascript", "-e", script], capture_output=True, timeout=20)


def run_json(cmd: list[str]) -> dict:
    out = subprocess.run(cmd, capture_output=True, text=True, timeout=240)
    if out.returncode != 0:
        raise RuntimeError(f"{cmd[0]} failed rc={out.returncode}: {out.stderr.strip()[:200]}")
    return json.loads(out.stdout)


def query_stats(query: str, group: str, groups: list[str]) -> dict:
    data = run_json(["pup", "metrics", "query", f"--query={query}", f"--from={WINDOW}", "--to=now"])
    stats = {g: {"total": 0.0, "pts": 0, "last_ts": None, "seen": False} for g in groups}
    for s in data["data"]["series"]:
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
    return run_json(["gh", "pr", "view", str(g["number"]), "--repo", g["repo"],
                     "--json", "state,isDraft"])


def pin_contained(p: dict) -> bool:
    out = subprocess.run(
        ["gh", "api", f"repos/{p['repo']}/compare/{p['sha']}...{p.get('branch', 'HEAD')}",
         "--jq", ".status"],
        capture_output=True, text=True, timeout=240)
    if out.returncode != 0:
        raise RuntimeError(f"gh compare failed rc={out.returncode}: {out.stderr.strip()[:200]}")
    return out.stdout.strip().strip('"') in ("ahead", "equal")


def main() -> int:
    first_run = not STATE_PATH.exists()
    state = {} if first_run else json.loads(STATE_PATH.read_text())
    lines, failures = [], []

    for q in QUERIES:
        try:
            stats = query_stats(q["query"], q["group"], q["groups"])
        except Exception as e:
            failures.append(f"{q['label']}: {e}")
            lines.append(f"{q['label']}: FAILED ({e}) — keeping last good state")
            continue
        for name in q["groups"]:
            key = f"{q['label']}:{name}"
            st, prev = stats[name], state.get(key)
            # No series at all != quiet: the group may report to another org
            # your pup login cannot see. Track it as unknown, never as cut over.
            status = "unknown" if not st["seen"] else ("quiet" if st["pts"] == 0 else "active")
            quiet = status == "quiet"
            baseline = (prev or {}).get("baseline_total") or st["total"]
            residual = (100.0 * st["total"] / baseline) if baseline > 0 else 0.0
            last = time.strftime("%H:%M", time.gmtime(st["last_ts"])) if st["last_ts"] else "--:--"
            lines.append(f"{q['label']} [{name}]: {status} "
                         f"(pts={st['pts']} total={st['total']:.0f} residual={residual:.0f}% last={last}Z)")
            flip_notified = bool((prev or {}).get("flip_notified"))
            if prev:
                flipping = (status == "active" and baseline >= FLIP_MIN_BASE
                            and residual <= FLIP_PCT)
                if flipping and not flip_notified:
                    notify("Deploy watch", f"{q['label']}: {name} flipping — "
                           f"residual {residual:.0f}% of baseline, draining.")
                    flip_notified = True
                elif residual > 25:
                    flip_notified = False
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
                          # Anchor the remind clock at first sight, or a fresh
                          # baseline spuriously fires "still active" on run 2.
                          "last_remind": prev.get("last_remind", now) if prev else now,
                          "baseline_total": baseline,
                          "flip_notified": flip_notified}

    for g in GUARDS:
        key = f"guard:{g['repo']}#{g['number']}"
        try:
            cur = guard_state(g)
        except Exception as e:
            failures.append(f"{g['label']}: {e}")
            lines.append(f"guard {g['label']}: FAILED ({e})")
            continue
        prev = state.get(key)
        if prev and prev != cur:
            note = "MERGED — check its gates NOW." if cur["state"] == "MERGED" else "Re-check gates."
            notify("Deploy watch", f"{g['label']} changed: state={cur['state']} draft={cur['isDraft']}. {note}")
        state[key] = cur
        lines.append(f"guard {g['label']}: {cur}")

    for p in PINS:
        key = f"pin:{p['repo']}@{p['sha'][:12]}"
        try:
            contained = pin_contained(p)
        except Exception as e:
            failures.append(f"{p['label']}: {e}")
            lines.append(f"pin {p['label']}: FAILED ({e})")
            continue
        prev = state.get(key)
        if prev and prev.get("contained") != contained:
            if contained:
                notify("Deploy watch", f"{p['label']}: required commit now contained in {p.get('branch', 'HEAD')}.")
            else:
                notify("Deploy watch", f"{p['label']}: required commit NO LONGER contained — investigate!")
        state[key] = {"contained": contained}
        lines.append(f"pin {p['label']}: contained={contained}")

    health = state.get("_health", {})
    if failures and not health.get("failing"):
        notify("Deploy watch", f"Watcher failing (blind): {'; '.join(failures)[:180]}")
    elif not failures and health.get("failing"):
        notify("Deploy watch", "Watcher recovered — all sources responding again.")
    state["_health"] = {
        "last_run": now,
        "last_success": now if not failures else health.get("last_success"),
        "failing": bool(failures),
        "failures": failures,
    }

    STATE_PATH.write_text(json.dumps(state, indent=1))
    print(("BASELINE SEEDED\n" if first_run else "") + "\n".join(lines)
          + f"\nhealth: failing={bool(failures)} {failures or ''}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
