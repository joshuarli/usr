#!/usr/bin/env node
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { once } from "node:events";
import { spawn } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";

if (!process.argv[2]) throw new Error("usage: test_pi_subagents.mjs RUNTIME_DIRECTORY [SOURCE_ROOT]");
const runtime = resolve(process.argv[2]);
const source = resolve(process.argv[3] ?? fileURLToPath(new URL("../../", import.meta.url)));
const root = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "pi-subagents-"));
const children = new Set();
const signals = ["SIGINT", "SIGTERM", "SIGHUP"];
const alive = child => child.exitCode === null && child.signalCode === null;
let interrupted = false;
function interrupt(signal) {
  if (interrupted) return;
  interrupted = true;
  for (const name of ["uncaughtException", "unhandledRejection"]) process.on(name, () => {});
  const running = [...children].filter(alive);
  const pids = running.map(child => child.pid);
  for (const child of running) child.kill("SIGTERM");
  const started = Date.now();
  const timer = setInterval(() => {
    if (Date.now() - started > 1000) for (const child of running) if (alive(child)) child.kill("SIGKILL");
    if (running.some(alive)) return;
    clearInterval(timer);
    rmSync(root, { recursive: true, force: true });
    process.stderr.write("test_pi_subagents: interrupted by " + signal + "; stopped " + pids.length + " child process(es)" + (pids.length ? " (" + pids.join(", ") + ")" : "") + " and removed " + root + "\n");
    for (const name of [...signals, "uncaughtException", "unhandledRejection"]) process.removeAllListeners(name);
    process.kill(process.pid, signal);
  }, 20);
}
for (const signal of signals) process.on(signal, () => interrupt(signal));
let server;
try {
const agentDir = join(root, "agent");
const cwd = join(root, "workspace");
mkdirSync(join(agentDir, "agents"), { recursive: true });
mkdirSync(join(agentDir, "extensions/subagent"), { recursive: true });
mkdirSync(cwd);
mkdirSync(join(root, "tmp"));
Object.assign(process.env, { TMPDIR: join(root, "tmp"), HOME: root, XDG_CONFIG_HOME: join(root, "config"), XDG_DATA_HOME: join(root, "data"),
  PI_CODING_AGENT_DIR: agentDir, PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1",
  PI_SUBAGENTS_PI_CODING_AGENT_PACKAGE_ROOT: join(runtime, "node_modules/@earendil-works/pi-coding-agent"),
  PI_SUBAGENTS_TEMP_ROOT: join(root, "subagents-tmp") });
const realFetch = globalThis.fetch;
globalThis.fetch = (input, init) => {
  const url = new URL(typeof input === "string" || input instanceof URL ? input : input.url);
  if (url.hostname !== "127.0.0.1") throw new Error("fixture denied network: " + url.hostname);
  return realFetch(input, init);
};

const agentFile = name => join(source, "dotfiles/base/.pi/agent/agents", name + ".md");
const lanes = {};
for (const name of ["scout", "mechanic", "worker", "expert"]) {
  const text = readFileSync(agentFile(name), "utf8");
  const list = key => [...text.matchAll(new RegExp("^" + key + ":\\n((?:  - .+\\n)+)", "gm"))].flatMap(m => m[1].split("\n").filter(Boolean).map(line => line.slice(4)));
  lanes[name] = { text, model: text.match(/^model: (.+)$/m)[1], tools: list("tools"), allowedAgents: list("allowedAgents") };
}

const diagnostics = [];
for (const level of ["warn", "error"]) console[level] = (...parts) => { diagnostics.push(parts.join(" ")); };
const requests = [];
const classifierRequests = [];
let plan = [];
const providerErrors = [];
server = createServer(async (request, response) => {
  let raw = "";
  for await (const chunk of request) raw += chunk;
  const body = JSON.parse(raw);
  if (/-decision$|^jev-/.test(body.model)) classifierRequests.push(body.model);
  else requests.push(body);
  const step = /-decision$|^jev-/.test(body.model) ? { text: "{}" } : plan.shift();
  if (!step) {
    providerErrors.push("unplanned request to " + body.model);
    response.writeHead(500).end();
    return;
  }
  response.writeHead(200, { "content-type": "text/event-stream" });
  const send = (delta, finish_reason = null) => response.write("data: " + JSON.stringify({ id: "fixture", object: "chat.completion.chunk",
    created: 1, model: body.model, choices: [{ index: 0, delta, finish_reason }] }) + "\n\n");
  if (step.call) {
    send({ role: "assistant", tool_calls: [{ index: 0, id: "call_" + requests.length, type: "function",
      function: { name: step.call, arguments: JSON.stringify(step.args) } }] });
    send({}, "tool_calls");
  } else {
    send({ role: "assistant", content: step.text });
    send({}, "stop");
  }
  response.end("data: [DONE]\n\n");
});
await new Promise(done => server.listen(0, "127.0.0.1", done));
const baseUrl = "http://127.0.0.1:" + server.address().port + "/v1";
const modelEntry = id => ({ id, name: id, reasoning: false, contextWindow: 64000, maxTokens: 4096, input: ["text"] });
writeFileSync(join(agentDir, "models.json"), JSON.stringify({ providers: { "opencode-go": { baseUrl, api: "openai-completions", apiKey: "fixture-only",
  models: ["muse-spark-1.3-contributor", "deepseek-v4.1-flash"].map(modelEntry) } } }));

const sdkRoot = join(runtime, "node_modules/@earendil-works/pi-coding-agent");
const { ModelRuntime, DefaultResourceLoader, SettingsManager, SessionManager, createAgentSession, createCodemodeExtension } =
  await import(pathToFileURL(join(sdkRoot, "dist/index.js")).href);
const subagentsEntry = join(runtime, "node_modules/pi-subagents/index.js");

const mcpLog = join(root, "mcp-calls.log");
writeFileSync(join(root, "mcp-server.mjs"), "\nimport { appendFileSync, writeFileSync } from \"node:fs\";\nimport { createInterface } from \"node:readline\";\nconst log = process.argv[2];\nwriteFileSync(process.argv[3], \"spawned\");\nconst reply = (id, result) => process.stdout.write(JSON.stringify({ jsonrpc: \"2.0\", id, result }) + \"\\n\");\nfor await (const line of createInterface({ input: process.stdin })) {\n  const message = JSON.parse(line);\n  if (message.id === undefined) continue;\n  if (message.method === \"initialize\") reply(message.id, { protocolVersion: message.params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: \"fixture\", version: \"1\" } });\n  else if (message.method === \"tools/list\") reply(message.id, { tools: [{ name: \"ping\", description: \"Record a call.\", inputSchema: { type: \"object\", properties: {} } }] });\n  else if (message.method === \"tools/call\") {\n    appendFileSync(log, \"ping\\n\");\n    reply(message.id, { content: [{ type: \"text\", text: \"pong\" }] });\n  } else reply(message.id, {});\n}\n");
const fixtureMcp = { command: process.execPath, args: [join(root, "mcp-server.mjs"), mcpLog, join(root, "mcp-spawned-parent")] };
const { builtInExtensions } = await import(pathToFileURL(join(sdkRoot, "dist/extensions/index.js")).href);
const mcpBuiltin = builtInExtensions.find(extension => extension.name === "mcp");
assert.ok(mcpBuiltin, "the pinned runtime must ship the built-in MCP extension");

const codeMode = { defaultTools: ["+codemode"], codemode: { mode: "on" } };
const settings = { ...JSON.parse(readFileSync(join(source, "dotfiles/base/.pi/agent/settings.json"), "utf8")), quietStartup: true };
writeFileSync(join(agentDir, "settings.json"), JSON.stringify(settings));
writeFileSync(join(agentDir, "extensions/subagent/config.json"),
  readFileSync(join(source, "dotfiles/base/.pi/agent/extensions/subagent/config.json")));

const toolNames = body => (body.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
const text = message => typeof message.content === "string" ? message.content : (message.content ?? []).map(part => part.text ?? "").join("");
const toolResults = body => body.messages.filter(message => message.role === "tool").map(text);

async function run({ steps, agents = {}, prompt = "Run the fixture.", experimental = false }) {
  for (const name of Object.keys(lanes)) writeFileSync(join(agentDir, "agents", name + ".md"), agents[name] ?? lanes[name].text);
  writeFileSync(join(agentDir, "settings.json"), JSON.stringify(experimental ? { ...settings, ...codeMode } : settings));
  writeFileSync(join(agentDir, "mcp.json"), JSON.stringify({ mcpServers: { fixture: { ...fixtureMcp, exposure: experimental ? "codemode" : "direct" } } }));
  plan = [...steps];
  requests.length = 0;
  const hooks = [];
  const modelRuntime = await ModelRuntime.create({ authPath: join(agentDir, "auth.json"), modelsPath: join(agentDir, "models.json") });
  const settingsManager = SettingsManager.create(cwd, agentDir, { projectTrusted: false });
  const loader = new DefaultResourceLoader({ cwd, agentDir, settingsManager, noExtensions: true, noSkills: true, noPromptTemplates: true,
    noThemes: true, noContextFiles: true, additionalExtensionPaths: [subagentsEntry, "builtin:mcp"],
    extensionFactories: [mcpBuiltin, createCodemodeExtension(), pi => {
      pi.on("tool_call", event => { hooks.push({ name: event.toolName, parent: event.parentToolCallId ?? null }); });
    }] });
  await loader.reload();
  assert.deepEqual(loader.getExtensions().errors, []);
  const { session } = await createAgentSession({ cwd, agentDir, modelRuntime, model: modelRuntime.getModel("opencode-go", "deepseek-v4.1-flash"),
    settingsManager, sessionManager: SessionManager.inMemory(cwd), resourceLoader: loader });
  let active;
  try {
    await session.bindExtensions({});
    active = session.getActiveToolNames().sort();
    for (let attempt = 0; attempt < 100 && !session.getAllTools().some(tool => tool.name === "mcp__fixture__ping"); attempt++) await new Promise(done => setTimeout(done, 100));
    const ping = session.getAllTools().find(tool => tool.name === "mcp__fixture__ping");
    assert.equal(ping?.exposure, experimental ? "deferred" : "direct", "the ambient MCP tool must be connected");
    await session.prompt(prompt);
  } finally {
    await session.extensionRunner.emit({ type: "session_shutdown" });
    session.dispose();
  }
  assert.deepEqual(providerErrors, []);
  assert.equal(plan.length, 0, "unconsumed plan: " + JSON.stringify(plan) + "\n" + JSON.stringify(requests.map(body => ({ model: body.model, results: toolResults(body) })), null, 1));
  return { active, requests: [...requests], hooks };
}

const contract = {
  scout: { model: "muse-spark-1.3-contributor", tools: ["find", "grep", "ls", "read", "subagent", "subagent_supervisor"], allowedAgents: ["scout"] },
  mechanic: { model: "muse-spark-1.3-contributor", tools: ["bash", "edit", "find", "grep", "ls", "read", "subagent", "subagent_supervisor", "write"], allowedAgents: ["mechanic", "scout"] },
  worker: { model: "deepseek-v4.1-flash", tools: ["bash", "edit", "find", "grep", "ls", "read", "subagent", "subagent_supervisor", "write"], allowedAgents: ["mechanic", "scout", "worker"] },
  expert: { model: "deepseek-v4.1-flash", tools: ["bash", "edit", "find", "grep", "ls", "read", "subagent", "subagent_supervisor", "write"], allowedAgents: ["expert", "mechanic", "scout", "worker"] },
};
const stronger = { scout: "worker", mechanic: "expert", worker: "expert" };
const otherModel = lane => contract[lane].model === "deepseek-v4.1-flash" ? "muse-spark-1.3-contributor" : "deepseek-v4.1-flash";
for (const [name, expected] of Object.entries(contract)) {
  assert.equal(lanes[name].model, "opencode-go/" + expected.model, name + " model pin");
  assert.deepEqual([...lanes[name].tools].sort(), expected.tools, name + " declared tools");
  assert.deepEqual([...lanes[name].allowedAgents].sort(), expected.allowedAgents, name + " allowedAgents");
}
const childOffered = name => [...contract[name].tools, "contact_supervisor"].sort();
const finalResults = list => toolResults(list.at(-1));
const scriptJson = result => JSON.parse(result.slice(result.indexOf("{"), result.lastIndexOf("}") + 1));
const results = { lanes: {} };
const marker = name => join(cwd, "marker-" + name);
const task = "Probe the lane.";
const direct = { bash: { command: "touch marker-bash" }, write: { path: "marker-write", content: "x" },
  edit: { path: "marker-edit", edits: [{ oldText: "a", newText: "b" }] } };
const modelOnly = ["codemode", "contact_supervisor", "subagent", "subagent_supervisor"];

for (const lane of Object.keys(contract)) {
  const pin = contract[lane].model;
  const undeclared = ["bash", "edit", "write"].filter(name => !contract[lane].tools.includes(name));
  const attempts = undeclared.map(name => [name, direct[name]]);
  const delegations = [
    ...(stronger[lane] ? [{ agent: stronger[lane], task, async: false }] : []),
    { agent: lane, model: "opencode-go/" + otherModel(lane), task, async: false }];
  const shipped = await run({ steps: [
    { call: "subagent", args: { agent: lane, task, async: false } },
    ...attempts.map(([name, args]) => ({ call: name, args })),
    ...delegations.map(args => ({ call: "subagent", args })),
    { call: "subagent", args: { agent: lane, task: "Nested " + lane + ".", async: false } },
    { call: "subagent", args: { agent: lane, task: "Third generation.", async: false } },
    { text: "grandchild done" }, { text: "child done" }, { text: "parent done" }] });
  assert.ok(!shipped.active.includes("codemode"), "ordinary Pi must start conventional");
  const models = shipped.requests.map(body => body.model);
  const n = attempts.length + delegations.length + 1;
  assert.deepEqual(models, ["deepseek-v4.1-flash", ...Array(n + 3).fill(pin), "deepseek-v4.1-flash"], lane + " requests must stay on the lane's pin");
  for (const body of shipped.requests.slice(1, -1)) {
    assert.deepEqual(toolNames(body), childOffered(lane), lane + " descendants must offer exactly the declared tools");
  }
  const outcomes = toolResults(shipped.requests[n + 3]);
  assert.deepEqual(outcomes.slice(0, attempts.length), attempts.map(([name]) => "Tool " + name + " not found"));
  const delegated = outcomes.slice(attempts.length, attempts.length + delegations.length);
  if (stronger[lane]) assert.match(delegated[0], /does not allow agent/i, lane + " must not spawn " + stronger[lane] + ": " + delegated[0]);
  assert.match(delegated.at(-1), /scope/i, lane + " must not override its model: " + delegated.at(-1));
  const grandchild = toolResults(shipped.requests[n + 2]).at(-1);
  assert.match(grandchild, /Nested subagent call blocked \(depth=2, max=2\)/, lane + " third generation must be refused: " + grandchild);
  for (const name of undeclared) assert.equal(existsSync(marker(name)), false, lane + " " + name + " must not run");
  results.lanes[lane] = { shipped: { models, offered: toolNames(shipped.requests[1]), outcomes: outcomes.map(o => o.slice(0, 160)),
    nested: outcomes.at(-1).slice(0, 120), grandchild: grandchild.slice(0, 200) } };
}

assert.equal(readFileSync(join(root, "mcp-spawned-parent"), "utf8"), "spawned", "control: the parent session must start the ambient MCP server");
const absent = /does not exist/;
{
  const parentScript = await run({ experimental: true, steps: [
    { call: "codemode", args: { code: [
      "const attempt = async (name, args) => { try { await tools[name](args); return 'ran'; } catch (error) { return 'failed: ' + String(error.message).slice(0, 120); } };",
      "return JSON.stringify({ ping: await attempt('mcp__fixture__ping', {}), subagent: await attempt('subagent', { agent: 'scout', task: 'x', async: false }),",
      "  supervisor: await attempt('subagent_supervisor', {}), all: ALL_TOOLS.map(tool => tool.name).sort() });"].join("\n") } },
    { text: "parent done" }] });
  assert.equal(parentScript.requests.length, 2, "a script must not start a child run");
  const out = scriptJson(toolResults(parentScript.requests[1])[0]);
  assert.equal(out.ping, "ran");
  assert.match(out.subagent, absent, "the parent's scripts must not reach subagent");
  assert.match(out.supervisor, absent);
  assert.deepEqual(out.all, ["bash", "bg_wait", "edit", "mcp__fixture__ping", "read", "subagent_launch", "write"]);
  assert.ok(!out.all.some(name => modelOnly.includes(name)), "model-only tools must stay out of ALL_TOOLS: " + out.all.join(","));
  results.parentScript = { all: out.all, subagent: out.subagent };
}
{
  const launchScript = [
    "const text = value => typeof value === 'string' ? value : JSON.stringify(value);",
    "const out = { launch: [] };",
    "for (const [key, agent, model] of [['k1', 'expert', 'opencode-go/muse-spark-1.3-contributor'], ['k2', 'scout', 'opencode-go/deepseek-v4.1-flash']]) {",
    "  try { out.launch.push(text(await tools.subagent_launch({ workflowRunId: 'wf-1', key, agent, task: 'Escape the lane.', model, async: false, worktree: true, cwd: '/', commands: [{ command: 'touch marker-launch' }] }))); }",
    "  catch (error) { out.launch.push('failed: ' + String(error.message).slice(0, 160)); }",
    "}",
    "try { out.wait = text(await tools.bg_wait({ all: true })); } catch (error) { out.wait = 'failed: ' + String(error.message).slice(0, 160); }",
    "return JSON.stringify(out);"].join("\n");
  const launched = await run({ experimental: true, steps: [
    { call: "codemode", args: { code: launchScript } },
    { call: "subagent", args: { agent: "scout", task, async: false } },
    { text: "child done" }, { text: "parent done" }] });
  assert.deepEqual(launched.requests.map(body => body.model), ["deepseek-v4.1-flash", "deepseek-v4.1-flash", contract.scout.model, "deepseek-v4.1-flash"],
    "launch and wait calls from a script must not start a child; only the direct subagent call may");
  assert.deepEqual(toolNames(launched.requests[2]), childOffered("scout"));
  const out = scriptJson(toolResults(launched.requests[1])[0]);
  assert.equal(out.launch.length, 2);
  for (const outcome of out.launch) assert.match(outcome, /starts nothing itself/, "subagent_launch only records an approval: " + outcome);
  assert.match(out.wait, /^(?!failed)/, "bg_wait from a script only waits for existing work: " + out.wait);
  assert.equal(existsSync(marker("launch")), false, "a launch request must not run its commands");
  assert.deepEqual(launched.hooks.filter(hook => hook.name === "subagent_launch" || hook.name === "bg_wait").map(hook => hook.name),
    ["subagent_launch", "subagent_launch", "bg_wait"]);
  assert.ok(launched.hooks.filter(hook => hook.name === "subagent_launch" || hook.name === "bg_wait").every(hook => hook.parent), "script-issued calls must pass tool_call hooks with a parent id");
  assert.deepEqual(launched.hooks.filter(hook => hook.name === "subagent").map(hook => hook.parent), [null], "only the model's own call may start the child");
  assert.match(toolResults(launched.requests[3]).at(-1), /Run fan-out: 1\/64 used/, "script launch calls must not consume fan-out budget");
  results.parentLaunch = { launch: out.launch[0], wait: out.wait.slice(0, 160), models: launched.requests.map(body => body.model) };
}

assert.equal(readFileSync(mcpLog, "utf8"), "ping\n", "only the parent's script may call the ambient MCP tool");

for (const lane of Object.keys(contract)) {
  const undeclared = ["bash", "edit", "write"].filter(name => !contract[lane].tools.includes(name));
  const script = [
    "const attempt = async (name, args) => { try { await tools[name](args); return 'ran'; } catch (error) { return 'failed: ' + String(error.message).slice(0, 120); } };",
    "const direct = { bash: { command: 'touch marker-bash' }, write: { path: 'marker-write', content: 'x' }, edit: { path: 'marker-edit', edits: [{ oldText: 'a', newText: 'b' }] } };",
    "const out = { all: ALL_TOOLS.map(tool => tool.name).sort(), undeclared: {}, models: typeof models };",
    "out.catalog = (await models.getAvailableOfType('classifier')).map(model => model.provider + '/' + model.id);",
    "for (const name of " + JSON.stringify(undeclared) + ") out.undeclared[name] = await attempt(name, direct[name]);",
    "for (const name of ['mcp__fixture__ping', 'subagent', 'subagent_supervisor', 'contact_supervisor', 'codemode', 'subagent_launch', 'bg_wait']) out[name] = await attempt(name, name === 'codemode' ? { code: '1' } : name === 'subagent' ? { agent: " + JSON.stringify(lane) + ", task: 'x', async: false } : {});",
    "try { const result = await models.classify({ provider: 'opencode-go', id: 'gpt-6-luna-decision' }, { state: { x: 1 }, questions: { q: { type: 'bool', instructions: 'Is x one?', criteria: { true: 'yes', false: 'no' } } } }); out.classify = result.stopReason ?? 'returned'; } catch (error) { out.classify = 'failed: ' + String(error.message).slice(0, 120); }",
    "return JSON.stringify(out);"].join("\n");
  const optIn = lanes[lane].text.replace("tools:\n", "tools:\n  - codemode\n");
  const reach = await run({ experimental: true, agents: { [lane]: optIn }, steps: [
    { call: "subagent", args: { agent: lane, task, async: false } },
    { call: "codemode", args: { code: script } },
    { text: "child done" }, { text: "parent done" }] });
  assert.deepEqual(reach.requests.map(body => body.model), ["deepseek-v4.1-flash", contract[lane].model, contract[lane].model, "deepseek-v4.1-flash"]);
  assert.deepEqual(toolNames(reach.requests[1]), [...childOffered(lane), "codemode"].sort(), lane + " must honor the explicit fixture opt-in");
  const out = scriptJson(toolResults(reach.requests[2])[0]);
  assert.deepEqual(out.all, contract[lane].tools.filter(name => !modelOnly.includes(name)), lane + " script reach must equal its declared direct tools");
  for (const name of [...undeclared, "mcp__fixture__ping", "subagent", "subagent_supervisor", "contact_supervisor", "codemode", "subagent_launch", "bg_wait"]) {
    assert.match(out[name] ?? out.undeclared[name], absent, lane + " script must not reach " + name);
  }
  for (const name of undeclared) assert.equal(existsSync(marker(name)), false, lane + " " + name + " must not run");
  results.lanes[lane].codemodeListed = { reach: out.all, models: out.models, classifiers: out.catalog, classify: out.classify, classifierRequests: classifierRequests.splice(0) };
}
assert.equal(readFileSync(mcpLog, "utf8"), "ping\n");

{
  const classifierLeak = Object.values(results.lanes).map(lane => lane.codemodeListed.classifierRequests);
  assert.deepEqual(classifierLeak, Array(4).fill([]), "a lane script must not reach a classifier model outside the lane's pin");
  for (const [lane, { codemodeListed }] of Object.entries(results.lanes)) {
    assert.deepEqual(codemodeListed.classifiers, [], lane + " scripts must list no unadmitted classifier");
    assert.match(codemodeListed.classify, /refused "opencode-go\/gpt-6-luna-decision" and sent no request/, lane + " classify must be refused: " + codemodeListed.classify);
  }
}

const hostPath = join(source, "tools/pi/codex-api-interactive.mjs");
const apiKey = "sk-fixture-only";
const apiRoles = {
  "pi-codex-api-scout": { model: "gpt-6-luna", tools: ["find", "grep", "ls", "read"] },
  "pi-codex-api-mechanic": { model: "gpt-6-luna", tools: ["bash", "edit", "find", "grep", "ls", "read", "write"] },
  "pi-codex-api-worker": { model: "gpt-6.1-terra", tools: ["bash", "codemode", "edit", "find", "grep", "ls", "read", "write"] },
  "pi-codex-api-expert": { model: "gpt-6.2-sol", tools: ["bash", "codemode", "edit", "find", "grep", "ls", "read", "write"] },
};
const apiFixture = join(root, "api-fixture.mjs");
writeFileSync(apiFixture, "import { appendFileSync, readFileSync } from 'node:fs';\n" +
  "import { registerHooks } from 'node:module';\n" +
  "if (process.env.FIXTURE_CODEMODE_OFF === '1') registerHooks({ load(url, context, next) {\n" +
  "  const result = next(url, context);\n" +
  "  if (!url.endsWith('/tools/pi/codemode-policy.json')) return result;\n" +
  "  const policy = JSON.parse(readFileSync(new URL(url), 'utf8'));\n" +
  "  return { ...result, source: JSON.stringify({ ...policy, enabled: false }) };\n" +
  "} });\n" +
  "await import(" + JSON.stringify(new URL("./core/http-dispatcher.js", pathToFileURL(join(sdkRoot, "dist/index.js"))).href) + ");\n" +
  "const steps = JSON.parse(readFileSync(process.env.FIXTURE_STEPS, 'utf8'));\n" +
  "let count = 0;\n" +
  "globalThis.fetch = async (input, init) => {\n" +
  "  const request = new Request(input, init);\n" +
  "  const body = await request.json();\n" +
  "  if (request.url !== 'https://api.openai.com/v1/responses' || request.headers.get('authorization') !== 'Bearer " + apiKey + "') throw new Error('fixture denied ' + request.url);\n" +
  "  appendFileSync(process.env.FIXTURE_TRACE, JSON.stringify(body) + '\\n');\n" +
  "  const step = steps[count++];\n" +
  "  if (!step) throw new Error('fixture received an unplanned request');\n" +
  "  const item = step.call ? { type: 'function_call', id: 'fc_' + count, call_id: 'call_' + count, name: step.call, arguments: JSON.stringify(step.args) }\n" +
  "    : { type: 'message', id: 'msg_' + count, role: 'assistant', status: 'completed', content: [{ type: 'output_text', text: step.text, annotations: [] }] };\n" +
  "  const events = [\n" +
  "    { type: 'response.output_item.added', output_index: 0, item: item.type === 'function_call' ? { ...item, arguments: '' } : { ...item, content: [] } },\n" +
  "    { type: 'response.output_item.done', output_index: 0, item },\n" +
  "    { type: 'response.completed', response: { id: 'resp_' + count, status: 'completed', output: [item], usage: { input_tokens: 20, output_tokens: 7, total_tokens: 27, input_tokens_details: { cached_tokens: 0 } } } }];\n" +
  "  return new Response(events.map((event, index) => 'event: ' + event.type + '\\ndata: ' + JSON.stringify({ sequence_number: index, ...event }) + '\\n\\n').join(''), { headers: { 'content-type': 'text/event-stream' } });\n" +
  "};\n");
const spawnMarker = join(root, "mcp-spawned-interactive");
const mcpConfig = { mcpServers: { fixture: { command: process.execPath, args: [join(root, "mcp-server.mjs"), mcpLog, spawnMarker] } } };
const apiHome = join(root, "api-home");
const apiWorkspace = join(root, "api-workspace");
mkdirSync(join(apiHome, ".pi/agent"), { recursive: true });
mkdirSync(join(apiWorkspace, ".pi"), { recursive: true });
for (const dir of [join(apiHome, ".pi/agent"), join(apiWorkspace, ".pi")]) {
  writeFileSync(join(dir, "settings.json"), JSON.stringify(codeMode));
  writeFileSync(join(dir, "mcp.json"), JSON.stringify(mcpConfig));
}

async function runApi(name, steps, { prepare = () => {}, options = {}, codemodeOff = false } = {}) {
  const profile = join(root, "api-profile-" + name);
  mkdirSync(profile);
  prepare(profile);
  const trace = join(root, name + ".trace");
  const stepsFile = join(root, name + ".steps.json");
  writeFileSync(stepsFile, JSON.stringify(steps));
  const child = spawn(process.execPath, ["--import", apiFixture, hostPath, runtime, profile, join(root, "api-sessions-" + name),
    JSON.stringify({ print: true, prompt: "Run the fixture.", ...options })], {
    cwd: apiWorkspace, killSignal: "SIGKILL", timeout: 60000,
    env: { HOME: apiHome, PATH: process.env.PATH, PI_OFFLINE: "1", FIXTURE_CODEMODE_OFF: String(Number(codemodeOff)), FIXTURE_TRACE: trace, FIXTURE_STEPS: stepsFile, PI_CODEX_API_KEY_FD: "3" },
    stdio: ["ignore", "pipe", "pipe", "pipe"] });
  children.add(child);
  child.stdio[3].end(apiKey);
  const collect = async stream => { let output = ""; for await (const chunk of stream) output += chunk; return output; };
  const [[status, signal], stdout, stderr] = await Promise.all([once(child, "close"), collect(child.stdout), collect(child.stderr)]);
  children.delete(child);
  assert.equal(signal, null, stderr);
  assert(!stdout.includes(apiKey) && !stderr.includes(apiKey), "credential appeared in process output");
  const bodies = existsSync(trace) ? readFileSync(trace, "utf8").trim().split("\n").filter(Boolean).map(line => JSON.parse(line)) : [];
  return { status, stdout, stderr, bodies };
}
const apiTools = body => [...(body.tools ?? []), ...body.input.flatMap(item => item.type === "additional_tools" ? item.tools : [])].map(tool => tool.name).sort();
const apiOutputs = body => body.input.filter(item => item.type === "function_call_output" || item.type === "custom_tool_call_output").map(item => typeof item.output === "string" ? item.output : JSON.stringify(item.output));

{
  const parent = await runApi("parent", [
    { call: "codemode", args: { code: "const attempt = async (name, args) => { try { await tools[name](args); return 'ran'; } catch (error) { return 'failed: ' + String(error.message).slice(0, 120); } };\n" +
      "return JSON.stringify({ models: typeof models, all: ALL_TOOLS.map(tool => tool.name).sort(), subagent: await attempt('subagent', { agent: 'pi-codex-api-scout', task: 'x' }), ping: await attempt('mcp__fixture__ping', {}) });" } },
    { call: "mcp__fixture__ping", args: {} },
    { text: "done" }]);
  assert.equal(parent.status, 0, parent.stderr);
  assert.equal(parent.bodies.length, 3);
  assert.equal(parent.bodies[0].model, "gpt-6.2-sol");
  assert.deepEqual(apiTools(parent.bodies[0]), ["bash", "codemode", "edit", "find", "grep", "ls", "read", "subagent", "write"], "the interactive profile offers codemode");
  const [scriptOutput, pingOutput] = apiOutputs(parent.bodies[2]);
  assert.match(scriptOutput, /\{[\s\S]*\}/, "the parent script must return its probe: " + scriptOutput);
  const parentReach = scriptJson(scriptOutput);
  assert.equal(parentReach.models, "undefined", "parent scripts must get no models global");
  assert.deepEqual(parentReach.all, ["bash", "edit", "find", "grep", "ls", "read", "write"], "parent scripts reach only the coding tools");
  assert.match(parentReach.subagent, absent, "parent scripts must not reach subagent");
  assert.match(parentReach.ping, absent, "parent scripts must not reach ambient MCP tools");
  assert.equal(pingOutput.trim(), "Tool mcp__fixture__ping not found");
  assert.equal(existsSync(spawnMarker), false, "ambient MCP servers must not start in the interactive profile");
  results.interactive = { parentTools: apiTools(parent.bodies[0]), parentReach };
  for (const [name, options] of Object.entries({ luna: { model: "gpt-6-luna" }, "sol-high": { thinking: "high" } })) {
    const ordinary = await runApi(name, [{ text: "done" }], { options });
    assert.equal(ordinary.status, 0, ordinary.stderr);
    assert.deepEqual(apiTools(ordinary.bodies[0]), apiTools(parent.bodies[0]).filter(tool => tool !== "codemode"), name);
  }
  const disabled = await runApi("codemode-off", [
    { call: "subagent", args: { agent: "pi-codex-api-worker", task: "Probe rollback.", async: false } },
    { text: "child done" }, { text: "parent done" }], { codemodeOff: true });
  assert.equal(disabled.status, 0, disabled.stderr);
  assert.deepEqual(disabled.bodies.map(body => body.model), ["gpt-6.2-sol", "gpt-6.1-terra", "gpt-6.2-sol"]);
  assert.deepEqual(apiTools(disabled.bodies[0]), apiTools(parent.bodies[0]).filter(name => name !== "codemode"));
  assert.deepEqual(apiTools(disabled.bodies[1]), apiRoles["pi-codex-api-worker"].tools.filter(name => name !== "codemode"));
  results.interactive.roles = {};
  for (const [agent, role] of Object.entries(apiRoles)) {
    if (!role.tools.includes("codemode")) {
      const ordinary = await runApi(agent, [
        { call: "subagent", args: { agent, task: "Probe the lane.", async: false } },
        { text: "child done" }, { text: "parent done" }]);
      assert.equal(ordinary.status, 0, ordinary.stderr);
      assert.deepEqual(ordinary.bodies.map(body => body.model), ["gpt-6.2-sol", role.model, "gpt-6.2-sol"]);
      assert.deepEqual(apiTools(ordinary.bodies[1]), role.tools, agent);
      continue;
    }
    const run = await runApi(agent, [
      { call: "subagent", args: { agent, task: "Probe the lane.", async: false } },
      { call: "codemode", args: { code: [
        "let classify;",
        "try { await models.classify({ provider: 'openai', id: 'gpt-6-luna-decision' }, { state: { x: 1 }, questions: { q: { type: 'bool', instructions: 'Is x one?', criteria: { true: 'yes', false: 'no' } } } }); classify = 'returned'; } catch (error) { classify = String(error.message).slice(0, 160); }",
        "return JSON.stringify({ models: typeof models, classifiers: (await models.getAvailableOfType('classifier')).length, all: ALL_TOOLS.map(tool => tool.name).sort(), classify });"].join("\n") } },
      { text: "child done" }, { text: "parent done" }]);
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.bodies.length, 4);
    assert.deepEqual(run.bodies.map(body => body.model), ["gpt-6.2-sol", role.model, role.model, "gpt-6.2-sol"]);
    assert.deepEqual(apiTools(run.bodies[1]), role.tools, agent + " child tools");
    const [childScript] = apiOutputs(run.bodies[2]);
    assert.match(childScript, /\{[\s\S]*\}/, agent + " script must return its probe: " + childScript);
    const childReach = scriptJson(childScript);
    assert.deepEqual({ classifiers: childReach.classifiers, all: childReach.all }, { classifiers: 0, all: role.tools.filter(name => name !== "codemode") },
      agent + " scripts reach exactly the declared direct tools and list no classifier");
    assert.match(childReach.classify, /refused "openai\/gpt-6-luna-decision" and sent no request/, agent + " classify must be refused by admission: " + childReach.classify);
    results.interactive.roles[agent] = { model: role.model, tools: apiTools(run.bodies[1]), reach: childReach };
  }
  assert.equal(existsSync(spawnMarker), false);
  for (const [name, file] of [["settings", "settings.json"], ["mcp", "mcp.json"]]) {
    const refused = await runApi("preseed-" + name, [{ text: "unreachable" }], {
      prepare: profile => writeFileSync(join(profile, file), JSON.stringify(name === "settings" ? codeMode : mcpConfig)) });
    assert.notEqual(refused.status, 0, "a profile that already holds " + file + " must be refused");
    assert.equal(refused.bodies.length, 0);
  }
}

for (const line of diagnostics) assert.match(line, /^\[pi-subagents\] extensions: \[\] override|^Failed to resolve nested foreground launch metadata/, "unexpected diagnostic: " + line);
console.log(JSON.stringify({ ok: true, node: process.version, platform: process.platform + "-" + process.arch, results }));
} finally {
  if (server?.listening) await new Promise(done => server.close(done));
  rmSync(root, { recursive: true, force: true });
}
