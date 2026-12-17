import { spawnSync } from "node:child_process";
import { createServer } from "node:http";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync, writeSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { expectedFor, evaluate, snapshot, DIRECT_TOOLS } from "./pi_workloads.mjs";

const descendants = () => {
  const table = spawnSync("ps", ["-A", "-o", "pid=,ppid="], { encoding: "utf8" }).stdout.trim().split("\n")
    .map(line => line.trim().split(/\s+/).map(Number));
  const found = [];
  for (let frontier = [process.pid]; frontier.length;) {
    frontier = table.filter(([pid, parent]) => frontier.includes(parent) && pid !== process.pid).map(([pid]) => pid);
    found.push(...frontier);
  }
  return found;
};
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
const pause = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

export function emitLine(value) {
  const data = Buffer.from(JSON.stringify(value) + "\n");
  for (let offset = 0; offset < data.length;) {
    try { offset += writeSync(1, data, offset); } catch (error) { if (error.code !== "EAGAIN") throw error; pause(5); }
  }
}

export function installSignalCleanup(label, roots, flush) {
  let interrupted = false;
  const interrupt = signal => {
    if (interrupted) return;
    interrupted = true;
    const children = descendants().filter(alive);
    for (const pid of children) try { process.kill(pid, "SIGTERM"); } catch {}
    for (let waited = 0; waited < 1000 && children.some(alive); waited += 25) pause(25);
    const stubborn = children.filter(alive);
    for (const pid of stubborn) try { process.kill(pid, "SIGKILL"); } catch {}
    for (const root of roots()) rmSync(root, { recursive: true, force: true, maxRetries: 5 });
    try { flush?.(signal); } catch {}
    writeSync(2, label + ": " + signal + ": stopped " + children.length + " child process(es)" +
      (stubborn.length ? " (" + stubborn.length + " killed)" : "") + " and removed scratch\n");
    for (const name of ["SIGINT", "SIGTERM", "SIGHUP"]) process.removeAllListeners(name);
    process.kill(process.pid, signal);
  };
  for (const name of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(name, interrupt);
  return () => { for (const name of ["SIGINT", "SIGTERM", "SIGHUP"]) process.off(name, interrupt); };
}

export function denyForeignNetwork() {
  const realFetch = globalThis.fetch;
  globalThis.fetch = (input, init) => {
    const url = new URL(typeof input === "string" || input instanceof URL ? input : input.url);
    if (url.hostname !== "127.0.0.1") throw new Error("fixture denied network: " + url.hostname);
    return realFetch(input, init);
  };
  return () => { globalThis.fetch = realFetch; };
}

const sdkPackage = runtime => join(resolve(runtime), "node_modules/@earendil-works/pi-coding-agent");

export function runtimeProblem(runtime) {
  return existsSync(join(sdkPackage(runtime), "dist/index.js")) ? undefined : "RUNTIME_DIRECTORY " + resolve(runtime) + " has no Pi SDK";
}

export async function loadPi(runtime) {
  const pkg = sdkPackage(runtime);
  const sdk = await import(pathToFileURL(join(pkg, "dist/index.js")).href);
  return { sdk, version: JSON.parse(readFileSync(join(pkg, "package.json"), "utf8")).version };
}

export function writeSnapshot(dir) {
  for (const [name, content] of Object.entries(snapshot())) {
    mkdirSync(dirname(join(dir, name)), { recursive: true });
    writeFileSync(join(dir, name), content);
  }
}

export function readTree(dir, prefix = "") {
  const tree = {};
  for (const entry of readdirSync(join(dir, prefix), { withFileTypes: true })) {
    const name = prefix ? prefix + "/" + entry.name : entry.name;
    if (entry.isDirectory()) Object.assign(tree, readTree(dir, name));
    else tree[name] = readFileSync(join(dir, name), "utf8");
  }
  return tree;
}

export const toolsFor = arm => arm === "conventional" ? DIRECT_TOOLS : [...DIRECT_TOOLS, "codemode"];

export async function buildSession(pi, { cwd, agentDir, arm, modelRuntime, model, hookLog, retry = false, thinkingLevel, guard = [] }) {
  const { DefaultResourceLoader, SettingsManager, SessionManager, createAgentSession, createCodemodeExtension } = pi.sdk;
  const settings = { retry: { enabled: retry }, compaction: { enabled: false } };
  if (arm !== "conventional") settings.codemode = { mode: arm === "only" ? "only" : "on" };
  const settingsManager = SettingsManager.inMemory(settings);
  const hooks = extension => {
    extension.on("tool_call", event => {
      hookLog.push({ phase: "call", name: event.toolName, parent: event.parentToolCallId ?? null });
      const arguments_ = JSON.stringify(event.input ?? {});
      if (guard.some(needle => arguments_.includes(needle))) return { block: true, reason: "that path is not available to a benchmark session" };
    });
    extension.on("tool_result", event => { hookLog.push({ phase: "result", name: event.toolName, parent: event.parentToolCallId ?? null, isError: event.isError === true }); });
  };
  const loader = new DefaultResourceLoader({ cwd, agentDir, settingsManager, noExtensions: true, noSkills: true, noPromptTemplates: true,
    noThemes: true, noContextFiles: true, extensionFactories: arm === "conventional" ? [hooks] : [createCodemodeExtension(), hooks] });
  await loader.reload();
  if (loader.getExtensions().errors.length) throw new Error("extension load errors: " + JSON.stringify(loader.getExtensions().errors));
  const { session } = await createAgentSession({ cwd, agentDir, modelRuntime, model, settingsManager, sessionManager: SessionManager.inMemory(cwd),
    resourceLoader: loader, tools: toolsFor(arm), ...(thinkingLevel ? { thinkingLevel } : {}) });
  await session.bindExtensions({});
  return session;
}

export async function disposeSession(session) {
  await session.extensionRunner.emit({ type: "session_shutdown" });
  session.dispose();
}

export function finalText(session) {
  const last = [...session.messages].reverse().find(message => message.role === "assistant");
  if (!last) return "";
  return typeof last.content === "string" ? last.content : (last.content ?? []).filter(part => part.type === "text").map(part => part.text).join("\n");
}

export function countOperations(hookLog) {
  const ops = {};
  let outer = 0;
  let errors = 0;
  for (const hook of hookLog) {
    if (hook.phase === "result" && hook.isError) errors++;
    if (hook.phase !== "call") continue;
    if (hook.name === "codemode") outer++;
    else ops[hook.name] = (ops[hook.name] ?? 0) + 1;
  }
  return { ops, outer, errors, total: Object.values(ops).reduce((sum, count) => sum + count, 0) };
}

export const messageText = message => typeof message.content === "string" ? message.content : (message.content ?? []).map(part => part.text ?? "").join("");
export const toolMessages = body => body.messages.filter(message => message.role === "tool");
const bytes = text => Buffer.byteLength(text, "utf8");

export function measureRequests(requests) {
  const last = requests.at(-1);
  return {
    requests: requests.length,
    toolResultBytes: last ? toolMessages(last).reduce((sum, message) => sum + bytes(messageText(message)), 0) : 0,
    replayedToolBytes: requests.reduce((sum, body) => sum + toolMessages(body).reduce((inner, message) => inner + bytes(messageText(message)), 0), 0),
    requestBytes: requests.reduce((sum, body) => sum + bytes(JSON.stringify(body)), 0),
    declBytes: requests[0] ? bytes(JSON.stringify(requests[0].tools ?? [])) : 0,
    offered: requests[0] ? (requests[0].tools ?? []).map(tool => tool.function?.name ?? tool.name).sort() : [],
  };
}

const noop = { name: "bash", args: { command: "true" } };

function mutate(step, mutant, memory) {
  if (!mutant) return step;
  if (mutant.kind === "wrong-answer" && step.text !== undefined) return { text: "{\"wrong\":true}" };
  if (mutant.kind !== "skip-edits" || !step.calls) return step;
  const keep = mutant.keep ?? 0;
  memory.keptEdits ??= 0;
  const prelude = "let skipEditCount = 0;\nconst skipEdit = args => skipEditCount++ < " + keep + " ? tools.edit(args) : Promise.resolve('skipped');\n";
  return { ...step, calls: step.calls.map(call => {
    if (call.name === "edit") return memory.keptEdits++ < keep ? call : noop;
    if (call.name === "codemode") return { ...call, args: { code: prelude + call.args.code.replaceAll("tools.edit(", "skipEdit(") } };
    return call;
  }) };
}

export function buildSteps(workload, arm, mutant) {
  if (mutant?.kind === "fabricate") return [() => ({ text: JSON.stringify(expectedFor(workload)) })];
  return workload.plan(arm).map(step => (prev, memory) => mutate(step(prev, memory), mutant, memory));
}

export function streamStep(response, body, step, id) {
  response.writeHead(200, { "content-type": "text/event-stream" });
  const send = (delta, finish_reason = null) => response.write("data: " + JSON.stringify({ id: "fixture", object: "chat.completion.chunk",
    created: 1, model: body.model, choices: [{ index: 0, delta, finish_reason }] }) + "\n\n");
  if (step.calls) {
    send({ role: "assistant", tool_calls: step.calls.map((call, index) => ({ index, id: "call_" + id + "_" + index, type: "function",
      function: { name: call.name, arguments: JSON.stringify(call.args) } })) });
    send({}, "tool_calls");
  } else {
    send({ role: "assistant", content: step.text });
    send({}, "stop");
  }
  response.end("data: [DONE]\n\n");
}

export async function createHarness(runtime, { scratchBase = process.env.TMPDIR ?? tmpdir(), installSignals = true } = {}) {
  const pi = await loadPi(runtime);
  const root = mkdtempSync(join(scratchBase, "pi-bench-"));
  const restoreFetch = denyForeignNetwork();
  const releaseSignals = installSignals ? installSignalCleanup("pi-bench", () => [root]) : () => {};
  const saved = {};
  const environment = { HOME: root, XDG_CONFIG_HOME: join(root, "config"), XDG_DATA_HOME: join(root, "data"), XDG_STATE_HOME: join(root, "state"),
    PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1" };
  for (const key of [...Object.keys(environment), "PI_CODING_AGENT_DIR"]) saved[key] = process.env[key];
  Object.assign(process.env, environment);
  let current;
  const providerErrors = [];
  const server = createServer(async (request, response) => {
    let raw = "";
    for await (const chunk of request) raw += chunk;
    const body = JSON.parse(raw);
    let step;
    try {
      if (!current) throw new Error("no trial is running");
      current.requests.push(body);
      const all = toolMessages(body);
      const results = all.slice(all.length - (current.lastCalls ?? 0));
      const prev = results.sort((a, b) => Number(a.tool_call_id.split("_")[2]) - Number(b.tool_call_id.split("_")[2])).map(messageText);
      const next = current.steps.shift();
      if (!next) throw new Error("provider fixture received an unplanned request");
      step = next(prev, current.memory);
      current.lastCalls = step.calls?.length ?? 0;
    } catch (error) {
      providerErrors.push(String(error?.message ?? error));
      response.writeHead(500).end();
      return;
    }
    streamStep(response, body, step, current.requests.length);
  });
  try {
    await new Promise((done, fail) => { server.once("error", fail); server.listen(0, "127.0.0.1", done); });
  } catch (error) {
    await close();
    throw error;
  }

  async function runTrial({ workload, arm, mutant }) {
    const dir = mkdtempSync(join(root, "trial-"));
    const cwd = join(dir, "workspace");
    const agentDir = join(dir, "agent");
    mkdirSync(cwd, { recursive: true });
    mkdirSync(agentDir, { recursive: true });
    process.env.PI_CODING_AGENT_DIR = agentDir;
    writeSnapshot(cwd);
    writeFileSync(join(agentDir, "models.json"), JSON.stringify({ providers: { fixture: { baseUrl: "http://127.0.0.1:" + server.address().port + "/v1",
      api: "openai-completions", apiKey: "fixture-only", models: [{ id: "fixture-model", name: "Fixture", reasoning: false, contextWindow: 64000,
        maxTokens: 4096, input: ["text"] }] } } }));
    current = { steps: buildSteps(workload, arm, mutant), memory: {}, requests: [] };
    providerErrors.length = 0;
    const hookLog = [];
    let session;
    let setupMs;
    let wallMs;
    let answerText = "";
    const problems = [];
    try {
      const began = performance.now();
      const modelRuntime = await pi.sdk.ModelRuntime.create({ authPath: join(agentDir, "auth.json"), modelsPath: join(agentDir, "models.json") });
      session = await buildSession(pi, { cwd, agentDir, arm, modelRuntime, model: modelRuntime.getModel("fixture", "fixture-model"), hookLog });
      setupMs = performance.now() - began;
      const started = performance.now();
      await session.prompt(workload.prompt);
      wallMs = performance.now() - started;
      answerText = finalText(session);
    } catch (error) {
      problems.push("session: " + String(error?.message ?? error));
    } finally {
      if (session) await disposeSession(session);
    }
    if (providerErrors.length) problems.push(...providerErrors.map(message => "provider: " + message));
    if (current.steps.length) problems.push("provider: the agent did not consume every planned response");
    const operations = countOperations(hookLog);
    const requests = current.requests;
    current = undefined;
    const tree = readTree(cwd);
    rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
    const reasons = [...problems, ...evaluate(workload, { tree, answerText, ops: operations.ops, errors: operations.errors })];
    return { workload: workload.id, arm, valid: reasons.length === 0, reasons, wallMs, setupMs, ...measureRequests(requests),
      underlyingOps: operations.total, outerCalls: operations.outer, opsByTool: operations.ops, errors: operations.errors, answerText };
  }

  async function close() {
    server.closeAllConnections();
    await new Promise(done => server.close(done));
    rmSync(root, { recursive: true, force: true, maxRetries: 5 });
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
    restoreFetch();
    releaseSignals();
  }

  return { root, pi, runTrial, close };
}
