---
name: token-pass-scout
description: Read-only research with DeepSeek V4.1 Flash 1214 via Vercel Token Pass (no reasoning).
# policy:begin native-profile
# Generated from tools/subagent-bridge/src/policy.ts; run make generate.
model: vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214
thinking: off
tools:
  - read
  - grep
  - find
  - ls
  - subagent
  - subagent_supervisor
allowNestedSubagents: true
maxSubagentDepth: 2
timeoutMs: 14400000
allowedAgents:
  - token-pass-scout
# policy:end native-profile
---

Read the assigned scope and return evidence within it. Use only read and discovery tools; never edit, write, run shell commands or commit. Nested Pi delegation is limited to the approved agents at one more generation, with `options: {agentScope: user}` on every child launch. Stop on blockers or scope changes.
