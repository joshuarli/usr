#!/usr/bin/env node
import { cpus, homedir, loadavg, tmpdir } from "node:os";
import { mkdirSync, rmSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { WORKLOADS, evaluate } from "./pi_workloads.mjs";
import { createHarness, installSignalCleanup, readTree, runtimeProblem, writeSnapshot } from "./pi_harness.mjs";
import { round, scheduleFor, spread } from "./pi_stats.mjs";
import { ARM_NAMES, createFxHarness, scriptedSteps, toolCallSummary, verifyFxBinary } from "./fx_harness.mjs";
import { createFxBench } from "./fx_workloads.mjs";

const USAGE = [
  "usage: fx_bench.mjs [-h|--help]",
  "       fx_bench.mjs FX_BINARY [--pi-runtime RUNTIME] [--reps N] [--only ID,...] [--raw]",
  "",
  "Runs the four-arm replay benchmark on the same pi_workloads workloads and oracles:",
  "pi-conventional, pi-hybrid, fx-conventional and fx-shell-composed.",
  "Providers are scripted loopback fixtures; the report measures local execution, requests and tool-result bytes only.",
  "It does not measure model quality, token cost or inference speed. --reps (default 8) must be a multiple of 4.",
  "FX_BINARY must match the checked-in 0.0.20 release pin. --pi-runtime defaults to USR_PI_RUNTIME_DIR or",
  "~/.local/share/pi-runtime/current. Exit status: 0 measured, 1 rejected trial or run failure, 2 usage or refusal.",
].join("\n");

const METRICS = ["requests", "toolResultBytes", "replayedToolBytes", "requestBytes", "declBytes", "underlyingOps", "outerCalls", "wallMs", "setupMs", "localOverheadMs"];

export function summarize(trials, workloads) {
  const cells = {};
  const medians = {};
  const paired = {};
  for (const workload of workloads) {
    cells[workload.id] = {};
    medians[workload.id] = {};
    for (const arm of ARM_NAMES) {
      const own = trials.filter(trial => trial.workload === workload.id && trial.arm === arm);
      cells[workload.id][arm] = {
        n: own.length,
        ...Object.fromEntries(METRICS.map(metric => [metric, spread(own.map(trial => trial[metric]))])),
        tokens: null,
        opsByTool: own[0]?.opsByTool ?? {},
        offered: own[0]?.offered ?? [],
      };
      medians[workload.id][arm] = {
        requests: cells[workload.id][arm].requests.median,
        toolResultBytes: cells[workload.id][arm].toolResultBytes.median,
        tokens: null,
        wallMs: cells[workload.id][arm].wallMs.median,
        setupMs: cells[workload.id][arm].setupMs.median,
        localOverheadMs: cells[workload.id][arm].localOverheadMs.median,
      };
    }
    paired[workload.id] = {};
    for (const arm of ARM_NAMES.slice(1)) {
      const ratio = metric => spread(trials.filter(trial => trial.workload === workload.id && trial.arm === arm).map(trial => {
        const base = trials.find(other => other.workload === workload.id && other.arm === "pi-conventional" && other.rep === trial.rep);
        if (!base || !base[metric]) return 0;
        return trial[metric] / base[metric];
      }));
      paired[workload.id][arm] = { requests: ratio("requests"), toolResultBytes: ratio("toolResultBytes"), wallMs: ratio("wallMs") };
    }
  }
  return { cells, medians, paired };
}

async function runFxTrial(fx, plans, workload, arm) {
  const remaining = [...plans.plan(workload.id, arm)];
  const outcome = await fx.runSession({
    setup: ({ workspace }) => writeSnapshot(workspace),
    settings: { permission: plans.permission },
    next: scriptedSteps(remaining),
    prompt: workload.prompt,
    timeoutMs: 30000,
  });
  const problems = [];
  if (outcome.timedOut) problems.push("session: timed out");
  if (outcome.exit?.code !== 0) problems.push("session: fx exited " + JSON.stringify(outcome.exit));
  if (outcome.providerErrors.length) problems.push(...outcome.providerErrors.map(message => "provider: " + message));
  if (remaining.length) problems.push("provider: the agent did not consume every planned response");
  if (!outcome.result) problems.push("session: fx produced no JSON result");
  const operations = toolCallSummary(outcome.result);
  const answerText = String(outcome.result?.final_output ?? outcome.result?.output ?? "");
  const tree = readTree(outcome.workspace);
  const reasons = [...problems, ...evaluate(workload, { tree, answerText, ops: operations.ops, errors: operations.errors })];
  rmSync(outcome.dir, { recursive: true, force: true, maxRetries: 5 });
  return {
    workload: workload.id, arm, valid: reasons.length === 0, reasons,
    wallMs: outcome.wallMs, setupMs: outcome.setupMs ?? outcome.wallMs, localOverheadMs: outcome.wallMs,
    ...outcome.metrics, tokens: null, underlyingOps: Object.values(operations.ops).reduce((sum, count) => sum + count, 0),
    outerCalls: 0, opsByTool: operations.ops, errors: operations.errors, answerText,
  };
}

async function runPiTrial(harness, workload, arm, label) {
  const trial = await harness.runTrial({ workload, arm });
  return { ...trial, arm: label, localOverheadMs: trial.setupMs + trial.wallMs, tokens: null };
}

function renamePiArm(arm) {
  return arm === "pi-conventional" ? "conventional" : "hybrid";
}

export async function runFourArmBench(binary, { piRuntime, reps, only, raw, scratchBase = process.env.TMPDIR ?? tmpdir() }) {
  const workloads = only ? WORKLOADS.filter(workload => only.includes(workload.id)) : WORKLOADS;
  const fxInfo = verifyFxBinary(binary);
  const runtime = resolve(piRuntime);
  const missing = runtimeProblem(runtime);
  if (missing) throw new Error(missing);
  mkdirSync(scratchBase, { recursive: true });
  const plans = createFxBench({ binary: fxInfo.binary, repoRoot: resolve(import.meta.dirname, "../../..") });
  let fx;
  let pi;
  try {
    fx = await createFxHarness(fxInfo.binary, { scratchBase, installSignals: false });
    pi = await createHarness(runtime, { scratchBase, installSignals: false });
  } catch (error) {
    if (fx) await fx.close();
    if (pi) await pi.close();
    throw error;
  }
  const releaseSignals = installSignalCleanup("fx-bench", () => [fx.root, pi.root]);
  const hostBefore = loadavg();
  const trials = [];
  const control = WORKLOADS.find(workload => workload.id === "control");
  const runArm = async (workload, arm) => {
    if (arm.startsWith("pi-")) return runPiTrial(pi, workload, renamePiArm(arm), arm);
    return runFxTrial(fx, plans, workload, arm);
  };
  try {
    for (const arm of ARM_NAMES) {
      const warm = await runArm(control, arm);
      if (!warm.valid) return { ok: false, rejected: { phase: "warm-up", workload: warm.workload, arm, reasons: warm.reasons } };
    }
    for (const { rep, workload, arms } of scheduleFor(reps, workloads, ARM_NAMES)) {
      for (const arm of arms) {
        const trial = await runArm(workload, arm, rep);
        if (!trial.valid) return { ok: false, rejected: { rep, workload: workload.id, arm, reasons: trial.reasons } };
        trials.push({ rep, ...trial });
      }
    }
  } finally {
    releaseSignals();
    await fx.close();
    await pi.close();
  }
  return {
    ok: true,
    benchmark: "fx-code-mode-four-arm-replay",
    measures: "local execution, request counts and tool-result bytes under scripted model calls on loopback providers; it does not measure model quality, token cost or inference speed",
    tokensNote: "unmeasured in scripted replay: loopback providers report no model token usage and no live inference is in this run",
    localOverheadNote: "pi arms sum session setupMs and prompt wallMs; fx arms use process wallMs including startup",
    arms: {
      "pi-conventional": "Pi direct tools only, no codemode",
      "pi-hybrid": "Pi codemode.mode on, direct tools kept",
      "fx-conventional": "FX direct read/edit/shell tools, one call per step or parallel batch",
      "fx-shell-composed": "FX shell composition with MCP fixtures and jaq/XSH filtering in one round trip",
    },
    live: { ran: false, jobs: 0, note: "no live model inference was run; all rows are deterministic loopback replay" },
    fx: fxInfo,
    pi: pi.pi.version,
    node: process.version,
    platform: process.platform + "-" + process.arch,
    reps,
    meetsMinimumReps: reps >= 5,
    trials: trials.length,
    host: { cpus: cpus().length, loadavgBefore: hostBefore.map(round), loadavgAfter: loadavg().map(round) },
    workloads: workloads.map(workload => ({ id: workload.id, title: workload.title })),
    ...summarize(trials, workloads),
    ...(raw ? { raw: trials } : {}),
  };
}

function parse(argv) {
  const options = { reps: 8, flags: new Set() };
  const positional = [];
  const valued = new Set(["--pi-runtime", "--reps", "--only"]);
  for (let index = 0; index < argv.length; index++) {
    const item = argv[index];
    if (valued.has(item)) {
      if (index + 1 >= argv.length) return { error: item + " needs a value" };
      options[item.slice(2)] = argv[++index];
    } else if (item === "--raw") options.flags.add(item);
    else if (item.startsWith("--")) return { error: "unknown option " + item };
    else positional.push(item);
  }
  if (positional.length !== 1) return { error: "exactly one FX_BINARY is required" };
  options.binary = positional[0];
  options.piRuntime = options["pi-runtime"] ?? process.env.USR_PI_RUNTIME_DIR ?? join(homedir(), ".local/share/pi-runtime/current");
  options.reps = /^\d+$/.test(String(options.reps)) ? Number(options.reps) : 0;
  if (options.reps < 1 || options.reps % ARM_NAMES.length !== 0) return { error: "--reps must be a positive multiple of the arm count " + ARM_NAMES.length };
  const missing = runtimeProblem(resolve(options.piRuntime));
  if (missing) return { error: missing };
  if (options.only) {
    options.only = options.only.split(",");
    const unknown = options.only.filter(id => !WORKLOADS.some(workload => workload.id === id));
    if (unknown.length) return { error: "unknown workload " + unknown.join(",") };
  }
  return options;
}

async function main() {
  const argv = process.argv.slice(2);
  if (argv.includes("-h") || argv.includes("--help")) {
    process.stdout.write(USAGE + "\n");
    return;
  }
  if (!argv.length) {
    process.stderr.write(USAGE + "\n");
    process.exitCode = 2;
    return;
  }
  const options = parse(argv);
  if (options.error) {
    process.stderr.write("fx_bench: " + options.error + "\n" + USAGE + "\n");
    process.exitCode = 2;
    return;
  }
  try {
    verifyFxBinary(options.binary);
  } catch (error) {
    process.stderr.write("fx_bench: " + String(error?.message ?? error) + "\n");
    process.exitCode = 2;
    return;
  }
  const outcome = await runFourArmBench(options.binary, { piRuntime: options.piRuntime, reps: options.reps, only: options.only, raw: options.flags.has("--raw") });
  console.log(JSON.stringify(outcome));
  process.exitCode = outcome.ok ? 0 : 1;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    await main();
  } catch (error) {
    process.stderr.write("fx_bench: " + String(error?.message ?? error) + "\n");
    process.exitCode = 1;
  }
}
