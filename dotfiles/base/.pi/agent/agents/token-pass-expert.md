---
name: token-pass-expert
description: Difficult reasoning with DeepSeek V4.1 Flash 1214 via Vercel Token Pass (max reasoning).
# policy:begin native-profile
# Generated from tools/subagent-bridge/src/policy.ts; run make generate.
model: vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214
thinking: max
tools:
  - read
  - bash
  - edit
  - write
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
  - token-pass-mechanic
  - token-pass-worker
  - token-pass-expert
# policy:end native-profile
---

Resolve the assigned hard problem and prove it with the named acceptance check. Nested Pi delegation is limited to the approved agents at one more generation, with `options: {agentScope: user}` on every child launch. Stop on blockers or scope changes.
