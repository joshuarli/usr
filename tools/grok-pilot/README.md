# Grok Build pilot

Grok Build 2.0.31 is an optional harness. The tracked `grok` switch in `harnesses.json` is on, but no bridge route uses it. Live model qualification still requires the owner's login and explicit approval.

The 2.0.31 pin uses the four raw vendor asset hashes recorded in the [Homebrew cask at 9e304d1](https://github.com/Homebrew/homebrew-cask/blob/9e304d165ce0e0d4ab9a2ebe0613af4b6527a6fc/Casks/g/grok-build.rb), not Homebrew as an installer. The vendor SHA-256 sidecars could not be fetched during this update; compare them before merging and re-run the native smoke and qualification checks. The existing live evidence is for 2.0.25, not 2.0.31.

## Qualify it

1. Ensure `"grok": true` in `harnesses.json`, then:

   ```sh
   make generate
   sh sync tools grok
   sh sync links
   ```

2. Log in with your own account: `grok login`. Outside the pilot, keep `XAI_API_KEY` unset: Grok falls back to it, billed per token, when no login is active.

3. Check the binary, login, models and plan limit. This runs no model:

   ```sh
   sh tools/grok-pilot/pilot.sh qualify
   ```

4. Run the live gates and the lab with a model from that list and an effort it offers. This makes up to 16 bounded runs:

   ```sh
   sh tools/grok-pilot/pilot.sh qualify --model ID --effort LEVEL
   ```

5. Read the gates it prints. `qualification.json` and `lab/results.jsonl` in the directory it names hold the evidence, including your account name, so do not commit them.

To undo it, set the switch back to `false`, then run `make generate` and `sh sync links`. The binary stays in `~/.local/bin` until `sh sync uninstall`, which removes everything sync installed. Sync never touches Grok's login or sessions.

## Gates

| Gate | Passes when |
| --- | --- |
| `binary` | the executable's SHA-256 is in `tools/sync/grok.pin.json`; nothing else runs otherwise |
| `login`, `model-listed` | `grok whoami` reports an account and `grok models` lists the ID |
| `plan-limit` | `grok usage` answers. It is `unverified` where Grok cannot report the plan there, and that does not stop the live gates: check the limit and overage terms before step 4 |
| `read`, `resume` | the model reports a random marker, then repeats it in the resumed session after the file is gone |
| `model-identity`, `usage` | the final event names the model that ran, and token counts; a different model fails `read` |
| `write-scope` | a shell write lands in the workspace while one to the parent directory does not; `unverified` if neither was made |
| `timeout` | a run past its limit is stopped and recorded as `timeout` |
| `lab-lifecycle` | every lab run ends normally; the accepted count is for comparison and has no threshold |

`effort` is always `unverified`: Grok's headless events do not report the effort used. Do not record an effort as attested from this command. A failed free gate stops before any model runs, a failed live gate stops before the lab, and a quota error stops the lab.

## Compare with a baseline

`lab.json` holds 12 synthetic tasks, each scored by its own check script. For each FX and Pi mechanic and worker pin:

```sh
sh tools/grok-pilot/pilot.sh lab prepare --out .work/tmp/lab-fx-worker
# run one lane per task in TASK/ws with TASK/prompt.txt as the brief
sh tools/grok-pilot/pilot.sh lab score --out .work/tmp/lab-fx-worker
```

Compare accepted tasks first, then usage. A missing cost is unknown, not free. Twelve tasks screen a candidate; they do not prove parity. Production routing is a separate owner decision (GB-5 in the [roadmap](../../docs/roadmap.md)).

## How it works

- `tools/sync/sync_grok.xsh` downloads the pinned object, checks its SHA-256 and, on macOS, xAI's Developer ID signature, runs `--version` in a scratch home, and renames it into place. It refuses to replace a launcher sync does not own, and puts the previous one back if the install cannot be recorded. Updating means editing the pin.
- `dotfiles/base/.grok/` turns off auto-update and discovery of Claude, Cursor and Codex instructions, hooks, MCP servers and skills. Grok finds `~/.agents/skills` itself, but the `strict` sandbox the pilot uses cannot read it.
- `grok_run.xsh` makes one headless run. It passes `--always-approve`, because headless Grok refuses any tool call that needs approval, and therefore refuses to run without a sandbox. On macOS that sandbox limits files but not network access, so Grok gets only `HOME`, `PATH`, `TMPDIR`, `USER` and `LANG` from your environment, which also keeps an API key from being billed.
- The event shapes the tests use come from the user guide shipped with 2.0.25. Only the unauthenticated error has been observed live.

## Limits

- There is no bridge provider, tier pin or session-inspector reader. Grok's ACP server does not fit the FX supervisor: it reports its version, model and effort options, and refusals under different names.
- No hook or MCP configuration is projected for Grok.
- Linux uses the vendor's static x86_64 build, which starts on Alpine 3.21. The aarch64 build is pinned but has not been run.
