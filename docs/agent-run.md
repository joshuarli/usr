# agent-run

`agent-run` launches, resumes, inspects, and waits on Codex and Antigravity (`agy`) lanes with one command. It reads tier pins and prohibited model families directly from [policy.generated.json](../tools/policy/policy.generated.json), which is generated from [tools/pi-subagent-bridge/src/policy.ts](../tools/pi-subagent-bridge/src/policy.ts).

## Commands

```sh
agent-run run <codex|agy> (--tier scout|mechanic|worker|expert | --model ID [--effort E]) --cwd DIR --brief FILE [--out DIR] [--host SSH_HOST] [--profile AGY_AGENT] [--timeout DUR]
agent-run resume <run-dir> --brief FILE [--timeout DUR]
agent-run status <run-dir> [--json]
agent-run wait <run-dir> [--timeout S] [--json]
```

- `--tier` resolves the harness's configured model and effort from `tools/policy/policy.generated.json`. `--tier` and `--model` are mutually exclusive.
- Prohibited model families from the typed policy (`gemini-4-carbon`, `gpt-6-astra`, `gpt-6.1-astra`, `gpt-6.2-astra`, `gpt-6.1-terra`, `claude-fable`, `fable`, including effort variants) are refused with exit code 2.
- `--effort` is accepted with `codex --model` and passed as `-c model_reasoning_effort=E`. For `agy`, effort is part of the model ID (for example `gemini-4-neon-medium`), so `--effort` is refused and never passed to `agy`.
- `--profile` passes `--agent AGY_AGENT` to `agy`. There is no default profile, and `--profile` is refused for `codex`.
- `--out DIR` chooses the run directory. When omitted, local runs write under `<cwd>/.work/tmp/agent-run/<timestamp>-<harness>-<pid>`.

## Harness behavior

| Aspect | Codex (`codex`) | Antigravity (`agy`) |
| --- | --- | --- |
| Working directory | `codex exec -C DIR` (`cd DIR` on `resume`) | `cd DIR` |
| Brief input | stdin (`-`) | `-p "<text>"` |
| Output stream | `--json` JSONL plus `-o last.md` | `--output-format stream-json` (`init`, `step_update`, `result`) |
| Resume | `codex exec resume THREAD_ID -` | `agy --conversation ID` |
| Permissions | Uses `$CODEX_HOME/config.toml` when top-level `approval_policy = "never"` and `sandbox_mode = "danger-full-access"`; otherwise passes `--dangerously-bypass-approvals-and-sandbox` | Always passes `--dangerously-skip-permissions` |

## Remote runs (`--host`)

With `--host SSH_HOST`, `agent-run run` copies the brief to `<cwd>/.work/tmp/agent-run/<run-name>` on the host, resolves absolute paths for `tmux` and the harness binary through `ssh ... sh -c`, and starts a detached `tmux` session named `agent-run-<run-name>`. `agent-run status` and `agent-run wait` read the host's `events.jsonl`, `exit_code`, `tmux` liveness, and rollout/transcript evidence over `ssh` and refresh the local `run.json`.

## Run record (`run.json`)

Each run directory stores `run.json`, `brief.md`, `events.jsonl`, `stderr.log`, and `last.md` (when produced).

A local run writes `run.json` with transport and execution `running` before it starts the harness, and records the launcher's PID in `launcher.pid`. While the launcher lives, `status` and `wait` report progress from `events.jsonl` without rewriting `run.json`; the launcher writes the final record when the harness exits. When `launcher.pid` names no live process, `status` records the transport as `unknown`.

- `ids`: `thread_id` (Codex) or `conversation_id` (agy).
- `model_evidence`: `level` is always `"requested"` at minimum, and `"resolved"` when a model record is found in `$CODEX_HOME/sessions/**/rollout-*-<thread>.jsonl` (Codex) or `$ANTIGRAVITY_HOME/brain/<id>/.system_generated/logs/transcript_full.jsonl` (agy). `agent-run` never reports `"verified"` or `"served"`.
- `completion.transport`: process state (`running`, `exited`, `timed-out`, `unknown`), `exit_code`, and `terminal_event`.
- `completion.execution`: `succeeded`, `failed`, `provider-refused`, `running`, or `unknown` (when no terminal event was observed).
- `completion.accepted`: always `null`; acceptance belongs to the parent.

When Codex fails with OpenAI's cybersecurity content filter (`flagged for possible cybersecurity risk`), `completion.execution.status` is `"provider-refused"`, `resumable` is `false`, `agent-run` exits 3, and `agent-run resume` refuses the run with a note to continue in a fresh thread (agy Neon Medium per owner direction).

## Launcher and tests

`sh sync links` links [dotfiles/base/.local/bin/agent-run](../dotfiles/base/.local/bin/agent-run) into `~/.local/bin`. The implementation lives under `tools/agent-run/src/` in XSH and runs on the repository's pinned XSH runtime.

Run the fixture suite from the repository root:

```sh
TMPDIR="$PWD/.work/tmp" sh tools/agent-run/tests/test.sh
```
