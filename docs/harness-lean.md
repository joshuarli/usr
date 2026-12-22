# Lean harness defaults

Keep coding tools, web search, MCP, shared skills, subagents, session hooks
and `agent-browser`. Keep native browsing in OpenCode and Codex; Claude's
Chrome integration stays off by default. Disable unused background work
with supported switches. These defaults do not shrink installed binaries;
token, RSS and latency improvements need separate measurement.

## Launch shims

The tracked shims live in `~/.local/lib/harness-shims`. The sh, ish and xshi
configs put that directory before `~/.local/bin`. Each shim checks the current
root [`harnesses.json`](../harnesses.json) through `harness-enabled`, then execs
the native launcher in `~/.local/bin`, so installers and vendor updates
retain ownership of their launchers. No PATH search or binary renaming is
needed. Programs launched with an absolute binary path, or from a GUI that
does not inherit this PATH, bypass the shims.

Sessions start directly and take no memory budget. Builds, tests and bridge
workers do; see [host admission](host-admission.md).

The switches cover `claude`, `codex`, `copilot`, `pi`, `opencode`,
`devin`, `agy`, `fx`, `muse` and `dsh`. A disabled command exits before starting
the client. Sync omits its default installation, login probes and managed
configuration links; it preserves existing binaries, credentials and sessions.
Re-enable its switch, run `make generate`, then use the normal sync workflow.

Pi's `opencode-go` provider reuses OpenCode credentials independently of the
native `opencode` harness. With Pi and OpenCode Go enabled, the OpenCode shim
permits exactly `opencode auth export` and `opencode auth export opencode`
even when native OpenCode is disabled. Other arguments still require the
native switch. Sync retains the OpenCode executable as that provider's
credential helper, while omitting native OpenCode configuration and login
probes. No model call is made by these credential exports.

The Pi shim also checks the selected subscription provider. A disabled default
stops before Pi starts; choose an enabled provider explicitly with
`pi --provider PROVIDER --model MODEL` or `pi --model PROVIDER/MODEL`.
Arguments are forwarded unchanged, and no replacement model is selected.
The native `provider-switches` extension rereads the root switches for prompts,
model selections, custom turns and provider requests, including restored
sessions. It aborts disabled routes and cancels their compaction/cache warming.
While a Pi provider is disabled, `--no-extensions` is refused so the runtime
guard remains active. Other custom Pi providers retain their native behavior.

When the shared bridge is enabled, disabling Pi does not remove Claude's
bridge if Codex remains enabled. Sync registers that bridge
in its existing `--core` mode using Node, without installing Pi or its SDK.
Turning off `subagent-bridge` removes the owned registration regardless
of those harness switches.

| Command | Shim default | Explicit override |
| --- | --- | --- |
| `codex` | Adds `--no-daemon`, which avoids both starting and reusing the shared daemon. Does not duplicate an existing flag; leaves explicit `--remote` invocations alone. | Use `~/.local/bin/codex` for the native launcher. |
| `claude` | Sets `CLAUDE_CODE_ENABLE_CFC=0`, so native Chrome starts off and browser work uses `agent-browser`. | `claude --chrome` explicitly opts back in. |
| `claude` on sentry (trial) | Sets `CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000`; see [the compaction trial](#claude-compaction-trial). | Set `CLAUDE_CODE_AUTO_COMPACT_WINDOW` yourself. |
| `copilot` (pilot) | Disables automatic updates, client telemetry and session export. | Use `~/.local/bin/copilot` for the native launcher. |
| `devin` | Sets `DEVIN_MODEL` from `devin-free` and `USR_DEVIN_NATIVE=1` for the unconditional bridge ban; free mode clears refusal fallbacks and rejects conflicting model/config/cloud overrides. | `make toggle-devin-free` selects native Fusion or SWE-2.1 Max. Fusion mode permits explicit model overrides. |

The OpenCode, Devin, Antigravity and Copilot shims also set
`USR_NATIVE_PARENT` to their harness ID. They preserve any inherited nonempty
marker so nested launchers cannot clear a strict parent's bridge ban.
Scoped worker launches retain the restriction: a bridge leaf cannot
reenter the bridge. See [bridge runtime session
restrictions](../tools/subagent-bridge/README.md) for the distinct
`USR_DELEGATION=native` recovery and bookkeeping policy.

`claude-ds` inherits these defaults when it
resolves the underlying command through that PATH. Direct invocation of a
native launcher bypasses only its shim; tracked configuration still applies.
The Copilot pilot requires the manual installation and qualification described
in [Copilot setup](copilot-native.md); sync currently installs only its configuration and shim.

## Claude compaction trial

Since 2026-12-22 the `claude` shim on sentry sets the auto-compact window to
200,000 tokens. Other hosts keep the default, where sessions grew to about 367,000
tokens and the busiest averaged about 200,000 per request. Compare sentry with the
other hosts at the next `/audit-jstack`: input tokens per request, compactions per
session, and work repeated after a compaction. Then either move the setting to every
host or delete it with this section. Subagents inherit it; running sessions keep
their old window.

## Work MCP scope

`sh sync links` projects tracked work integrations only on the host whose short
system hostname is exactly `sentry` (including `sentry.local`). On other hosts
it omits the managed Sentry, Notion, Linear, Slack, GoCD, Devinfra (devinfra-mcp) and Hex MCP
registrations from Codex, OpenCode and Muse, and explicitly disables Claude's
Slack plugin. No authentication probes are needed. Agent-mail, native browsing,
other plugins, models, and unrelated settings are preserved.

The affected configurations are managed generated files; the existing link
ownership and migration rules apply. This does not edit authentication caches,
manually registered servers, or project configuration. After pulling this
change, run `sh sync links` and start fresh harness sessions on each host.
Schema-token and startup savings depend on the harness's discovery strategy
and are not claimed without measurement.

## Configuration by harness

| Harness | Native configuration and scope |
| --- | --- |
| Codex | Enables the native `browser@openai-bundled` plugin and, on macOS, its `node_repl` MCP companion. Linux generates the host-scoped `config.toml` with no `node_repl` entry; `sh sync links` generates the macOS `config.toml` as a regular file with `node_repl` paths derived from `$HOME`. The plugin framework is on, with `[plugins._default].enabled=false` and other plugin entries explicitly off. Keeps `daemon_auto_start=false`, Apps/remote plugins off, full computer-use plugins and `cua_repl` off, and the Sky notification callback removed. Terminal BEL notifications remain. |
| Claude Code | `disableBundledSkills=true` removes vendor-bundled skills and model-visible built-in commands while retaining personal/project/plugin skills. Existing Remote Control and Workflows opt-outs remain. Chrome stays off by default through the shim; web search/fetch remain available. |
| OpenCode v2 | Native browser, web search/fetch, MCP and native subagents remain enabled under the existing permissions. |
| Devin | `auto_update=false` stops automatic downloads/installation; update checks may still occur. Other harness imports are disabled. Both modes keep native subagents enabled and ban the Pi bridge; see [Devin modes](agent-setup.md#devin-free-and-fusion-modes). |
| DeepSeek Harness | Its existing launcher sets `DSH_TELEMETRY_DISABLED=1` for both TUI and headless paths. This disables OTel delivery, not the separate session-log contribution plugin. |
| Pi | Existing offline package policy, four core coding tools and explicit extensions remain. Its launch shim checks the central switch. |
| Muse | Existing telemetry opt-out remains; the Notion and Sentry MCP servers were removed from the tracked settings. No browser/tool removal was verified. |
| Antigravity CLI | Native settings remain upstream-owned. Its documented `/browser` is on demand; no supported persistent browser-off switch was verified. |
| Vercel fx | Existing automatic-update and generated-title opt-outs remain. No additional browser automation integration was found in the reviewed profile. |
| Copilot CLI (pilot) | Disables IDE auto-connect and remote session/export defaults. Native agents are candidate pins; see [qualification](copilot-native.md). |

Codex's `daemon_auto_start=false` alone still permits attaching to a running
daemon, and `codex agents` can initiate one; this is why the shim matters.
The browser plugin requires `features.plugins=true`; enabling only its
individual entry while that global switch is off would leave it inactive.
The default-off plugin policy keeps other installed plugins from being
enabled as a side effect. The native web-search settings in Codex, Claude
and OpenCode were not disabled by this cleanup.

Codex marks `browser_use`, `computer_use` and related gates as
requirements-only. CLI parsing accepts these names, but that does not prove
they control the desktop integrations. This setup uses the configured
browser plugin and MCP companion and leaves managed browser requirements
unchanged. The macOS-only generated `node_repl` companion paths require the
installed ChatGPT runtime; Linux links the shared config without that entry,
and configuration validation is not a live browser smoke test.

## Apply and check

After updating `~/usr`, review `sh sync plan`, apply with `sh sync`, and
start a fresh shell/session. `command -v codex` and `command -v claude`
should resolve to the shim directory. For a POSIX shell,
`. "$HOME/.config/sh/config.sh"` also refreshes the shared PATH.

`sh dotfiles/xsh-test.sh harness-lean` checks launcher forwarding and
failure behavior with fake upstream binaries. `sh dotfiles/dsh-launcher-test.sh`
checks the existing DeepSeek launcher. These do not authenticate or call
models. On the intended host, check the fresh tool inventory, make a normal
MCP call and exercise delegation before attributing performance gains.

## Upstream references

- Codex: [no-daemon option](https://github.com/openai/codex/blob/ead489ac4d06b13a69909173469a17be126348a4/codex-rs/tui/src/cli.rs), [startup decisions](https://github.com/openai/codex/blob/ead489ac4d06b13a69909173469a17be126348a4/codex-rs/tui/src/startup_orchestration.rs), [feature gates](https://github.com/openai/codex/blob/ead489ac4d06b13a69909173469a17be126348a4/codex-rs/features/src/lib.rs).
- Codex 0.169.0: [plugin activation defaults](https://github.com/openai/codex/blob/rust-v0.169.0/codex-rs/config/src/types.rs).
- Claude: [environment variables](https://code.claude.com/docs/en/env-vars), [settings reference](https://code.claude.com/docs/en/settings-reference).
- OpenCode: [browser catalog](https://opencode.ai/docs/tools#browser), [permission ordering](https://opencode.ai/docs/permissions).
- Devin: [automatic updates](https://docs.devin.ai/cli/reference/configuration/config-file#auto_update-user-only).
- DeepSeek: [telemetry variables](https://github.com/deepseek-ai/deepseek-harness/blob/master/apps/cli/reference/README.md).
