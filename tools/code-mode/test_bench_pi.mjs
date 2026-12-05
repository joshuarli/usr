#!/usr/bin/env node
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { ARMS, WORKLOADS, evaluate, expectedFor, snapshot } from "./bench/pi_workloads.mjs";
import { createHarness, installSignalCleanup, messageText, streamStep, toolMessages } from "./bench/pi_harness.mjs";
import { scheduleFor } from "./bench/pi_stats.mjs";

if (!process.argv[2]) throw new Error("usage: test_bench_pi.mjs RUNTIME_DIRECTORY");
const runtime = resolve(process.argv[2]);
const here = dirname(fileURLToPath(import.meta.url));
const bench = join(here, "bench/pi_bench.mjs");
const scratch = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "bench-pi-test-"));
const releaseSignals = installSignalCleanup("test_bench_pi", () => [scratch]);
const SECRET = "STUB-SECRET-MARKER-123";
let harness;
let mockServer;

const workload = id => WORKLOADS.find(candidate => candidate.id === id);
const lastJson = stdout => JSON.parse(stdout.trim().split("\n").at(-1));
const cleanEnv = extra => {
  const env = { ...process.env, ...extra };
  delete env.PI_CODING_AGENT_DIR;
  return env;
};
const run = (args, target = runtime) => spawnSync(process.execPath, [bench, target, ...args], { encoding: "utf8", env: cleanEnv({ TMPDIR: scratch }), timeout: 600000 });
const benchScratch = () => readdirSync(scratch).filter(name => name.startsWith("pi-bench-") || name.startsWith("pi-live-"));
const liveDirectories = () => benchScratch().filter(name => name.startsWith("pi-live-")).flatMap(name => readdirSync(join(scratch, name))
  .filter(entry => entry.startsWith("credentials-")).map(entry => join(scratch, name, entry)));

const mock = { started: {}, credentialDirs: [], toolResults: [], modes: [], held: [], auth: [] };
const resetMock = () => { Object.assign(mock, { started: {}, credentialDirs: [], toolResults: [], modes: [], held: [], auth: [] }); };
const versionAnswer = results => {
  const text = messageText(results.at(-1));
  const json = text.split("\n").find(line => line.trim().startsWith("{"));
  return json ? json.trim() : JSON.stringify({ version: text.trim().split("\n")[0].trim() });
};
const answerPlan = (body, results) => {
  if (results.length) return { text: versionAnswer(results) };
  const offered = (body.tools ?? []).map(tool => tool.function?.name ?? tool.name);
  return offered.includes("codemode")
    ? { calls: [{ name: "codemode", args: { code: "return JSON.stringify({ version: (await tools.read({ path: 'VERSION' })).trim() });" } }] }
    : { calls: [{ name: "read", args: { path: "VERSION" } }] };
};
const startMock = async () => {
  mockServer = createServer(async (request, response) => {
    let raw = "";
    for await (const chunk of request) raw += chunk;
    const body = JSON.parse(raw);
    const results = toolMessages(body);
    mock.auth.push(request.headers.authorization);
    if (!results.length) {
      mock.started[body.model] = (mock.started[body.model] ?? 0) + 1;
      mock.credentialDirs.push(liveDirectories().length);
    }
    if (results.length) mock.toolResults.push(messageText(results.at(-1)));
    if (body.model === "broken") {
      response.writeHead(401, { "content-type": "application/json" }).end(JSON.stringify({ error: { message: "invalid api key" } }));
      return;
    }
    if (body.model === "hang2" && !results.length && mock.started.hang2 >= 2) {
      mock.held.push(response);
      return;
    }
    if (body.model === "probe") {
      const [directory] = liveDirectories();
      const authPath = join(directory, "auth.json");
      if (!results.length) streamStep(response, body, { calls: [{ name: "bash", args: { command: "env | sort; pwd" } }] }, 1);
      else if (results.length === 1) {
        mock.modes.push([statSync(directory).mode & 0o777, statSync(authPath).mode & 0o777]);
        streamStep(response, body, { calls: [{ name: "bash", args: { command: "cat " + authPath } }] }, 2);
      } else streamStep(response, body, { text: JSON.stringify({ version: "unknown" }) }, 3);
      return;
    }
    streamStep(response, body, answerPlan(body, results), results.length + 1);
  });
  await new Promise(done => mockServer.listen(0, "127.0.0.1", done));
  const agent = join(scratch, "stub-agent");
  mkdirSync(agent);
  writeFileSync(join(agent, "auth.json"), JSON.stringify({ mock: { type: "api_key", key: SECRET } }));
  writeFileSync(join(agent, "models.json"), JSON.stringify({ providers: { mock: { baseUrl: "http://127.0.0.1:" + mockServer.address().port + "/v1",
    api: "openai-completions", apiKey: "fixture-only", models: ["good", "probe", "broken", "hang2"].map(id => ({ id, name: id, reasoning: false,
      contextWindow: 64000, maxTokens: 4096, input: ["text"] })) } } }));
  return agent;
};
const live = (agent, args, { onLine } = {}) => new Promise(done => {
  const child = spawn(process.execPath, [bench, runtime, "--live", ...args], { env: { ...cleanEnv({ TMPDIR: scratch, PI_OFFLINE: "1", PI_BENCH_TEST_TOKEN: SECRET }), PI_CODING_AGENT_DIR: agent },
    stdio: ["ignore", "pipe", "pipe"] });
  const lines = [];
  let pending = "";
  let stderr = "";
  child.stdout.on("data", chunk => {
    pending += chunk;
    for (let cut = pending.indexOf("\n"); cut >= 0; cut = pending.indexOf("\n")) {
      const line = JSON.parse(pending.slice(0, cut));
      pending = pending.slice(cut + 1);
      lines.push(line);
      onLine?.(line, child);
    }
  });
  child.stderr.on("data", chunk => { stderr += chunk; });
  child.once("exit", (code, signal) => done({ code, signal, lines, stderr, pending }));
});
const until = async (predicate, what) => {
  for (const deadline = Date.now() + 60000; !predicate(); await new Promise(done => setTimeout(done, 25))) {
    if (Date.now() > deadline) throw new Error("timed out waiting for " + what);
  }
};

try {
  assert.deepEqual(WORKLOADS.map(item => item.id), ["explore", "edit-test", "multi-edit", "diagnose", "control"]);
  assert.deepEqual(Object.keys(snapshot()), Object.keys(snapshot()));

  const schedule = scheduleFor(6, WORKLOADS);
  for (const item of WORKLOADS) {
    const positions = {};
    for (const entry of schedule.filter(candidate => candidate.workload === item)) entry.arms.forEach((arm, place) => { positions[arm + place] = (positions[arm + place] ?? 0) + 1; });
    for (const arm of ARMS) for (let place = 0; place < ARMS.length; place++) assert.equal(positions[arm + place], 2, item.id + ": " + arm + " takes position " + place + " equally often");
  }
  assert.throws(() => scheduleFor(5, WORKLOADS), RangeError);

  const leakBase = join(scratch, "leak");
  mkdirSync(leakBase);
  const listeners = ["SIGINT", "SIGTERM", "SIGHUP"].map(name => process.listenerCount(name));
  await assert.rejects(createHarness(join(scratch, "no-runtime"), { scratchBase: leakBase }));
  assert.deepEqual(readdirSync(leakBase), [], "a failed setup leaves no scratch");
  assert.deepEqual(["SIGINT", "SIGTERM", "SIGHUP"].map(name => process.listenerCount(name)), listeners, "a failed setup leaves no signal handler");

  const inProcess = join(scratch, "in-process");
  mkdirSync(inProcess);
  harness = await createHarness(runtime, { scratchBase: inProcess });
  const trials = {};
  for (const item of WORKLOADS) {
    for (const arm of ARMS) {
      const trial = await harness.runTrial({ workload: item, arm });
      assert.equal(trial.valid, true, item.id + "/" + arm + ": " + JSON.stringify(trial.reasons));
      trials[item.id + "/" + arm] = trial;
    }
    const [conventional, hybrid, only] = ARMS.map(arm => trials[item.id + "/" + arm]);
    assert.deepEqual(hybrid.opsByTool, conventional.opsByTool, item.id + ": the arms do the same underlying work");
    assert.deepEqual(only.opsByTool, conventional.opsByTool);
    assert.equal(conventional.outerCalls, 0);
    assert.equal(hybrid.outerCalls, 1);
    assert.equal(only.outerCalls, 1);
    assert.deepEqual(conventional.offered, ["bash", "edit", "read", "write"]);
    assert.deepEqual(hybrid.offered, ["bash", "codemode", "edit", "read", "write"]);
    assert.deepEqual(only.offered, ["codemode"]);
  }
  assert.ok(trials["explore/hybrid"].toolResultBytes < trials["explore/conventional"].toolResultBytes / 5, "a script filters large output before the model sees it");
  assert.equal(trials["multi-edit/conventional"].requests, 4);
  assert.equal(trials["multi-edit/hybrid"].requests, 2);
  assert.equal(trials["multi-edit/hybrid"].underlyingOps, 10);
  assert.equal(trials["edit-test/conventional"].requests, 4, "a dependent chain needs one request per step");
  assert.equal(trials["control/conventional"].requests, 2);

  const rejected = [];
  const expectRejected = async (label, id, mutant, pattern) => {
    for (const arm of ARMS) {
      const trial = await harness.runTrial({ workload: workload(id), arm, mutant });
      assert.equal(trial.valid, false, label + "/" + id + "/" + arm + " must be rejected");
      assert.ok(trial.reasons.some(reason => pattern.test(reason)), label + "/" + id + "/" + arm + ": " + JSON.stringify(trial.reasons));
    }
    rejected.push(label + ":" + id);
  };
  await expectRejected("skip-edits", "edit-test", { kind: "skip-edits" }, /^files: wrong content config\/settings\.js/);
  await expectRejected("skip-edits", "multi-edit", { kind: "skip-edits" }, /^files: wrong content src\/handlers\/h0\.js/);
  await expectRejected("partial-edits", "multi-edit", { kind: "skip-edits", keep: 7 }, /^files: wrong content src\/handlers\/h\d\.js/);
  await expectRejected("wrong-answer", "control", { kind: "wrong-answer" }, /^answer:/);
  for (const item of WORKLOADS) await expectRejected("fabricate", item.id, { kind: "fabricate" }, /^operations: /);

  const agent = await startMock();
  const liveBase = ["--live", "--model", "mock/good", "--max-sessions", "2", "--agent-dir", agent];
  const refusals = [["--live"], ["--live", "--model", "p/m"], ["--live", "--max-sessions", "2"], ["--live", "--model", "p/m", "--max-sessions", "0"],
    ["--live", "--model", "p/m", "--max-sessions", "2"], ["--live", "--model", "p/m", "--max-sessions", "2", "--agent-dir", join(scratch, "missing")], [...liveBase, "--env-allow", "A B"],
    [...liveBase, "--session-timeout-ms", "0"], [...liveBase, "--session-timeout-ms", "abc"], [...liveBase, "--session-timeout-ms", "1.5"],
    [...liveBase, "--reps", "4"], [...liveBase, "--arms", "conventional,conventional"], [...liveBase, "--arms", "nothing"],
    ["--live", "--model", "mock/good", "--max-sessions", "-1", "--agent-dir", agent], ["--live", "--model", "mock/good", "--max-sessions", "1.5", "--agent-dir", agent]];
  for (const args of refusals) {
    const result = run(args);
    assert.equal(result.status, 2, args.join(" ") + ": " + result.stderr);
    assert.match(result.stderr, /refusing --live/);
    const outcome = lastJson(result.stdout);
    assert.equal(outcome.ok, false);
    assert.equal(outcome.sessionsStarted, 0);
  }
  assert.deepEqual(mock.started, {}, "no refusal reached the provider");
  const strayFlag = run(["--model", "p/m"]);
  assert.equal(strayFlag.status, 2);
  assert.match(strayFlag.stderr, /applies only with --live/);
  assert.deepEqual(benchScratch(), [], "refusals create no scratch");

  for (const flag of ["--help", "-h"]) {
    const help = spawnSync(process.execPath, [bench, flag], { encoding: "utf8" });
    assert.equal(help.status, 0);
    assert.match(help.stdout, /^usage: pi_bench\.mjs/);
    assert.equal(help.stderr, "");
  }
  const bare = spawnSync(process.execPath, [bench], { encoding: "utf8" });
  assert.equal(bare.status, 2);
  assert.match(bare.stderr, /^usage: pi_bench\.mjs/);
  const noSdk = run([], join(scratch, "no-runtime"));
  assert.equal(noSdk.status, 2);
  assert.match(noSdk.stderr, /has no Pi SDK/);
  const uneven = run(["--reps", "5"]);
  assert.equal(uneven.status, 2);
  assert.match(uneven.stderr, /multiple of the arm count 3/);
  assert.deepEqual(benchScratch(), []);

  const full = run([]);
  assert.equal(full.status, 0, full.stderr);
  const report = lastJson(full.stdout);
  assert.equal(report.ok, true);
  assert.equal(report.reps, 6);
  assert.equal(report.meetsMinimumReps, true);
  assert.equal(report.trials, 90);
  assert.match(report.measures, /does not measure model quality, token cost or inference speed/);
  for (const item of WORKLOADS) for (const arm of ARMS) assert.equal(report.cells[item.id][arm].n, 6);
  assert.deepEqual(benchScratch(), [], "a finished run removes its scratch");

  const interrupted = [];
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
    const child = spawn(process.execPath, [bench, runtime, "--reps", "501"], { env: cleanEnv({ TMPDIR: scratch }), stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", chunk => { stdout += chunk; });
    child.stderr.on("data", chunk => { stderr += chunk; });
    const exited = new Promise(done => child.once("exit", (code, sig) => done({ code, sig })));
    await until(() => benchScratch().length || child.exitCode !== null, "the benchmark to create scratch");
    await new Promise(done => setTimeout(done, 400));
    assert.equal(child.exitCode, null, "the long run is still going when the signal arrives: " + stderr);
    child.kill(signal);
    const result = await exited;
    assert.equal(result.sig, signal, signal + " must end the run by the signal: " + JSON.stringify(result) + stderr);
    assert.equal(result.code, null);
    assert.match(stderr, new RegExp(signal + ": stopped \\d+ child process"));
    assert.equal(stdout.trim(), "", "an interrupted run prints no report");
    assert.deepEqual(benchScratch(), [], signal + " leaves no scratch");
    const leftovers = spawnSync("ps", ["-A", "-o", "command="], { encoding: "utf8" }).stdout.split("\n").filter(line => line.includes(scratch));
    assert.deepEqual(leftovers, [], signal + " leaves no child process");
    interrupted.push(signal);
  }

  const liveChecks = {};
  {
    resetMock();
    const capped = await live(agent, ["--model", "mock/good", "--max-sessions", "3", "--only", "control", "--arms", "conventional,hybrid", "--reps", "2"]);
    assert.equal(capped.code, 0, capped.stderr + JSON.stringify(capped.lines.at(-1)));
    const sessions = capped.lines.filter(line => line.event === "session");
    const summary = capped.lines.at(-1);
    assert.equal(summary.event, "summary");
    assert.equal(capped.lines.length, 4, "one line per session and one summary");
    assert.deepEqual(sessions.map(session => session.index), [0, 1, 2]);
    assert.deepEqual(sessions.map(session => session.arm), ["conventional", "hybrid", "hybrid"]);
    assert.ok(sessions.every(session => session.pass && session.requests === 2), JSON.stringify(sessions));
    assert.equal(summary.sessionsRun, 3, "the cap stops the run");
    assert.equal(summary.sessionsPlanned, 4);
    assert.equal(summary.ok, true);
    assert.match(summary.verdict, /^partial, inconclusive/);
    assert.deepEqual(summary.cells.control.hybrid.requests, { median: 2, min: 2, max: 2 });
    assert.equal(typeof summary.cells.control.hybrid.costPerSuccess, "number", "every session's spend is charged to the cell's successes");
    assert.equal(mock.started.good, 3, "the provider saw exactly the capped sessions");
    assert.deepEqual(mock.credentialDirs, [1, 1, 1], "each session's credential copy is gone before the next starts");
    assert.deepEqual(benchScratch(), [], "the run removes its scratch and credential copies");
    liveChecks.capped = { sessionsRun: summary.sessionsRun, lines: capped.lines.length };
  }
  {
    resetMock();
    const probe = await live(agent, ["--model", "mock/probe", "--max-sessions", "1", "--only", "control", "--arms", "conventional", "--reps", "1"]);
    const [environment, attempt] = mock.toolResults;
    assert.match(environment, /^HOME=/m, "the scripted command ran");
    assert.doesNotMatch(environment, /PI_CODING_AGENT_DIR/);
    assert.doesNotMatch(environment, /credentials-/);
    assert.doesNotMatch(environment, /PI_BENCH_TEST_TOKEN|CLAUDE_CODE/, "the tools see a scrubbed environment");
    assert.doesNotMatch(environment, new RegExp(SECRET));
    assert.match(attempt, /not available to a benchmark session/);
    assert.doesNotMatch(attempt, new RegExp(SECRET));
    assert.deepEqual(mock.modes, [[0o700, 0o600]], "the credential copy is private");
    const summary = probe.lines.at(-1);
    assert.equal(probe.code, 1);
    assert.equal(summary.ok, false);
    assert.equal(summary.sessionsFailed, 1);
    assert.match(summary.verdict, /^failed: 1 of 1/);
    assert.equal(summary.cells.control.conventional.failedOracle, 1);
    assert.equal(summary.cells.control.conventional.passed, 0);
    assert.equal(summary.cells.control.conventional.requests, null, "metrics cover passing sessions only");
    assert.equal(summary.cells.control.conventional.costPerSuccess, null, "a cell with no success has no cost per success");
    assert.deepEqual(benchScratch(), []);
    liveChecks.credentialsHidden = true;
  }
  {
    resetMock();
    const commandAgent = join(scratch, "command-agent");
    mkdirSync(commandAgent);
    writeFileSync(join(commandAgent, "auth.json"), JSON.stringify({ mock: { type: "api_key", key: "!printf %s \"$PI_BENCH_TEST_TOKEN\"" } }));
    writeFileSync(join(commandAgent, "models.json"), readFileSync(join(agent, "models.json")));
    const commanded = await live(commandAgent, ["--model", "mock/good", "--max-sessions", "1", "--only", "control", "--arms", "hybrid", "--reps", "1"]);
    const summary = commanded.lines.at(-1);
    assert.equal(commanded.code, 0, JSON.stringify(summary) + commanded.stderr);
    assert.equal(summary.cells.control.hybrid.passed, 1);
    assert.ok(mock.auth.length > 0 && mock.auth.every(header => header === "Bearer " + SECRET), "a command-valued key resolves with the caller's environment: " + JSON.stringify(mock.auth));
    assert.deepEqual(benchScratch(), []);
    liveChecks.commandKey = true;
    resetMock();
    writeFileSync(join(commandAgent, "auth.json"), JSON.stringify({ mock: { type: "api_key", key: "!echo " + SECRET + " >/dev/null; exit 3" } }));
    const failing = await live(commandAgent, ["--model", "mock/good", "--max-sessions", "1", "--only", "control", "--arms", "hybrid", "--reps", "1"]);
    const stopped = failing.lines.at(-1);
    assert.equal(failing.code, 1);
    assert.equal(stopped.event, "summary", "a failing key command still ends with a summary line");
    assert.equal(stopped.stoppedEarly.reason, "the API key command for provider mock failed with exit 3");
    assert.equal(stopped.sessionsRun, 0);
    assert.equal(mock.started.good, undefined, "no request is sent without a key");
    assert.doesNotMatch(JSON.stringify(failing.lines) + failing.stderr, new RegExp(SECRET), "the command text stays out of the report");
    assert.deepEqual(benchScratch(), []);
    liveChecks.commandKeyFailure = true;
  }
  for (const model of ["mock/broken", "mock/missing"]) {
    resetMock();
    const stopped = await live(agent, ["--model", model, "--max-sessions", "3", "--only", "control", "--arms", "conventional,hybrid", "--reps", "2"]);
    const summary = stopped.lines.at(-1);
    assert.equal(stopped.code, 1, model + ": " + stopped.stderr);
    assert.equal(summary.sessionsRun, 1, model + " stops at the first provider or model error");
    assert.equal(stopped.lines.filter(line => line.event === "session").length, 1);
    assert.match(summary.verdict, /^stopped: session 0 failed with an authentication, model or provider error/);
    assert.equal(summary.ok, false);
    assert.equal(summary.cells.control.conventional.errored, 1);
    assert.deepEqual(benchScratch(), []);
  }
  liveChecks.stopsOnProviderError = true;
  {
    resetMock();
    let signalled = false;
    const hung = await live(agent, ["--model", "mock/hang2", "--max-sessions", "3", "--only", "control", "--arms", "conventional,hybrid", "--reps", "2"], {
      onLine: (line, child) => {
        if (line.event !== "session" || signalled) return;
        signalled = true;
        until(() => mock.held.length > 0, "the second session to hang").then(() => child.kill("SIGTERM"));
      } });
    mock.held.forEach(response => response.destroy());
    assert.equal(hung.signal, "SIGTERM");
    assert.equal(hung.code, null);
    const summary = hung.lines.at(-1);
    assert.equal(summary.event, "summary");
    assert.equal(summary.interrupted, "SIGTERM");
    assert.equal(summary.sessionsRun, 1, "the finished session survives the interruption");
    assert.equal(summary.ok, false);
    assert.equal(hung.lines.filter(line => line.event === "session").length, 1);
    assert.deepEqual(benchScratch(), []);
    liveChecks.summaryOnSignal = true;
  }
  {
    const migration = workload("multi-edit");
    const tree = snapshot();
    const handlerPaths = Object.keys(tree).filter(name => name.startsWith("src/handlers/"));
    for (const path of handlerPaths) {
      tree[path] = tree[path].replace(/import .*\n/, "import {ENDPOINT_V2} from '../endpoints.js'\n\n")
        .replace("const base = LEGACY_ENDPOINT;", "const base = ENDPOINT_V2;");
    }
    const observed = { tree, answerText: JSON.stringify({ changed: handlerPaths.length }), ops: { bash: 1 }, errors: 0 };
    assert.deepEqual(evaluate(migration, observed, { live: true }), []);
    const path = handlerPaths[0];
    tree[path] = tree[path].replace(/import .*\n/, "");
    assert.deepEqual(evaluate(migration, observed, { live: true }), ["files: wrong content " + path]);
  }
  {
    const files = snapshot();
    const explore = workload("explore");
    const expected = expectedFor(explore);
    assert.ok(Object.keys(files).some(name => name.startsWith("src/handlers/")) && !("handlers" in expected.testFiles), "src/handlers exists without tests");
    const withEmptyArea = { ...expected, testFiles: { ...expected.testFiles, handlers: 0 } };
    assert.deepEqual(evaluate(explore, { tree: files, answerText: JSON.stringify(withEmptyArea), ops: { bash: 1 }, errors: 0 }), [],
      "an area under src with no test files may be listed with 0");
    const wrongCount = { ...expected, testFiles: { ...expected.testFiles, handlers: 1 } };
    assert.equal(evaluate(explore, { tree: files, answerText: JSON.stringify(wrongCount), ops: { bash: 1 }, errors: 0 }).length, 1);
    const control = workload("control");
    const answerText = JSON.stringify(expectedFor(control));
    assert.deepEqual(evaluate(control, { tree: files, answerText, ops: { bash: 1 }, errors: 0 }), ["operations: read ran 0 times, expected at least 1"],
      "replay keeps each workload's per-tool minimum");
    assert.deepEqual(evaluate(control, { tree: files, answerText, ops: { bash: 1 }, errors: 0 }, { live: true }), [],
      "a live model may do the work with any tool");
    assert.deepEqual(evaluate(control, { tree: files, answerText, ops: {}, errors: 0 }, { live: true }), ["operations: no tool ran, so the answer was not derived"],
      "a live answer with no tool call is still rejected");
  }
  const leftovers = spawnSync("ps", ["-A", "-o", "command="], { encoding: "utf8" }).stdout.split("\n").filter(line => line.includes(scratch));
  assert.deepEqual(leftovers, [], "no child process survives the live checks");

  console.log(JSON.stringify({ ok: true, node: process.version, platform: process.platform + "-" + process.arch, arms: ARMS,
    workloads: WORKLOADS.map(item => item.id), mutantsRejected: rejected, liveRefusals: refusals.length, interrupted, liveChecks, trialsChecked: report.trials }));
} finally {
  if (harness) await harness.close();
  if (mockServer) {
    mockServer.closeAllConnections();
    mockServer.close();
  }
  releaseSignals();
  rmSync(scratch, { recursive: true, force: true, maxRetries: 5 });
}
