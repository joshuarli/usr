# Host-wide CPU runaway watcher

[`cpu-guard`](../dotfiles/base/.local/bin/cpu-guard) watches one command tree while it lives; [`cpu-slot`](cpu-slot.md) watches a CPU budget. Neither sees a process whose parent has died. `cpu-watch` samples the whole host, remembers how long each process has held a high rate, and reports (or, with `--kill`, stops) runaway processes that escaped both gates.

The incident that prompted it: two orphaned headless Chrome instances (`--use-angle=swiftshader`) sat at ~8 cores each for three days after their parent died, holding ~16 of 32 cores. Both VMs the host runs (QEMU, `-m 8192` and `-m 2048`) were idle at 0.03–0.06 cores. No agent noticed because every check was scoped to a live parent.

## Sampling

`cpu-watch once` takes one sample, updates state, and reports findings. State lives under `${XDG_STATE_HOME:-~/.local/state}/cpu-watch/`: `snapshot.json` (last sample, flock-guarded) and `incidents.jsonl` (append-only, one JSON line per tier change). A missing or stale snapshot establishes a baseline and never fires. Sampling uses `/proc` on Linux and `ps` on macOS; both feed the same `cpu_guard` detector as `cpu-guard`.

## Tiers

All tiers need a sustained rate over consecutive samples; a sample below half the observe threshold resets the streak.

| Tier | Condition | Action |
|---|---|---|
| `observe` | ≥ 2 cores for 1 minute | Record |
| `warn` | ≥ 4 cores or 1/8 of the host for 5 minutes | Record, exit 1 |
| `act` | ≥ 2 cores or 1/16 of the host for 10 minutes, orphaned (`ppid 1`) and older than 15 minutes | Record; with `--kill`, SIGTERM then SIGKILL after 30s |

A finding is re-reported only when its tier changes, so a steady runaway does not spam the journal.

## Safety

Never auto-killed, even with `--kill`:

- `qemu-system-*`, `systemd`, PID 1, the watcher itself, and any command on the allowlist
- processes with a live parent (they belong to `cpu-guard` / `cpu-slot` ownership), or younger than the age floor
- commands listed in `${XDG_CONFIG_HOME:-~/.config}/cpu-watch/allow` (one prefix per line) or passed with `--allow`

Report-only is the default. Enable `--kill` only after a soak: `cpu-watch once --kill` in the timer unit after `incidents.jsonl` has been reviewed.

## Running

Linux with systemd: `systemctl --user enable --now cpu-watch.timer` (units in `dotfiles/linux/.config/systemd/user/`). On a non-systemd host (this machine runs Alpine/OpenRC), add `*/1 * * * * /home/josh/.local/bin/cpu-watch once` to the crontab instead. macOS: `launchctl load ~/Library/LaunchAgents/com.joshuarli.cpu-watch.plist` (best effort: `ps`-based, no age floor from boot time, so `act` never fires there; `warn` and `observe` still report).

```sh
cpu-watch once                 # one sample, report-only
cpu-watch once --kill         # also stop act findings
cpu-watch status              # last snapshot and hot processes
cpu-watch once --allow chrome --interval 30
```
