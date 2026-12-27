# FX interactive qualification (2026-12-16)

Measurement scripts named here that are not in the tree were deleted on 2026-12-24, after their results were recorded. Read one with `git show e8b34b45:PATH`.

**Overall verdict: not met.** Five qualification items passed; item 6 failed on a generated-settings
contract defect. No policy, generator, generated FX settings, test, or main-checkout file was edited.

| Item | Verdict | Summary |
| --- | --- | --- |
| 1. Interactive launch and generated config | pass | Pinned `0.0.20` launched bare `fx` interactively with generated settings and profiles; status matched and the first live prompt returned the expected text. |
| 2. Model-visible context and discovery | pass | Global and project rules, shared and repo-local skills were model-visible; MCP servers, agent-mail, hooks, and `.agents/instructions` were not exposed. |
| 3. Native subagents | pass (fixture-scoped) | FX spawned `scout` and `worker` with distinct efforts and tool sets; scout write was denied and left no file; worker write succeeded. Live-provider subagent behavior was not run because the 3-prompt allowance was spent and generated `scout` declares the unsupported `medium` effort (item 6). |
| 4. Session persistence and resume | pass | Clean `/quit` and unclean `kill -9` both preserved the same session ID and log; both resumes continued the transcript. |
| 5. Disabled harness switch and sync gating | pass | With `harnesses.json` `"fx": false`, `sh sync links` omitted `.fx`, `sh sync plan` omitted `tool:fx`, and `sh sync tools fx` refused. Enabled control linked `.fx`; generated inputs contained no Gateway/Spark strings. |
| 6. Declared vs actual model metadata | fail | Context, output limit, tools, vision, and base URL matched live metadata. Reasoning efforts declared `medium/high/max` while live metadata advertises `low/high/max`; generated `scout` uses `medium`. |

## Run identity

| Field | Value |
| --- | --- |
| Date | 2026-12-16 (America/Los_Angeles) |
| Worktree / branch | `/Users/josh/usr/.work/wt/usr-fx-interactive` / `lane/usr-fx-interactive-qual` |
| Base revision | `772e7d0a54b70c7d5acd8d7191ea37425fc2964d` (`772e7d0a`) |
| FX pin | `0.0.20` / `v0.0.20`, source revision `1da8221cafc4df7893d5afd78ede6b93f1413837` |
| FX binary sha256 | `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c` |
| FX archive sha256 (`fx-macos-aarch64.tar.gz`) | `b0a2a869349ddbbefd6d1002e2a80f14ee89ab9e9d4c310a400fbd6a23260b65` |
| Runtime | Darwin arm64, Node `v26.14.0`, npm `11.21.3`, FX shell `/bin/sh` |
| Live scratch FX root | `.work/tmp/fx-interactive/home` (`FX_HOME=.work/tmp/fx-interactive/home/.fx`) |
| Live scratch binary | `.work/tmp/fx-interactive/home/.local/bin/fx` |

The host binary `~/.local/bin/fx` was `0.0.17` (sha256 `e840e7884b5c6a5c40d584770fd1b9dcee78fd5683994d85e32cf7f151959b4e`) and was not used.
The pinned scratch binary and archive matched the release pin:

```sh
/Users/josh/usr/.work/tmp/fx20/fx --version  # exit 0: 0.0.20
shasum -a 256 /Users/josh/usr/.work/tmp/fx20/fx \
  .work/tmp/fx-interactive/home/.local/bin/fx \
  /Users/josh/usr/.work/tmp/fx-macos-aarch64.tar.gz  # exit 0: digests above
```

Scratch FX setup verification (all exit `0`):

- Receipt `.work/tmp/fx-interactive/home/.local/state/dl/fx`:
  `v0.0.20:b0a2a869349ddbbefd6d1002e2a80f14ee89ab9e9d4c310a400fbd6a23260b65`.
- `stat -f '%Lp %N' .work/tmp/fx-interactive/home/.fx .work/tmp/fx-interactive/home/.fx/settings.json`
  reported folder `700`, settings `600`.
- `cmp -s .work/tmp/fx-interactive/home/.fx/settings.json tools/sync/fx-settings.json` and
  `shasum -a 256` matched (`c476f92ff954928fa40492d403d436a56079cd40c62a24def6a07915655e1f50`).
- `cmp -s` on `.fx/AGENTS.md` and `diff -r` on `.fx/agents` against `dotfiles/base/.fx` found no
  differences; copied profiles were the generated files unchanged.
- Generated command-auth helper ran with exit `0`; its output shape was
  `{token_len:39, header_keys:["x-opencode-session"], session_len:36}` and no token was printed.

## 1. Interactive launch and generated configuration — pass

Bare pinned `fx` was launched in `tmux -f /dev/null -S .work/tmp/fx-interactive/tmux.sock` under
`env -i` with the scratch `FX_HOME`, real `HOME=/Users/josh` for the generated
`opencode auth export opencode` helper, `FX_AUTO_UPGRADE=0`, `FX_DISABLE_KEYCHAIN=1`, `FX_HERDR=0`,
`FX_SOUND=off`, `TERM` and `NO_COLOR=1`.

Observed:

- TUI status line: `auto · deepseek-v4.1-flash · high`.
- `/status`: Session `1o29tDDLghBG · saved`, Model `deepseek-v4.1-flash`, Provider `opencode-go`,
  Endpoint `https://opencode.ai/inference/go/openai/v1`, Auth `configured provider`, Permissions
  `auto`.
- First live prompt `Reply with exactly FX_INTERACTIVE_OK` returned `FX_INTERACTIVE_OK`.
- Session log `.work/tmp/fx-interactive/home/.fx/sessions/v2/1o29tDDLghBG/log.jsonl` recorded
  `set prefs` with provider `opencode-go`, model `deepseek-v4.1-flash`, effort `high`, and the first
  `model_call` (`seq 13`, turn 1, purpose `turn`, outcome `completed`, provider `opencode-go`,
  input tokens `15987`, output tokens `29`, finish `stop`).

Offline status/config verification with scratch `FX_HOME` (each exit `0`):

```sh
FX=.work/tmp/fx-interactive/home/.local/bin/fx
env HOME=/Users/josh FX_HOME="$PWD/.work/tmp/fx-interactive/home/.fx" FX_AUTO_UPGRADE=0 \
  FX_DISABLE_KEYCHAIN=1 FX_HERDR=0 FX_SOUND=off "$FX" status --json
env HOME=/Users/josh FX_HOME="$PWD/.work/tmp/fx-interactive/home/.fx" FX_AUTO_UPGRADE=0 \
  FX_DISABLE_KEYCHAIN=1 FX_HERDR=0 FX_SOUND=off "$FX" config list --json
```

`status --json` reported `model=deepseek-v4.1-flash`, `effort=high`, `auth=configured provider`,
`provider_endpoint=https://opencode.ai/inference/go/openai/v1`, `permission_mode=auto`,
`mcp.servers=[]`, `hooks.enabled=false`. `config list --json` reported 25 entries, `unknown=[]`, with
settings originating from `$FX_HOME/settings.json` and environment overrides for sound/auto-upgrade.

## 2. Model-visible context and discovery — pass

All commands below ran offline against the scratch `FX_HOME` and real `HOME`, each exit `0`:

- `fx status --json`: `mcp.servers=[]`, `hooks.enabled=false`.
- `fx config list --json`: `unknown=[]`, 25 known entries, settings from `$FX_HOME/settings.json`.
- `fx mcp list --json`: `{"servers":[]}`.
- `fx doctor skills --json`: check `skills` `status=ok`, `detail=every skill file loads`.
- `fx doctor mcp --json`: check `mcp_config` `status=ok`, `detail=no MCP server is configured`.
- `fx doctor config auth --json`: 4/4 checks `ok` (`config` loaded from `$FX_HOME/settings.json`,
  auth command `/bin/sh` executable, hooks off, resolved model/auto permission/step limit `0`).

The real home has `mcpServers["agent-mail"]` in both `~/.claude.json` and `~/.pi/agent/mcp.json`
(bool query returned `{claude_agent_mail:true, pi_agent_mail:true}`), yet FX listed no MCP servers.
Neither `$FX_HOME/mcp.json` nor workspace `.mcp.json` exists; `docs/mail.md` states FX has no
agent-mail registration, and `tools/sync/sync_bridges.xsh` registers only Claude and Pi.

Live interactive turn-1 `toolbox_menu` in the session log listed 60 skills plus
`and 22 more skills: find them with toolbox search` = 82 total. That matches the workspace roots
`skills/` (79 skills via symlink to `dotfiles/base/.agents/skills`) plus repo-local `.agents/skills`
(3 skills); pinned source `src/builtins/skills.zig` scans both `skills/` and `.agents/skills`. The 3
repo-local names fall after the 60-line catalog display cap, while the total count includes them.

A loopback provider capture of the exact FX request (`node .work/tmp/capture-context.mjs`, exit `0`,
`cwd` = worktree root, scratch `FX_HOME`) produced `.work/tmp/fx-fixture-context/request.json`:
model `deepseek-v4.1-flash`, `reasoning_effort: high`, `<global-rules>` from
`$FX_HOME/AGENTS.md`, `<project-rules from="AGENTS.md">`, no `<available_skills>`, no MCP/agent-mail
registration, and tool names `read_file, glob_files, grep_files, edit_file, write_file, shell,
subagent, toolbox, ask_user_question, web_fetch, read_tool_result`.

Durable fixture journey (exit `0`):

```sh
node tools/subagent-bridge/experiment/fx/interactive-fixture-check.mjs \
  .work/tmp/fx-interactive/home/.local/bin/fx
```

It verified with a controlled scratch home/workspace:

- global `$FX_HOME/AGENTS.md` and project `AGENTS.md` markers were injected;
- `.agents/instructions/marker.md` marker was **not** injected;
- workspace shared skill, repo-local `.agents/skills` skill, and global `~/.agents/skills` skill were
  all visible in the toolbox menu;
- `agent-mail` registrations in scratch `~/.claude.json` and `~/.pi/agent/mcp.json` did not appear
  in the toolbox menu; `mcp list --json` remained `{"servers":[]}`.

## 3. Native subagents — pass (fixture-scoped mechanism)

Run with the pinned binary against a loopback provider using the generated model metadata, with
scratch `FX_HOME` populated from the generated `.fx` AGENTS.md and agent profiles. The generated
profiles were not edited (`cmp`/`diff` exit `0`).

Durable fixture journey (exit `0`):

```sh
node tools/subagent-bridge/experiment/fx/interactive-fixture-check.mjs \
  .work/tmp/fx-interactive/home/.local/bin/fx
```

The parent request exposed `subagent` and ran at model `deepseek-v4.1-flash`, effort `high`. The
native tool spawned two children (`child_spawned` events in the parent session log):

| Child | Declared profile | Effective request tools | Model | Effort | Behavior |
| --- | --- | --- | --- | --- | --- |
| `scout` | generated `scout` (`medium`, tools include `toolbox,read_file,grep_files,glob_files,subagent`) | `read_file,glob_files,grep_files,toolbox` | `deepseek-v4.1-flash` | `medium` | `write_file` returned failure `Not executed`; `scout-forbidden.txt` absent |
| `worker` | generated `worker` (`high`, tools include `toolbox,read_file,shell,edit_file,write_file,grep_files,glob_files,subagent`) | `read_file,glob_files,grep_files,edit_file,write_file,shell,toolbox` | `deepseek-v4.1-flash` | `high` | `write_file` succeeded (`wrote worker-proof.txt (10 bytes)`); file content `worker-ok\n` |

The parent received both subagent reports and finished with `QUALIFICATION_DONE SCOUT+WORKER`;
session logs recorded child profiles, `mcp_servers: []`, scout failure `Not executed`, and worker
write success. FX omits `subagent` from effective child requests even though generated profiles
declare it; the effective child tool sets above are what the provider request and session logs
showed.

Live-provider subagent execution was not performed because the 3-prompt allowance was already
consumed by items 1 and 4 and generated `scout` declares effort `medium`, which the live provider
metadata does not advertise (item 6). The mechanism evidence is therefore fixture-scoped.

## 4. Interactive session persistence and resume — pass

Live interactive run in tmux on session `1o29tDDLghBG` (same scratch `FX_HOME` and pinned binary):

1. Prompt 1 (`FX_INTERACTIVE_OK`) succeeded, then `/quit` exited cleanly; tmux reported the server
   stopped and no process remained. `fx sessions --json` exited `0` with one session, ID
   `1o29tDDLghBG`, `history_len: 1`. Resuming with `fx --resume 1o29tDDLghBG` displayed the prior
   transcript and accepted prompt 2 `Reply with exactly FX_RESUME_CLEAN_OK`, returning
   `FX_RESUME_CLEAN_OK`; the same log appended turn 2 (`model_call seq 27`).
2. With the resumed TUI running, the pane process was killed with `kill -9` (PID `36662`);
   tmux server exited. No `closed` event was written: log `seq 31` is `turn_committed` turn 2 and
   `seq 32` is `input_accepted` turn 3 directly. Relaunching `fx --resume 1o29tDDLghBG` displayed
   both prior turns and accepted prompt 3 `Reply with exactly FX_RESUME_KILL_OK`, returning
   `FX_RESUME_KILL_OK`; turn 3 appended to the same log (`model_call seq 38`).
3. The final TUI exit used `/quit`; log `seq 43` is the clean `closed` event (the earlier clean exit
   wrote `closed` at `seq 20`; no close occurred at the killed turn). `fx session 1o29tDDLghBG --json`
   exited `0` with `history_len: 3`; `fx sessions --json` exited `0` with `history_len: 3`.

Final log contained 43 lines with three user/assistant turns (`FX_INTERACTIVE_OK`,
`FX_RESUME_CLEAN_OK`, `FX_RESUME_KILL_OK`), three `turn_committed` events, and no lost history.
`diagnostics/last-shutdown.json` recorded all shutdown stages through `complete`.

## 5. Disabled harness switch and sync gating — pass

Durable scratch journey (exit `0`):

```sh
node tools/subagent-bridge/experiment/fx/sync-disable-check.mjs
```

It extracts the base revision into scratch checkouts under `.work/tmp/sync-disable-*`, sets
`harnesses.json` `"fx": false` in the disabled copy only, and runs sync with scratch
`HOME`/`TARGET`/`XDG_STATE_HOME`/`TMPDIR` and the existing XSH runtime cache.

Manual scratch evidence on `.work/tmp/fx-sync-disable/repo`:

```sh
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$ROOT/home" TARGET="$ROOT/home" \
  XDG_STATE_HOME="$ROOT/home/.local/state" SYNC_XSH_CACHE=/Users/josh/.cache/usr-xsh \
  TMPDIR="$ROOT/tmp" NO_COLOR=1 sh sync links --json
# exit 0: counts {applied:1, ...}; no $HOME/.fx; no $HOME/.local/bin/fx;
# ownership record has no .fx entry; links stderr has no .fx LINK line
```

- `sh sync plan --json` exit `0`: counts `apply:49, check:1, conflict:0, current:3, login:0, warn:0`;
  no `tool:fx` task and no `.fx` link conflict; `$HOME/.fx` still absent.
- `sh sync tools fx` exit `1`: stderr `sync: disabled in harnesses.json: fx`; stdout empty;
  `$HOME/.fx` and `$HOME/.local/bin/fx` still absent.
- `sh sync doctor` exit `1` for unrelated scratch-home issues (46 missing default tool launchers,
  Homebrew absent, `/bin/sh` not dash, agent-mail registration missing); output had no `.fx` or
  `tool:fx` problem.
- Control copy with generated `fx: true`: `sh sync links --json` exit `0` created
  `$HOME/.fx/AGENTS.md -> ../../repo/dotfiles/base/.fx/AGENTS.md` and
  `$HOME/.fx/agents/scout/profile.json -> ../../../../repo/dotfiles/base/.fx/agents/scout/profile.json`.
- Generated config scan: `rg -in 'gateway|spark' tools/sync/fx-settings.json dotfiles/base/.fx` and
  `rg -in 'gateway|spark' .work/tmp/fx-interactive/home/.fx` both exit `1` (no matches). Declared
  provider base URL is `https://opencode.ai/inference/go/openai/v1`.

## 6. Declared vs actual model metadata — fail

Durable check (exit `0`, report only; it performs a read-only `GET /models`, never prints a token):

```sh
node tools/subagent-bridge/experiment/fx/provider-contract-check.mjs
```

It authenticated with the generated `opencode-go` command helper and fetched
`GET https://opencode.ai/inference/go/openai/v1/models`: HTTP `200`, `51585` bytes, `37` models.
Observed comparison for `deepseek-v4.1-flash`:

| Contract | Declared in `tools/sync/fx-settings.json` | Live metadata | Match |
| --- | --- | --- | --- |
| protocol | `openai-chat-completions` | `openai-chat-completions` | yes |
| base URL | `https://opencode.ai/inference/go/openai/v1` | `https://opencode.ai/inference/go/openai/v1` | yes |
| context window | `1000000` | `limit.context=1000000` | yes |
| max output tokens | `384000` | `limit.output=384000` | yes |
| supports tool use | `true` | `capabilities.tools.supported=true` | yes |
| supports vision | `true` | `modalities.input=["text","image/jpeg","image/png","image/gif","image/webp"]` | yes |
| reasoning efforts | `["medium","high","max"]` | `capabilities.reasoning.effort=["low","high","max"]` | **no** |

Other observed metadata: `capabilities.reasoning.supported=true`;
`api["chat-completions"].compatibility.reasoning_field="reasoning_content"`;
`go.monthly_usage.go=100` (also `go-plus=200`, `go-teams=105`); `go.training=false`; `go.zdr=true`.
The script reported mismatches `["reasoning_efforts"]`: declared-but-not-actual `["medium"]`,
actual-but-not-declared `["low"]`.

### Defect and proposed fix

Generated settings declare `reasoning_efforts` keys `medium/high/max`; the live provider advertises
`low/high/max`. The generated `dotfiles/base/.fx/agents/scout/profile.json` also declares
`"effort": "medium"`, so the generated scout profile requests an effort the live provider metadata
does not advertise. Source of the projection:

- `tools/subagent-bridge/src/tier-policy.ts:42` sets `GO_TIER_MODELS.scout.variant` to
  `"medium"`; the other Go pins are `high`/`high`/`max`.
- `tools/policy/generate.ts` (`fxSettings`) builds `reasoning_efforts` from the Go pin variants
  plus `interactiveEffort` (`high`), and `fxProfile` derives each profile `effort` from the same Go
  pin variant, producing the generated `fx-settings.json` and scout profile.
- `tools/subagent-bridge/src/policy.ts:144-151` defines `FX_REASONING_EFFORTS` including the
  unsupported `medium` entry (as well as `off`, `low`, `high`, `xhigh`, `max`).

Per the task constraint, policy files, `tier-policy.ts`, `generate.ts`, generated
`tools/sync/fx-settings.json`, and tests were **not** edited; this item is stopped and marked fail.

Proposed fix:

1. In `tools/subagent-bridge/src/tier-policy.ts:42`, align the OpenCode Go scout pin with the
   live Go contract by changing `GO_TIER_MODELS.scout.variant` from `"medium"` to `"low"` (the
   lowest advertised effort; use `"high"` if stronger scout reasoning is intended). This makes the
   generated effort set `low/high/max` across scout/worker/expert/interactive.
2. Run `make generate` to regenerate `tools/sync/fx-settings.json` and
   `dotfiles/base/.fx/agents/scout/profile.json`, and update generated policy expectations/tests
   for the scout pin and effort contract.
3. Add a contract check (offline fixture or recorded provider metadata) that generated
   `reasoning_efforts` are a subset of the provider's advertised efforts, so an unsupported effort
   cannot silently return.

## Live spend (OpenCode Go included allowance)

Exactly three live prompts were sent, all to `opencode-go` / `deepseek-v4.1-flash` / effort `high`
on the included allowance; no quota or auth error occurred and no extra usage was purchased.

| Turn | Schedule seq | Prompt | Output | Input tokens | Output tokens | Finish | Elapsed |
| --- | --- | --- | --- | ---: | ---: | --- | ---: |
| 1 | 13 | `Reply with exactly FX_INTERACTIVE_OK` | `FX_INTERACTIVE_OK` | 15,987 | 29 | `stop` | 4,158 ms |
| 2 | 27 | `Reply with exactly FX_RESUME_CLEAN_OK` | `FX_RESUME_CLEAN_OK` | 16,029 | 9 | `stop` | 4,435 ms |
| 3 | 38 | `Reply with exactly FX_RESUME_KILL_OK` | `FX_RESUME_KILL_OK` | 16,050 | 8 | `stop` | 2,313 ms |
| Total | | | | **48,066** | **46** | | |

Cumulative session `usage` set events: final `input_tokens=48066`, `output_tokens=46`,
`cache_read_tokens=16000`, `reasoning_tokens=21`. Each model call had `purpose=turn` and
`after_tool_step_count=0`; no auxiliary/compaction/title calls occurred. The read-only
`GET /models` metadata request was not a model prompt and reported HTTP `200` above.

## Cleanup and scope

- `fxresume2` tmux session was closed with `/quit`; `tmux -S .work/tmp/fx-interactive/tmux.sock
  list-sessions` reports no server running. The stale socket file remains under disposable
  `.work/tmp` only.
- No qualification `fx`, tmux, or loopback fixture process remained after the runs; fixture HTTP
  servers closed in script `finally` blocks, and `ps`/`lsof` checks found no owned listener or
  process. No subagents were spawned outside the FX fixture process; its native child sessions
  ended when `fx ask` exited.
- No changes were made to `policy.ts`, `tier-policy.ts`, `generate.ts`, `tools/sync/fx-settings.json`,
  tests, or the main checkout. New files are limited to this document and the three journey scripts
  under `tools/subagent-bridge/experiment/fx/`.

## Reproducible checks

```sh
node --check tools/subagent-bridge/experiment/fx/interactive-fixture-check.mjs  # exit 0
node --check tools/subagent-bridge/experiment/fx/sync-disable-check.mjs        # exit 0
node --check tools/subagent-bridge/experiment/fx/provider-contract-check.mjs   # exit 0
node tools/subagent-bridge/experiment/fx/interactive-fixture-check.mjs \
  .work/tmp/fx-interactive/home/.local/bin/fx                                     # exit 0
node tools/subagent-bridge/experiment/fx/sync-disable-check.mjs                # exit 0
node tools/subagent-bridge/experiment/fx/provider-contract-check.mjs           # exit 0, mismatch reported
```

`provider-contract-check.mjs` reads the provider credential through the generated helper and prints
only header names/counts, never the token.

## Addendum, 2026-12-16: item 6 defect fixed at the shared pin

The Go pin's scout variant changed from `medium` to `low` at the single source
(`GO_TIER_MODELS.scout` in tier-policy), so the generated FX settings now declare exactly the
provider-advertised `low/high/max` set and the FX scout profile uses `low`. Pi scout uses the same
pin. Regeneration is clean (`make check-generated` exit 0), policy suites pass (66/66), and the
bridge policy test passes (11/11). Item 6's live metadata observation stands as recorded above;
the generated contract now matches it.
