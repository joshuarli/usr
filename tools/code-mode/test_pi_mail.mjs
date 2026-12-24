#!/usr/bin/env node
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, writeSync } from "node:fs";
import { createServer } from "node:http";
import { createServer as createSocketServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

if (!process.argv[2]) throw new Error("usage: test_pi_mail.mjs RUNTIME_DIRECTORY");
const runtime = resolve(process.argv[2]);
const repo = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const bin = join(repo, "dotfiles/base/.local/bin");
const root = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "pi-mail-"));
const HOST = "pcmhost";
const SELF = HOST + "/pisession";
const OTHER = HOST + "/other";
let server;
let hub;

const stopHub = async () => {
  if (!hub || hub.exitCode !== null || hub.signalCode !== null) return;
  const exited = new Promise(done => hub.once("exit", done));
  hub.kill("SIGTERM");
  const timer = setTimeout(() => hub.kill("SIGKILL"), 5000);
  await exited;
  clearTimeout(timer);
};
const cleanup = async () => {
  if (server?.listening) {
    const closed = new Promise(done => server.close(done));
    server.closeAllConnections();
    await closed;
  }
  await stopHub();
  rmSync(root, { recursive: true, force: true, maxRetries: 5 });
};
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
let interrupted = false;
const interrupt = signal => {
  if (interrupted) return;
  interrupted = true;
  const children = descendants().filter(alive);
  for (const pid of children) try { process.kill(pid, "SIGTERM"); } catch {}
  for (let waited = 0; waited < 1000 && children.some(alive); waited += 25) pause(25);
  const stubborn = children.filter(alive);
  for (const pid of stubborn) try { process.kill(pid, "SIGKILL"); } catch {}
  rmSync(root, { recursive: true, force: true, maxRetries: 5 });
  writeSync(2, "test_pi_mail: " + signal + ": stopped " + children.length + " child process(es)" +
    (stubborn.length ? " (" + stubborn.length + " killed)" : "") + " and removed " + root + "\n");
  for (const name of ["SIGINT", "SIGTERM", "SIGHUP"]) process.removeAllListeners(name);
  process.kill(process.pid, signal);
};
for (const name of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(name, interrupt);

try {
const agentDir = join(root, "agent");
const cwd = join(root, "workspace");
const config = join(root, "config");
mkdirSync(agentDir, { recursive: true });
mkdirSync(cwd);
mkdirSync(join(config, "agent-mail"), { recursive: true, mode: 0o700 });
// The repo's sh and bash shims (first on PATH below) warn on stderr when XDG_CONFIG_HOME/sh/config.sh is missing, and
// Pi's bash tool merges stderr into the output a script parses as JSON (todo launches through sh). Provide an empty one.
mkdirSync(join(config, "sh"));
writeFileSync(join(config, "sh/config.sh"), "");
Object.assign(process.env, { HOME: root, XDG_CONFIG_HOME: config, XDG_DATA_HOME: join(root, "data"), XDG_STATE_HOME: join(root, "state"),
  PI_CODING_AGENT_DIR: agentDir, PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", PATH: bin + ":" + process.env.PATH,
  AGENT_MAIL_SESSION: "pisession", REPOMOD_ROOT: cwd });
const realFetch = globalThis.fetch;
globalThis.fetch = (input, init) => {
  const url = new URL(typeof input === "string" || input instanceof URL ? input : input.url);
  if (url.hostname !== "127.0.0.1") throw new Error("fixture denied network: " + url.hostname);
  return realFetch(input, init);
};

// The first todo launch downloads the pinned XSH runtime, and curl prints its progress meter to stderr. Pi's bash tool merges
// stderr into the output a script parses as JSON, so warm the runtime here, outside any script.
const warmed = spawnSync("todo", ["version"], { encoding: "utf8", timeout: 300000 });
assert.equal(warmed.status, 0, "todo version: " + warmed.stderr);

const port = await new Promise(done => {
  const probe = createSocketServer();
  probe.listen(0, "127.0.0.1", () => { const { port } = probe.address(); probe.close(() => done(port)); });
});
const mailEnv = who => ({ ...process.env, AGENT_MAIL_SESSION: who });
const mail = (who, ...args) => {
  const result = spawnSync("agent-mail", [...args, "--json"], { env: mailEnv(who), encoding: "utf8", timeout: 30000 });
  assert.equal(result.status, 0, "agent-mail " + args.join(" ") + ": " + result.stderr);
  return JSON.parse(result.stdout);
};
const enrolled = spawnSync("agent-mail", ["enroll", "--host", HOST, "--state", join(root, "hub"), "--url", "http://127.0.0.1:" + port],
  { env: mailEnv("other"), encoding: "utf8", timeout: 30000 });
assert.equal(enrolled.status, 0, enrolled.stderr);
const hostFile = join(config, "agent-mail/host.json");
copyFileSync(enrolled.stdout.trim().split(/\s+/).pop(), hostFile);
chmodSync(hostFile, 0o600);
hub = spawn("agent-mail", ["hub", "--listen", "127.0.0.1:" + port, "--state", join(root, "hub")], { env: mailEnv("other"), stdio: "ignore" });
for (let attempt = 0; ; attempt++) {
  const up = spawnSync("agent-mail", ["whoami", "--json"], { env: mailEnv("other"), encoding: "utf8", timeout: 30000 });
  if (up.status === 0) break;
  assert.ok(hub.exitCode === null && attempt < 100, "the scratch agent-mail hub did not start: " + up.stderr);
  await new Promise(done => setTimeout(done, 100));
}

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
  if (step.code !== undefined || step.call) {
    send({ role: "assistant", tool_calls: [{ index: 0, id: "call_" + requests.length, type: "function",
      function: { name: step.call ?? "codemode", arguments: JSON.stringify(step.call ? {} : { code: step.code }) } }] });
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
const { ModelRuntime, DefaultResourceLoader, SettingsManager, SessionManager, createAgentSession, createCodemodeExtension, createMcpExtension } =
  await import(pathToFileURL(pkg).href);

const toolNames = body => (body.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
const toolMessage = (body, callId) => body.messages
  .filter(message => message.role === "tool" && message.tool_call_id === callId)
  .map(message => typeof message.content === "string" ? message.content : message.content.map(part => part.text ?? "").join(""))
  .join("\n");

const SCRIPT_OPT_IN = { command: "agent-mail", args: ["mcp"], exposure: "codemode" };

async function run({ code, call, inspectCatalog = false, mcp = { mcpServers: { "agent-mail": SCRIPT_OPT_IN } }, tools = ["bash", "codemode"] }) {
  plan = [{ code, call }];
  if (inspectCatalog) {
    // Pi 1.10 snapshots ALL_TOOLS before pending MCP namespaces resolve.
    plan.push({ code: PRELUDE + "report(ALL_TOOLS.map(tool => tool.name).sort());" });
  }
  plan.push({ text: "done" });
  requests.length = 0;
  const hooks = [];
  writeFileSync(join(agentDir, "mcp.json"), JSON.stringify(mcp));
  const modelRuntime = await ModelRuntime.create({ authPath: join(agentDir, "auth.json"), modelsPath: join(agentDir, "models.json") });
  const settingsManager = SettingsManager.inMemory({ retry: { enabled: false }, compaction: { enabled: false }, codemode: { mode: "on" } });
  const loader = new DefaultResourceLoader({ cwd, agentDir, settingsManager, noExtensions: true, noSkills: true, noPromptTemplates: true,
    noThemes: true, noContextFiles: true, extensionFactories: [createCodemodeExtension(), createMcpExtension(), pi => {
      pi.on("tool_call", event => { hooks.push({ phase: "call", name: event.toolName, parent: event.parentToolCallId ?? null }); });
      pi.on("tool_result", event => { hooks.push({ phase: "result", name: event.toolName, parent: event.parentToolCallId ?? null, isError: event.isError }); });
    }] });
  await loader.reload();
  assert.deepEqual(loader.getExtensions().errors, []);
  const { session } = await createAgentSession({ cwd, agentDir, modelRuntime, model: modelRuntime.getModel("fixture", "fixture-model"),
    settingsManager, sessionManager: SessionManager.inMemory(cwd), resourceLoader: loader, tools: tools ?? undefined });
  let exposures;
  try {
    await session.bindExtensions({});
    await session.prompt("Run the fixture script.");
    exposures = Object.fromEntries(session.getAllTools().filter(tool => tool.name.startsWith("mcp__")).map(tool => [tool.name, tool.exposure]));
  } finally {
    await session.extensionRunner.emit({ type: "session_shutdown" });
    session.dispose();
  }
  assert.deepEqual(providerErrors, []);
  assert.equal(plan.length, 0, "the agent did not consume every planned response");
  const result = toolMessage(requests[1], "call_1");
  assert.doesNotMatch(result, /^Script failed/, result);
  const reported = /^RESULT (.*)$/m.exec(result);
  let catalog;
  if (inspectCatalog) {
    const catalogResult = toolMessage(requests[2], "call_2");
    const report = /^RESULT (.*)$/m.exec(catalogResult);
    assert.ok(report, "the catalog script must report its tool inventory: " + catalogResult);
    catalog = JSON.parse(report[1]);
  }
  return { offered: toolNames(requests[0]), result, reported: reported ? JSON.parse(reported[1]) : undefined, exposures, hooks,
    catalog,
    toolMessages: requests[1].messages.filter(m => m.role === "tool").length };
}

const PRELUDE = "const val = r => JSON.parse(r.content[0].text);\nconst report = value => text('RESULT ' + JSON.stringify(value));\n";
const MAIL_TOOLS = ["ask", "list", "pending", "reply", "send", "whoami"].map(name => "mcp__agent_mail__" + name);
const results = {};

{
  // Default registration: the shipped mcp.json entry. Tools are callable from scripts, not declared to the model.
  const token = "TOKEN-" + Math.random().toString(16).slice(2, 10);
  const composed = await run({ inspectCatalog: true, code: PRELUDE + [
    "const me = val(await tools.mcp__agent_mail__whoami({}));",
    "const first = val(await tools.mcp__agent_mail__send({ to: " + JSON.stringify(OTHER) + ", text: 'note ' + " + JSON.stringify(token) + " + ' from ' + me.identity }));",
    "const second = val(await tools.mcp__agent_mail__send({ to: " + JSON.stringify(OTHER) + ", text: 'follow-up to ' + first.id }));",
    "const ask = val(await tools.mcp__agent_mail__ask({ to: " + JSON.stringify(OTHER) + ", text: 'question ' + " + JSON.stringify(token) + " }));",
    "const seen = val(await tools.mcp__agent_mail__list({}));",
    "report({ me, first: first.id, second: second.id, ask: ask.id, seen: seen.map(entry => entry.identity) });"].join("\n") });
  assert.equal(composed.toolMessages, 1, "nested results must not reach the model as separate tool messages");
  const value = composed.reported;
  assert.equal(value.me.identity, SELF);
  assert.deepEqual(composed.catalog, ["bash", ...MAIL_TOOLS].sort());
  assert.ok(value.seen.includes(SELF));
  const inbox = mail("other", "pending");
  assert.deepEqual(inbox.map(message => message.id), [value.first, value.second, value.ask]);
  assert.deepEqual(inbox.map(message => message.type), ["send", "send", "ask"]);
  assert.ok(inbox.every(message => message.from === SELF && message.to === OTHER));
  assert.equal(inbox[0].text, "note " + token + " from " + SELF);
  assert.equal(inbox[1].text, "follow-up to " + value.first, "the first send's id must reach the second message");
  const nested = composed.hooks.filter(hook => hook.phase === "call" && hook.name !== "codemode");
  assert.deepEqual(nested.map(hook => hook.name), ["mcp__agent_mail__whoami", "mcp__agent_mail__send", "mcp__agent_mail__send", "mcp__agent_mail__ask", "mcp__agent_mail__list"]);
  assert.ok(nested.every(hook => hook.parent === "call_1"));
  assert.deepEqual(composed.exposures, Object.fromEntries(MAIL_TOOLS.map(name => [name, "deferred"])));
  assert.deepEqual(composed.offered, ["bash", "codemode"], "default MCP exposure must not declare agent-mail tools to the model");
  results.exposure = { mcpConfig: "codemode (default)", getAllTools: composed.exposures.mcp__agent_mail__send, declared: composed.offered };

  // The recipient's answer comes back through a later script, keyed by the id the first script returned.
  const answered = mail("other", "reply", value.ask, "answer " + token);
  const reply = await run({ code: PRELUDE + [
    "const before = val(await tools.mcp__agent_mail__pending({}));",
    "const acked = val(await tools.mcp__agent_mail__pending({ ack: true }));",
    "const after = val(await tools.mcp__agent_mail__pending({}));",
    "report({ before: before.map(m => m.id), acked: acked.map(m => ({ id: m.id, type: m.type, from: m.from, text: m.text })), after: after.length });"].join("\n") });
  assert.deepEqual(reply.reported.acked.map(m => m.id), [answered.id]);
  assert.equal(reply.reported.acked[0].text, "answer " + token);
  assert.equal(reply.reported.acked[0].from, OTHER);
  assert.deepEqual(reply.reported.before, [answered.id]);
  assert.equal(reply.reported.after, 0);
  assert.deepEqual(mail("pisession", "pending"), []);
  results.mail = { composed: ["whoami", "send", "send(id)", "ask", "list"], answered: "reply read and acked through pending" };
}

{
  // Schema-invalid calls reject inside the script and put nothing in the recipient's mailbox.
  const baseline = mail("other", "pending");
  const invalid = await run({ code: PRELUDE + [
    "const attempts = {",
    "  extraField: () => tools.mcp__agent_mail__send({ to: " + JSON.stringify(OTHER) + ", text: 'x', identity: 'pcmhost/evil' }),",
    "  missingText: () => tools.mcp__agent_mail__send({ to: " + JSON.stringify(OTHER) + " }),",
    "  objectText: () => tools.mcp__agent_mail__send({ to: " + JSON.stringify(OTHER) + ", text: { a: 1 } }),",
    "  arrayTo: () => tools.mcp__agent_mail__send({ to: [" + JSON.stringify(OTHER) + "], text: 'x' }),",
    "  stringAck: () => tools.mcp__agent_mail__pending({ ack: 'yes' }),",
    "  badIdentity: () => tools.mcp__agent_mail__send({ to: 'not-an-identity', text: 'x' }),",
    "  extraOnReply: () => tools.mcp__agent_mail__reply({ id: 'nope', text: 'x', from: 'pcmhost/evil' }) };",
    "const outcome = {};",
    "for (const [name, call] of Object.entries(attempts)) {",
    "  try { await call(); outcome[name] = 'resolved'; } catch (error) { outcome[name] = 'rejected: ' + error.message.split('\\n').slice(0, 2).join(' | '); }",
    "}",
    "report(outcome);"].join("\n") });
  const outcome = invalid.reported;
  for (const [name, text] of Object.entries(outcome)) assert.match(text, /^rejected: /, name + " must reject: " + text);
  assert.match(outcome.extraField, /identity: unknown field/);
  assert.match(outcome.missingText, /text: missing/);
  assert.match(outcome.objectText, /text: expected string/);
  assert.match(outcome.stringAck, /ack: expected boolean/);
  assert.match(outcome.badIdentity, /identity must be HOST\/SESSION/);
  assert.deepEqual(mail("other", "pending"), baseline, "an invalid call must not deliver mail");
  assert.deepEqual(mail("pisession", "pending"), []);
  const reached = invalid.hooks.filter(hook => hook.phase === "result" && hook.name.startsWith("mcp__"));
  assert.deepEqual(reached.map(hook => hook.name + ":" + hook.isError), ["mcp__agent_mail__send:true"], "only the server-side rejection reaches the MCP server");
  results.invalid = { rejected: Object.keys(outcome).length, validatedBy: "pi schema before the server, except the hub's identity check" };

  // Pi converts scalar values to the declared type before sending, so a number still delivers.
  const coerced = await run({ code: PRELUDE + "report(val(await tools.mcp__agent_mail__send({ to: " + JSON.stringify(OTHER) + ", text: 5 })));" });
  const coercedMail = mail("other", "pending").filter(message => message.id === coerced.reported.id);
  assert.deepEqual(coercedMail.map(message => message.text), ["5"], "upstream behavior changed: Pi no longer coerces a number to the declared string type; revisit the PCM-2 invalid-call expectations");
  results.invalid.numberCoercedToString = coercedMail[0].text;
}

{
  // The todo CLI composes through a script's bash call: the id add returns feeds show and edit.
  const todoFile = join(cwd, "TODO.md");
  writeFileSync(todoFile, "Prefix: TST\nNext: 1\n");
  const ticket = { priority: "P3", title: "Probe", area: "x", where: "a.py", problem: "p", recommendation: "r", acceptance: "c", fix_with: "f", effort: "S" };
  const composed = await run({ code: PRELUDE + [
    "const quote = s => \"'\" + s.replace(/'/g, \"'\\\\''\") + \"'\";",
    "const todo = async (args, input) => { const r = await tools.bash({ command: (input === undefined ? '' : 'printf %s ' + quote(JSON.stringify(input)) + ' | ') + 'todo ' + args }); return { exit: r.exit_code, body: r.exit_code === 0 ? JSON.parse(r.output) : r.output }; };",
    "const added = await todo('add --json -', " + JSON.stringify(ticket) + ");",
    "const shown = await todo('show ' + added.body.id + ' --json');",
    "const edited = await todo('edit ' + added.body.id + ' --json -', { effort: 'L' });",
    "const listed = await todo('list --json');",
    "report({ added, shown, edited, listed });"].join("\n") });
  const { added, shown, edited, listed } = composed.reported;
  assert.equal(added.exit, 0);
  assert.equal(added.body.id, "TST-1");
  assert.equal(shown.body.id, added.body.id);
  assert.deepEqual({ ...shown.body, repository_root: undefined, id: undefined }, { ...ticket, repository_root: undefined, id: undefined });
  assert.equal(edited.body.effort, "L");
  assert.deepEqual(listed.body.tickets.map(record => record.id), ["TST-1"]);
  assert.match(readFileSync(todoFile, "utf8"), /Next: 2/);

  const before = readFileSync(todoFile);
  const invalid = await run({ code: PRELUDE + [
    "const quote = s => \"'\" + s.replace(/'/g, \"'\\\\''\") + \"'\";",
    "const todo = async (args, input) => { const r = await tools.bash({ command: (input === undefined ? '' : 'printf %s ' + quote(JSON.stringify(input)) + ' | ') + 'todo ' + args }); return { exit: r.exit_code, output: r.output }; };",
    "report({ badPriority: await todo('add --json -', { ...(" + JSON.stringify(ticket) + "), priority: 'P9' }),",
    "  partial: await todo('add --json -', { priority: 'P2' }),",
    "  unknownField: await todo('add --json -', { ...(" + JSON.stringify(ticket) + "), extra: 'x' }),",
    "  missingShow: await todo('show TST-99 --json'),",
    "  missingEdit: await todo('edit TST-99 --json -', { effort: 'L' }) });"].join("\n") });
  for (const [name, outcome] of Object.entries(invalid.reported)) {
    assert.notEqual(outcome.exit, 0, name + " must fail: " + JSON.stringify(outcome));
    assert.match(outcome.output, /^todo: /, name);
  }
  assert.deepEqual(readFileSync(todoFile), before, "an invalid call must not write the backlog");
  results.todo = { composed: ["add", "show(id)", "edit(id)", "list"], invalidCases: Object.keys(invalid.reported).length };
}

{
  const directMail = await run({ call: "mcp__agent_mail__whoami", tools: null,
    mcp: { mcpServers: { "agent-mail": { ...SCRIPT_OPT_IN, exposure: "direct" } } } });
  assert.ok(!directMail.offered.includes("codemode"));
  assert.ok(MAIL_TOOLS.every(name => directMail.offered.includes(name)));
  assert.equal(JSON.parse(directMail.result).identity, SELF);

  // A loadout change is visible both ways: direct exposure declares the tool, hidden removes it from scripts.
  const directMcp = { mcpServers: { "agent-mail": { ...SCRIPT_OPT_IN, toolExposure: { whoami: "direct" } } } };
  const whoami = PRELUDE + "report({ ...val(await tools.mcp__agent_mail__whoami({})), names: ALL_TOOLS.map(tool => tool.name).sort() });";
  const allowlisted = await run({ mcp: directMcp, code: PRELUDE + [
    "try { await tools.mcp__agent_mail__whoami({}); report('ran'); } catch (error) { report(error.message.split(' does not exist')[0]); }"].join("\n") });
  assert.deepEqual(allowlisted.offered, ["bash", "codemode"], "a tools allowlist that omits the direct MCP tool keeps it undeclared");
  assert.equal(allowlisted.reported, "tools.mcp__agent_mail__whoami", "...and unreachable from scripts");
  const direct = await run({ mcp: directMcp, tools: ["bash", "codemode", "mcp__agent_mail__whoami"], code: whoami });
  assert.deepEqual(direct.offered, ["bash", "codemode", "mcp__agent_mail__whoami"]);
  assert.equal(direct.reported.identity, SELF);
  assert.equal(direct.exposures.mcp__agent_mail__whoami, "direct");
  assert.deepEqual(direct.reported.names, ["bash", "mcp__agent_mail__whoami"], "an mcp__ allowlist entry narrows scripts to the named MCP tools");

  const baseline = mail("other", "pending");
  const hidden = await run({ inspectCatalog: true, mcp: { mcpServers: { "agent-mail": { ...SCRIPT_OPT_IN, toolExposure: { send: "hidden", ask: "hidden" } } } },
    code: PRELUDE + [
      "await api('agent-mail');",
      "const outcome = {};",
      "for (const name of ['send', 'ask']) {",
      "  try { await tools['mcp__agent_mail__' + name]({ to: " + JSON.stringify(OTHER) + ", text: 'x' }); outcome[name] = 'ran'; } catch (error) { outcome[name] = 'unreachable'; }",
      "}",
      "report(outcome);"].join("\n") });
  assert.deepEqual(hidden.reported, { send: "unreachable", ask: "unreachable" });
  assert.ok(!hidden.catalog.includes("mcp__agent_mail__send"));
  assert.ok(hidden.catalog.includes("mcp__agent_mail__pending"));
  assert.deepEqual(mail("other", "pending"), baseline);
  results.loadout = { direct: direct.offered, hidden: hidden.catalog.length };
}

console.log(JSON.stringify({ ok: true, node: process.version, platform: process.platform + "-" + process.arch, results }));
} finally {
  await cleanup();
}
