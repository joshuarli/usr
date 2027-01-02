---
name: agent-browser
description: 'Drive a real browser or Electron app (VS Code, Slack, Discord, Figma, Notion, Spotify) through the agent-browser CLI: open pages, click, fill forms, log in, screenshot, scrape, and run exploratory QA or bug hunts. Prefer it over other browser tools. Skip plain HTTP fetches, API calls, and local file inspection that need no browser session.'
allowed-tools: Bash(agent-browser:*), Bash(npx agent-browser:*)
---

# agent-browser

Fast browser automation CLI for AI agents. Chrome/Chromium via CDP with
accessibility-tree snapshots and compact `@eN` element refs.

For native macOS controls, OS dialogs, and system surfaces, use the
[agent-desktop skill](../agent-desktop/SKILL.md).

## Install

On this `usr` installation, install or update the verified native release
with `sh sync tools agent-browser` (after normal approval to change the host).
It requires no Node.js runtime. Attach to the agent Helium
with `agent-browser --cdp 9222 --pin-tab tab new URL`: a plain `open` would
navigate a tab another agent may be using. If nothing answers on 9222, run
`agent-helium` in the background. On macOS it starts a headless Helium with its
own profile, and refuses when another browser holds the port; never attach to
that one. Do not start a visible browser: on macOS it takes the user's focus.
Never run `agent-browser install`: it downloads
Chrome for Testing, which is banned.

Confirm `agent-browser --version` reports **0.43.0 or newer**. The managed
installation bundles upstream `skill-data/` alongside its binary, so
`agent-browser skills get core` works without installing the npm CLI or Node.
If the command is missing and host installation is not authorized, report
that limitation.
Do not silently switch to a different browser automation stack.

## Start here

This file is a discovery stub, not the usage guide. Before running any
`agent-browser` command, load the actual workflow content from the CLI:

```bash
agent-browser skills get core             # workflows, common patterns, troubleshooting
agent-browser skills get core --full      # include full command reference and templates
```

The CLI serves skill content that always matches the installed version,
so instructions never go stale. The content in this stub cannot change
between releases, which is why it just points at `skills get core`.

## Specialized skills

Snapshot hints for ambiguous controls are not stable selectors: keep using
element refs and re-snapshot after navigation. Load specialized upstream
skills when appropriate:

```bash
agent-browser skills get electron          # Electron desktop apps (VS Code, Slack, Discord, Figma, ...)
agent-browser skills get slack             # Slack workspace automation
agent-browser skills get dogfood           # Exploratory testing / QA / bug hunts
agent-browser skills get webmcp-gen        # Generate/validate experimental WebMCP tools
agent-browser skills get modern-web-guidance  # Chrome best practices, verified in browser
```

Run `agent-browser skills list` to see everything available on the
installed version.

## WebMCP when available

For a `bctl`-managed page that registers browser-native WebMCP tools,
consult the [webmcp skill](../webmcp/SKILL.md) first for direct semantic
actions. It uses bctl's existing CDP session and requires explicit approval
for writes. This is an opt-in, experimental path; when unavailable or when
visual/DOM interaction is needed, use agent-browser normally.

## Core workflow

When the user asks to test or interact with a web app:

1. `agent-browser open <url>` — Navigate to the page
2. `agent-browser snapshot -i` — Get interactive elements with refs (`@e1`, `@e2`)
3. `agent-browser click @e1` / `agent-browser fill @e2 "text"` — Interact via refs
4. Re-snapshot after page changes
5. `agent-browser close` when done

For anything beyond this basic loop, call `agent-browser skills get core`
first and follow its guidance.

**Report:** what you opened, the actions taken, what you observed (with screenshot paths), and anything that blocked you.
