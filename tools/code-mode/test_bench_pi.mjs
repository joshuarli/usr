#!/usr/bin/env node
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { ARMS, WORKLOADS, snapshot } from "./bench/pi_workloads.mjs";
import { createHarness, installSignalCleanup } from "./bench/pi_harness.mjs";
import { scheduleFor } from "./bench/pi_stats.mjs";

if (!process.argv[2]) throw new Error("usage: test_bench_pi.mjs RUNTIME_DIRECTORY");
const runtime = resolve(process.argv[2]);
const here = dirname(fileURLToPath(import.meta.url));
const bench = join(here, "bench/pi_bench.mjs");
const scratch = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "bench-pi-test-"));
const releaseSignals = installSignalCleanup("test_bench_pi", () => [scratch]);
let harness;

const workload = id => WORKLOADS.find(candidate => candidate.id === id);
const lastJson = stdout => JSON.parse(stdout.trim().split("\n").at(-1));
const cleanEnv = extra => {
  const env = { ...process.env, ...extra };
  delete env.PI_CODING_AGENT_DIR;
  return env;
};
const run = args => spawnSync(process.execPath, [bench, runtime, ...args], { encoding: "utf8", env: cleanEnv({ TMPDIR: scratch }), timeout: 600000 });
const benchScratch = () => readdirSync(scratch).filter(name => name.startsWith("pi-bench-") || name.startsWith("pi-live-"));

try {
  assert.deepEqual(WORKLOADS.map(item => item.id), ["explore", "edit-test", "multi-edit", "diagnose", "control"]);
  assert.deepEqual(Object.keys(snapshot()), Object.keys(snapshot()));

  const order = scheduleFor(3, [workload("control")]);
  for (const arm of ARMS) assert.deepEqual(order.map(item => item.arms.indexOf(arm)).sort(), [0, 1, 2], "each arm takes each position across three repetitions");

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

  const bad = run(["--live"]);
  const refusals = [["--live"], ["--live", "--model", "p/m"], ["--live", "--max-sessions", "2"], ["--live", "--model", "p/m", "--max-sessions", "0"],
    ["--live", "--model", "p/m", "--max-sessions", "2"], ["--live", "--model", "p/m", "--max-sessions", "2", "--agent-dir", join(scratch, "missing")]];
  assert.equal(bad.status, 2);
  for (const args of refusals) {
    const result = run(args);
    assert.equal(result.status, 2, args.join(" ") + ": " + result.stderr);
    assert.match(result.stderr, /refusing --live/);
    const outcome = lastJson(result.stdout);
    assert.equal(outcome.ok, false);
    assert.equal(outcome.sessionsStarted, 0);
  }
  const strayFlag = run(["--model", "p/m"]);
  assert.equal(strayFlag.status, 2);
  assert.match(strayFlag.stderr, /applies only with --live/);
  assert.deepEqual(benchScratch(), [], "refusals create no scratch");

  const full = run([]);
  assert.equal(full.status, 0, full.stderr);
  const report = lastJson(full.stdout);
  assert.equal(report.ok, true);
  assert.equal(report.reps, 5);
  assert.equal(report.meetsMinimumReps, true);
  assert.equal(report.trials, 75);
  assert.match(report.measures, /does not measure model quality, token cost or inference speed/);
  for (const item of WORKLOADS) for (const arm of ARMS) assert.equal(report.cells[item.id][arm].n, 5);
  assert.deepEqual(benchScratch(), [], "a finished run removes its scratch");

  const interrupted = [];
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
    const child = spawn(process.execPath, [bench, runtime, "--reps", "500"], { env: cleanEnv({ TMPDIR: scratch }), stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", chunk => { stdout += chunk; });
    child.stderr.on("data", chunk => { stderr += chunk; });
    const exited = new Promise(done => child.once("exit", (code, sig) => done({ code, sig })));
    const deadline = Date.now() + 60000;
    while (!benchScratch().length && Date.now() < deadline && child.exitCode === null) await new Promise(done => setTimeout(done, 25));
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

  console.log(JSON.stringify({ ok: true, node: process.version, platform: process.platform + "-" + process.arch, arms: ARMS,
    workloads: WORKLOADS.map(item => item.id), mutantsRejected: rejected, liveRefusals: refusals.length, interrupted, trialsChecked: report.trials }));
} finally {
  if (harness) await harness.close();
  releaseSignals();
  rmSync(scratch, { recursive: true, force: true, maxRetries: 5 });
}
