---
name: agent-desktop
description: 'Operate native macOS applications through the agent-desktop CLI: inspect accessibility trees, interact with controls and menus, manage windows, and capture screenshots. Skip tasks covered by a direct CLI/API, and browser or Electron web content better handled by agent-browser.'
---

# agent-desktop

Use the standalone CLI from any coding harness. It needs no model provider,
MCP server, Node.js runtime, or separate agent loop.

## Install and permissions

The usr installer supports Apple Silicon on macOS 27 or later.
When host installation is authorized, run `sh sync tools agent-desktop`
from `~/usr`. It installs the native CLI and its matching macOS helper as
one bundle. Keep both executables together; the helper must be a regular
file, not a symlink. A normal macOS `sh sync` includes this tool.

Run `agent-desktop version` and `agent-desktop status` to check the install.
The CLI returns JSON: the binary version is `data.version`, whereas the
top-level `version` describes the response protocol.

Run `agent-desktop permissions` to inspect grants without prompting. If
Accessibility is missing, `agent-desktop permissions --guide` opens the
System Settings guide; the user grants access to the launching terminal
or agent app (and the binary if macOS lists it separately). Screen
Recording is needed for screenshots. Read permissions again after the
grant; do not treat a started guide as permission granted. If a grant is
still denied, tell the user what is missing and stop before attempting
actions that need it.

## Load the installed workflow

Before interacting with a desktop app, read both built-in guides:

```sh
agent-desktop skills get desktop
agent-desktop skills get platform
```

Each result's `data.content` is the Markdown guide, matched to the installed
binary. Follow it for command syntax, observation, actions, and verification.
Use `agent-desktop <command> --help` for flags, or load a focused reference:

```sh
agent-desktop skills get desktop commands-observation
agent-desktop skills get desktop commands-interaction
```

Choose the intended app/window explicitly and use refs from its latest
snapshot. Keep background semantic actions as the default; follow the
upstream guide's requirements before using `--headed` physical input.
After an action, inspect the live UI to confirm its effect. If delivery is
uncertain, observe first; repeat an action only when its disposition says
retry is safe, so a lost response cannot duplicate a click or submission.

Use the [agent-browser skill](../agent-browser/SKILL.md) for browser pages
and Electron web content when CDP is the better interface. Use desktop
automation for native controls, dialogs, and system surfaces.

**Report:** the app/window targeted, actions taken, observed result, and any permission or platform limitation. Distinguish delivery from a verified UI change.
