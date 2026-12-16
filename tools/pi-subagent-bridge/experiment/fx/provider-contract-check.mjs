import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const repo = fileURLToPath(new URL('../../../../', import.meta.url))
const settings = JSON.parse(readFileSync(join(repo, 'tools/sync/fx-settings.json'), 'utf8'))
const provider = settings.provider
const connection = settings.providers[provider]
const modelId = settings.models[provider]
const declared = connection.model_metadata[modelId]
const [command, ...args] = connection.auth.command
const authText = execFileSync(command, args, { encoding: 'utf8', env: process.env, timeout: 20000 })
const auth = JSON.parse(authText)
assert.ok(typeof auth.token === 'string' && auth.token.length > 0, 'credential helper returned no token')
assert.ok(auth.headers && typeof auth.headers === 'object', 'credential helper returned no headers')
const headers = { authorization: 'Bearer ' + auth.token, ...auth.headers, accept: 'application/json' }
const url = connection.base_url.replace(/\/$/, '') + '/models'
const response = await fetch(url, { headers, signal: AbortSignal.timeout(20000) })
const body = await response.text()
if (!response.ok) throw new Error(`provider models request failed: HTTP ${response.status} ${body.slice(0, 200)}`)
const payload = JSON.parse(body)
const list = Array.isArray(payload) ? payload : Array.isArray(payload.data) ? payload.data : Array.isArray(payload.models) ? payload.models : []
const model = list.find(entry => entry?.id === modelId || entry?.name === modelId || entry?.slug === modelId)
if (!model) throw new Error(`provider metadata did not include model ${modelId}`)

const actualContext = model.limit?.context ?? model.context_window ?? null
const actualOutput = model.limit?.output ?? model.limit?.max_output_tokens ?? model.max_output_tokens ?? null
const actualToolUse = model.capabilities?.tools?.supported ?? model.supports_tool_use ?? null
const actualVision = Array.isArray(model.modalities?.input)
  ? model.modalities.input.some(value => typeof value === 'string' && value.startsWith('image/'))
  : model.supports_vision ?? null
const actualEfforts = model.capabilities?.reasoning?.effort ?? model.reasoning_efforts ?? null
const declaredEfforts = Object.keys(declared.reasoning_efforts).sort()
const reportedEfforts = Array.isArray(actualEfforts) ? [...actualEfforts].sort() : actualEfforts ? Object.keys(actualEfforts).sort() : []
const actualBaseUrl = model.api?.['chat-completions']?.base_url ?? model.api?.chatCompletions?.base_url ?? null
const missingDeclaredEfforts = declaredEfforts.filter(effort => !reportedEfforts.includes(effort))
const missingActualEfforts = reportedEfforts.filter(effort => !declaredEfforts.includes(effort))
const comparisons = {
  protocol: { declared: connection.protocol, actual: 'openai-chat-completions', match: connection.protocol === 'openai-chat-completions' },
  base_url: { declared: connection.base_url, actual: actualBaseUrl, match: actualBaseUrl === connection.base_url },
  context_window: { declared: declared.context_window, actual: actualContext, match: declared.context_window === actualContext },
  max_output_tokens: { declared: declared.max_output_tokens, actual: actualOutput, match: declared.max_output_tokens === actualOutput },
  supports_tool_use: { declared: declared.supports_tool_use, actual: actualToolUse, match: declared.supports_tool_use === actualToolUse },
  supports_vision: { declared: declared.supports_vision, actual: actualVision, match: declared.supports_vision === actualVision },
  reasoning_efforts: {
    declared: declaredEfforts,
    actual: reportedEfforts,
    declared_not_in_actual: missingDeclaredEfforts,
    actual_not_in_declared: missingActualEfforts,
    match: missingDeclaredEfforts.length === 0 && missingActualEfforts.length === 0,
  },
}
const mismatches = Object.entries(comparisons).filter(([, value]) => !value.match).map(([name]) => name)
console.log(JSON.stringify({
  request: { method: 'GET', url, model: modelId, headers_sent: Object.keys(headers).sort() },
  http_status: response.status,
  response_bytes: body.length,
  models_count: list.length,
  comparisons,
  actual: {
    id: model.id,
    modalities_input: model.modalities?.input ?? null,
    capabilities_reasoning: model.capabilities?.reasoning ?? null,
    capabilities_tools: model.capabilities?.tools ?? null,
    limit: model.limit ?? null,
    api: model.api ?? null,
    compatibility: model.compatibility ?? model.api?.['chat-completions']?.compatibility ?? null,
    go: model.go ?? null,
    training: model.training ?? null,
    zdr: model.zdr ?? null,
  },
  mismatches,
}, null, 2))
