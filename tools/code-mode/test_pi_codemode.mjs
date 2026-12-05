#!/usr/bin/env node
// Offline Pi Code Mode qualification against the installed runtime: a loopback provider scripts
// the model's tool calls, and fetch to any other host throws.
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

if (!process.argv[2]) throw new Error("usage: test_pi_codemode.mjs RUNTIME_DIRECTORY");
const runtime = resolve(process.argv[2]);
const root = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "pi-codemode-"));
let server;
try {
const agentDir = join(root, "agent");
const cwd = join(root, "workspace");
mkdirSync(agentDir, { recursive: true });
mkdirSync(cwd);
writeFileSync(join(cwd, "alpha.txt"), "alpha contents\n");
Object.assign(process.env, { HOME: root, XDG_CONFIG_HOME: join(root, "config"), XDG_DATA_HOME: join(root, "data"),
  PI_CODING_AGENT_DIR: agentDir, PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1" });
const realFetch = globalThis.fetch;
globalThis.fetch = (input, init) => {
  const url = new URL(typeof input === "string" || input instanceof URL ? input : input.url);
  if (url.hostname !== "127.0.0.1") throw new Error("fixture denied network: " + url.hostname);
  return realFetch(input, init);
};

let plan = [];
const requests = [];
const providerErrors = [];
server = createServer(async (request, response) => {
  let raw = "";
  for await (const chunk of request) raw += chunk;
  const body = JSON.parse(raw);
  requests.push(body);
  const step = plan.shift();
  if (!step) {
    providerErrors.push("provider fixture received an unplanned request");
    response.writeHead(500).end();
    return;
  }
  response.writeHead(200, { "content-type": "text/event-stream" });
  const send = (delta, finish_reason = null) => response.write("data: " + JSON.stringify({ id: "fixture", object: "chat.completion.chunk",
    created: 1, model: body.model, choices: [{ index: 0, delta, finish_reason }] }) + "\n\n");
  if (step.code !== undefined) {
    send({ role: "assistant", tool_calls: [{ index: 0, id: "call_" + requests.length, type: "function",
      function: { name: "codemode", arguments: JSON.stringify({ code: step.code }) } }] });
    send({}, "tool_calls");
  } else {
    send({ role: "assistant", content: step.text });
    send({}, "stop");
  }
  response.end("data: [DONE]\n\n");
});
await new Promise(done => server.listen(0, "127.0.0.1", done));
writeFileSync(join(agentDir, "models.json"), JSON.stringify({ providers: { fixture: {
  baseUrl: "http://127.0.0.1:" + server.address().port + "/v1", api: "openai-completions", apiKey: "fixture-only",
  models: [{ id: "fixture-model", name: "Fixture", reasoning: false, contextWindow: 64000, maxTokens: 4096, input: ["text"] }] } } }));

const pkg = join(runtime, "node_modules/@earendil-works/pi-coding-agent/dist/index.js");
const { ModelRuntime, DefaultResourceLoader, SettingsManager, SessionManager, createAgentSession, createCodemodeExtension } =
  await import(pathToFileURL(pkg).href);

const toolNames = body => (body.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
const toolMessage = body => body.messages.filter(message => message.role === "tool").map(message =>
  typeof message.content === "string" ? message.content : message.content.map(part => part.text ?? "").join("")).join("\n");

async function run({ tools, mode = "on", code, blockBash = false }) {
  plan = [{ code }, { text: "done" }];
  requests.length = 0;
  const hooks = [];
  const modelRuntime = await ModelRuntime.create({ authPath: join(agentDir, "auth.json"), modelsPath: join(agentDir, "models.json") });
  const settingsManager = SettingsManager.inMemory({ retry: { enabled: false }, compaction: { enabled: false }, codemode: { mode } });
  const loader = new DefaultResourceLoader({ cwd, agentDir, settingsManager, noExtensions: true, noSkills: true, noPromptTemplates: true,
    noThemes: true, noContextFiles: true, extensionFactories: [createCodemodeExtension(), pi => {
      pi.on("tool_call", event => {
        hooks.push({ phase: "call", name: event.toolName, parent: event.parentToolCallId ?? null });
        if (blockBash && event.toolName === "bash") return { block: true, reason: "fixture policy denies bash" };
      });
      pi.on("tool_result", event => { hooks.push({ phase: "result", name: event.toolName, parent: event.parentToolCallId ?? null, isError: event.isError }); });
    }] });
  await loader.reload();
  assert.deepEqual(loader.getExtensions().errors, []);
  const { session } = await createAgentSession({ cwd, agentDir, modelRuntime, model: modelRuntime.getModel("fixture", "fixture-model"),
    settingsManager, sessionManager: SessionManager.inMemory(cwd), resourceLoader: loader, tools });
  try {
    await session.bindExtensions({});
    await session.prompt("Run the fixture script.");
  } finally {
    await session.extensionRunner.emit({ type: "session_shutdown" });
    session.dispose();
  }
  assert.deepEqual(providerErrors, []);
  assert.equal(plan.length, 0, "the agent did not consume every planned response");
  return { offered: toolNames(requests[0]), result: toolMessage(requests[1]), toolMessages: requests[1].messages.filter(m => m.role === "tool").length, hooks };
}

const results = {};
{
  // Hybrid: ordinary tools stay declared; one script batches reads and a command, and only its output returns.
  const hybrid = await run({ tools: ["read", "bash", "codemode"], code: [
    "const [ok, missing] = await Promise.allSettled([tools.read({ path: 'alpha.txt' }), tools.read({ path: 'missing.txt' })]);",
    "text(ok.status + ':' + ok.value.trim());",
    "text(missing.status);",
    "const echoed = await tools.bash({ command: 'printf nested-bash' });",
    "return typeof echoed === 'string' ? echoed : JSON.stringify(echoed);"].join("\n") });
  assert.deepEqual(hybrid.offered, ["bash", "codemode", "read"]);
  assert.equal(hybrid.toolMessages, 1, "nested results must not reach the model as separate tool messages");
  assert.match(hybrid.result, /fulfilled:alpha contents/);
  assert.match(hybrid.result, /rejected/);
  assert.match(hybrid.result, /nested-bash/);
  const parent = hybrid.hooks.find(hook => hook.name === "codemode" && hook.phase === "call");
  assert.ok(parent && parent.parent === null, JSON.stringify(hybrid.hooks));
  const nested = hybrid.hooks.filter(hook => hook.phase === "call" && hook.name !== "codemode");
  assert.deepEqual(nested.map(hook => hook.name).sort(), ["bash", "read", "read"], JSON.stringify(hybrid.hooks));
  assert.ok(nested.every(hook => hook.parent), "nested tool_call hooks must carry parentToolCallId");
  results.hybrid = { offered: hybrid.offered, nestedCalls: nested.length };

  // A tool_call hook that blocks bash also blocks it inside a script, before it runs.
  const marker = join(cwd, "blocked-marker");
  const blocked = await run({ tools: ["read", "bash", "codemode"], blockBash: true, code: [
    "try { await tools.bash({ command: 'touch blocked-marker' }); text('ran'); }",
    "catch (error) { text('blocked: ' + error.message); }"].join("\n") });
  assert.match(blocked.result, /blocked: .*fixture policy denies bash/);
  assert.equal(existsSync(marker), false);
  results.hookBlock = "nested bash blocked by tool_call hook; no side effect";

  // A read-only loadout with codemode cannot reach bash or write through a script.
  const scout = await run({ tools: ["read", "codemode"], code: [
    "const attempt = async call => { try { await call(); return 'ran'; } catch (error) { return error.message.split(' does not exist')[0] + ' missing'; } };",
    "text(JSON.stringify([await attempt(() => tools.bash({ command: 'touch scout-marker' })),",
    "  await attempt(() => tools.write({ path: 'scout-marker', content: 'x' }))]));",
    "text(JSON.stringify(ALL_TOOLS.map(t => t.name)));"].join("\n") });
  assert.deepEqual(scout.offered, ["codemode", "read"]);
  assert.match(scout.result, /\["tools\.bash missing","tools\.write missing"\]/);
  assert.match(scout.result, /\["read"\]/);
  assert.equal(existsSync(join(cwd, "scout-marker")), false);
  results.readOnly = "bash and write unreachable from a read+codemode loadout";

  // Only mode: direct tools leave the model's declarations but stay callable from scripts.
  const only = await run({ tools: ["read", "bash", "codemode"], mode: "only", code: "return (await tools.read({ path: 'alpha.txt' })).trim();" });
  assert.deepEqual(only.offered, ["codemode"]);
  assert.match(only.result, /alpha contents/);
  results.only = { offered: only.offered };
  console.log(JSON.stringify({ ok: true, node: process.version, platform: process.platform + "-" + process.arch, results }));
}
} finally {
  if (server?.listening) await new Promise(done => server.close(done));
  rmSync(root, { recursive: true, force: true });
}
