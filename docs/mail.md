# Agent mail reference

`agent-mail` provides durable mailboxes for agent sessions. The hub is an HTTP
JSON server. Senders can deliver while recipients are offline. A recipient can
read pending mail and advance its delivered cursor with `--ack`. The hub retains
its append-only message logs after acknowledgement.

## Hub and enrollment

Start the hub on a private network address and a persistent state directory:

```sh
agent-mail hub --listen 100.100.100.11:47831 --state /var/lib/agent-mail
```

Create a separate host token on the hub host:

```sh
agent-mail enroll --host mac --state /var/lib/agent-mail \
  --url http://100.100.100.11:47831
```

The command prints the path to the private enrollment file under the state
directory. Copy its contents privately to the recipient host at
`${XDG_CONFIG_HOME:-$HOME/.config}/agent-mail/host.json` with mode `0600`.
Keep the hub state directory private. Enrolling an existing host fails.
The HTTP listener does not provide TLS. Use a trusted encrypted network such as
the tailnet, or terminate verified TLS at a private proxy. Do not expose the
listener or its bearer tokens to an untrusted network.

## Identity and trust

An identity has the form `HOST/SESSION`. The client finds its nearest ancestor
named `claude`, `codex`, `pi`, or `opencode` and derives the session name from
its command, PID, and process start time. Set `AGENT_MAIL_SESSION` to choose an
explicit session name when no agent ancestor exists or to select another session.
Names contain ASCII letters, digits, dots, underscores, or hyphens and start with
an alphanumeric character. Session aliases are unique within a host:

```sh
agent-mail name editor
agent-mail send mac/editor 'review requested'
```

The security boundary is the user account on an enrolled host. Every session
under that account can read the same host credential and can select any identity
on that host through `AGENT_MAIL_SESSION`. By default each session derives its
own identity and reads its own mailbox. The hub refuses a host token that acts
for an identity on a different host. An enrolled host can send to any identity.
Do not share the credential with another user.

## Commands

All client commands below accept `--json`. The default output is indented JSON.

```sh
agent-mail whoami --json
agent-mail list --json
agent-mail send mac/editor 'hello' --json
agent-mail ask mac/editor 'please review' --json
agent-mail reply ASK_ID 'finished' --json
agent-mail cancel ASK_ID --json
agent-mail pending --json
agent-mail pending --ack --json
```

`list` returns identities seen during the last 24 hours. `ask` returns an ID.
The hub keeps last-seen times in memory and saves them at most once per minute
when it processes a write. Recent sightings can be lost on a hub restart.
The recipient uses that ID to reply; the sender can cancel an open ask. An ask
remains open until its recipient replies or its sender cancels it. `pending`
reads messages after the mailbox's delivered cursor. `--ack` advances that
cursor through the messages selected by the request. The hub persists the
cursor before it sends the response. If the connection fails after the hub
commits the acknowledgement, retrying `pending` will not return those messages.
The client uses a 30-second request timeout and retries a failed read once after
a timeout, connection error, or a busy-store response. Reads are `pending` without `--ack`, `list`,
`whoami`, and the hook's open-asks check. It does not retry writes, including
`pending --ack`, because they may have committed before the connection failed.
Reads can continue while a write is being persisted and see the state from
before that write until it succeeds. If a write fails, that earlier view can
remain visible until a later successful write or a hub restart.
When writes repeatedly change the store while a read is being assembled, the
hub returns a busy-store response after eight attempts.

## Hooks and MCP

Run `agent-mail hook PostToolUse` and `agent-mail hook UserPromptSubmit` as
Claude or Codex hooks. On enrolled hosts, each event reads pending mail synchronously
under the per-identity lock and emits previously unsurfaced messages in
`hookSpecificOutput.additionalContext`. The hook emits context before advancing
its cursor. A `Stop` hook reads open asks synchronously and reports them as a
blocking decision. Unconfigured hosts make no hub requests. Hook surfacing uses
a separate per-session cursor under
`${XDG_STATE_HOME:-$HOME/.local/state}/agent-mail/`, with private permissions.
Acknowledging mailbox delivery does not advance this cursor.

`agent-mail-check [--ack]` is the shared check for harnesses without hooks. It
runs `agent-mail pending --json`, prints the pending messages as one JSON array,
and reports through its exit status: 0 nothing pending, 3 mail waiting, 1
`agent-mail` failed, 2 invalid option. With `--ack` it acknowledges what it
returns, so each message wakes a session once. It is a separate launcher so the
hook reference under `tools/mail/` stays byte-identical to the one the native
`usr-hook` embeds.

Run `agent-mail mcp` as a stdio MCP server. It implements JSON-RPC 2.0 and MCP
protocol version `2025-06-18`. Its tools are `send`, `ask`, `reply`, `pending`,
`whoami`, and `list`. It declares `claude/channel` and polls the hub every three
seconds, emitting a channel notification for each message it fetches. The MCP
poll cursor is local to the server process, so restarting the server can emit
older messages again. Hook and MCP surfacing are independent.

**Delivery is not implied by tool registration.** Only Claude Code consumes the
`claude/channel` notification. Every other harness has the MCP tools and gets
its wakeup from one of the paths below. A harness with none of them can still
send mail, but it will not wake for incoming mail on its own. This is a
documented capability difference, not a promise that every MCP client processes
channel messages.

| Harness | Wakeup path |
| --- | --- |
| Claude Code | Channel notification, plus the tracked `PostToolUse`, `UserPromptSubmit` and `Stop` hooks |
| Codex | Retired from sync: the tracked `UserPromptSubmit`, `PostToolUse` and `Stop` hooks stay in `dotfiles/base/.codex/config.toml` (trusted hashes kept by `sh tools/hook-fastpath/replay.sh codex-trust --write`), but `~/.codex` is no longer linked |
| Pi | The `agent-mail.js` extension runs `agent-mail-check --ack` before each agent run and adds the messages as a context message when the exit status is 3; scoped workers skip it, and sync no longer registers the MCP server for Pi |
| OpenCode | No hook runs. Poll explicitly: call `pending` (without `ack`) at the start of each turn and before reporting completion, then `pending` with `ack` once the messages are handled. `agent-mail-check` is the shell form |
| XFX | The scoped FX_HOME profile wires the mail hooks on `UserPromptSubmit`, `PostToolUse` and `Stop` beside the `agent-mail` MCP server; interactive sync registration is below |
| Devin, Antigravity, Copilot, fx, Grok Build, Muse | No `agent-mail` registration; these harnesses neither send nor receive mail |

`sh dotfiles/xsh-test.sh mail` (source `dotfiles/mail-test.xsh`) proves each row
offline against a scratch hub: it runs the registered Claude and Codex hook
commands, runs the Pi extension against a fake Pi API, checks the OpenCode
registration and its poll step, runs `agent-mail-check`, and fails when
`harnesses.json` enables a harness the table does not declare.

The same distinction applies to identity. The session name is derived from the
nearest ancestor agent process, including Claude, Codex, Pi, OpenCode, Devin,
Antigravity, DeepSeek, fx and Muse. A harness boundary that starts
an agent under a different executable (a `node` launcher around Pi, for
instance) must set `AGENT_MAIL_SESSION` explicitly, and the MCP server and the
wakeup path must see the same value, so the mailbox stays stable and they agree.
The code-mode lifecycle and mail checks set it explicitly. Pi's mail
registration is retired; `sh sync` removes an owned old registration from
`~/.pi/agent/mcp.json` and preserves foreign servers.

## Harness registration

`sh sync` registers the same `agent-mail mcp` stdio server for every harness it
configures:

| Harness | Where the entry lives |
| --- | --- |
| Claude Code | `agent-mail` in `~/.claude.json` `mcpServers`, written by the `mail-mcp` task in `tools/sync/sync_bridges.xsh` |
| Pi | Retired: the same task removes an owned `agent-mail` entry from `~/.pi/agent/mcp.json` `mcpServers` and preserves foreign servers |
| XFX | `agent-mail` in `~/.fx/profiles/interactive/mcp.json` `mcp`, written by the same task while the `xfx` switch is on |
| Codex | the tracked `[mcp_servers.agent-mail]` entry in `dotfiles/base/.codex/config.toml` (not linked into `~/.codex`) |
| OpenCode | the tracked `mcp.servers.agent-mail` entry in `~/.config/opencode/opencode.json` |

The tracked Claude hooks in `dotfiles/base/.claude/settings.json` run
`usr-hook mail PostToolUse`, `usr-hook mail UserPromptSubmit` and
`usr-hook mail Stop` when `~/.local/bin/usr-hook` is installed, and otherwise
`agent-mail hook PostToolUse`, `agent-mail hook UserPromptSubmit` and
`agent-mail hook Stop`. The same tracked hooks remain in
`dotfiles/base/.codex/config.toml`, but the retired `~/.codex` context is no
longer linked. Claude stops a mail hook after 10 seconds, so a
hub that does not answer cannot hold up a tool call for longer; the message is
shown at a later hook. The native hook answers the same way; it runs the
`agent-mail` reference for anything it cannot prove
([details](../tools/usr-hook/README.md#mail)). An entry or file sync did not create is never adopted:
an `agent-mail` entry that is not this server form is refused, and unrelated
MCP servers are preserved. `sh sync` and `sh sync uninstall` also retire the
earlier Intercom installation: the companion launchers in `~/.local/bin`, the
installs under `~/.local/share/agent-intercom`, the `claude-intercom` MCP entry,
`~/.pi/agent/intercom`, and an owned OpenCode `plugins` registration. Files that
do not belong to that installation are kept and reported.

Registration needs the private host credential at
`${XDG_CONFIG_HOME:-$HOME/.config}/agent-mail/host.json`. Without it the MCP
server and the CLI exit with a missing-credential error, the Claude hooks do
nothing, and sync prints that the host is not enrolled. An insecure credential
is an error everywhere.

A successful send confirms the hub saved the message, not that a recipient read
it. Acknowledgement is explicit and does not prove an agent acted on a message.
Ask, reply, and cancel updates use a recoverable transaction across their
mailbox and ask state. A request interrupted after the hub commits may have
taken effect even if the client does not receive a response.
The hub and client state contain message text and should stay private.
