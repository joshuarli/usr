#!/usr/bin/env node
import { cpus, loadavg } from "node:os";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { ARMS, WORKLOADS } from "./pi_workloads.mjs";
import { createHarness } from "./pi_harness.mjs";
import { round, scheduleFor, spread } from "./pi_stats.mjs";

const USAGE = [
  "usage: pi_bench.mjs RUNTIME_DIRECTORY [--reps N] [--only ID,...] [--raw]",
  "       pi_bench.mjs RUNTIME_DIRECTORY --live --model PROVIDER/MODEL --max-sessions N [--agent-dir DIR] [--reps N]",
  "                    [--only ID,...] [--arms NAME,...] [--thinking LEVEL] [--session-timeout-ms MS] [--authorization TEXT]",
  "",
  "Without --live the benchmark replays scripted model calls against a loopback provider and measures local execution only.",
  "SIGINT, SIGTERM and SIGHUP stop child processes, remove scratch and re-raise the signal; --live refuses unless both",
  "--model and a positive --max-sessions are given, and --max-sessions 0 (the default) refuses.",
  "Exit status: 0 measured, 1 a trial was rejected or the run failed, 2 usage error or refusal.",
].join("\n");

const METRICS = ["requests", "toolResultBytes", "replayedToolBytes", "requestBytes", "declBytes", "underlyingOps", "outerCalls", "wallMs", "setupMs"];
export function summarize(trials, workloads) {
  const cells = {};
  const medians = {};
  const paired = {};
  for (const workload of workloads) {
    cells[workload.id] = {};
    medians[workload.id] = {};
    for (const arm of ARMS) {
      const own = trials.filter(trial => trial.workload === workload.id && trial.arm === arm);
      cells[workload.id][arm] = { n: own.length, ...Object.fromEntries(METRICS.map(metric => [metric, spread(own.map(trial => trial[metric]))])),
        opsByTool: own[0]?.opsByTool ?? {}, offered: own[0]?.offered ?? [] };
      medians[workload.id][arm] = { requests: cells[workload.id][arm].requests.median, toolResultBytes: cells[workload.id][arm].toolResultBytes.median,
        underlyingOps: cells[workload.id][arm].underlyingOps.median, wallMs: cells[workload.id][arm].wallMs.median };
    }
    paired[workload.id] = {};
    for (const arm of ARMS.slice(1)) {
      const ratios = metric => spread(trials.filter(trial => trial.workload === workload.id && trial.arm === arm).map(trial => {
        const base = trials.find(other => other.workload === workload.id && other.arm === "conventional" && other.rep === trial.rep);
        return trial[metric] / base[metric];
      }));
      paired[workload.id][arm] = { requests: ratios("requests"), toolResultBytes: ratios("toolResultBytes"), wallMs: ratios("wallMs") };
    }
  }
  return { cells, medians, paired };
}

export async function runBench(runtime, { reps, only, raw }) {
  const workloads = only ? WORKLOADS.filter(workload => only.includes(workload.id)) : WORKLOADS;
  const harness = await createHarness(runtime);
  const hostBefore = loadavg();
  const trials = [];
  try {
    const control = WORKLOADS.find(workload => workload.id === "control");
    for (const arm of ARMS) {
      const warm = await harness.runTrial({ workload: control, arm });
      if (!warm.valid) return { ok: false, rejected: { phase: "warm-up", workload: warm.workload, arm, reasons: warm.reasons } };
    }
    for (const { rep, workload, arms } of scheduleFor(reps, workloads)) {
      for (const arm of arms) {
        const trial = await harness.runTrial({ workload, arm });
        if (!trial.valid) return { ok: false, rejected: { rep, workload: workload.id, arm, reasons: trial.reasons } };
        trials.push({ rep, ...trial });
      }
    }
  } finally {
    await harness.close();
  }
  return {
    ok: true,
    benchmark: "pi-code-mode-transport-replay",
    measures: "local execution, request counts and tool-result bytes under scripted model calls on a loopback provider; it does not measure model quality, token cost or inference speed",
    arms: { conventional: "direct tools only, no codemode", hybrid: "codemode.mode on, direct tools kept", only: "codemode.mode only" },
    pi: harness.pi.version,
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
  const options = { reps: 5, flags: new Set() };
  const positional = [];
  const valued = new Set(["--reps", "--only", "--model", "--max-sessions", "--agent-dir", "--arms", "--thinking", "--session-timeout-ms", "--authorization"]);
  for (let index = 0; index < argv.length; index++) {
    const item = argv[index];
    if (valued.has(item)) {
      if (index + 1 >= argv.length) return { error: item + " needs a value" };
      options[item.slice(2)] = argv[++index];
    } else if (item === "--live" || item === "--raw") options.flags.add(item);
    else if (item.startsWith("--")) return { error: "unknown option " + item };
    else positional.push(item);
  }
  if (positional.length !== 1) return { error: "exactly one RUNTIME_DIRECTORY is required" };
  options.runtime = resolve(positional[0]);
  options.reps = Number(options.reps);
  if (!Number.isInteger(options.reps) || options.reps < 1) return { error: "--reps must be a positive integer" };
  if (options.only) {
    options.only = options.only.split(",");
    const unknown = options.only.filter(id => !WORKLOADS.some(workload => workload.id === id));
    if (unknown.length) return { error: "unknown workload " + unknown.join(",") };
  }
  return options;
}

async function main() {
  const options = parse(process.argv.slice(2));
  if (options.error) {
    process.stderr.write("pi_bench: " + options.error + "\n" + USAGE + "\n");
    process.exitCode = 2;
    return;
  }
  const liveOnly = ["model", "max-sessions", "agent-dir", "arms", "thinking", "session-timeout-ms", "authorization"].filter(name => options[name] !== undefined);
  if (!options.flags.has("--live")) {
    if (liveOnly.length) {
      process.stderr.write("pi_bench: --" + liveOnly[0] + " applies only with --live\n" + USAGE + "\n");
      process.exitCode = 2;
      return;
    }
    const outcome = await runBench(options.runtime, { reps: options.reps, only: options.only, raw: options.flags.has("--raw") });
    console.log(JSON.stringify(outcome));
    process.exitCode = outcome.ok ? 0 : 1;
    return;
  }
  const { refusal, runLive } = await import("./pi_live.mjs");
  const reason = refusal(options);
  if (reason) {
    process.stderr.write("pi_bench: refusing --live: " + reason + "\n");
    console.log(JSON.stringify({ ok: false, refused: reason, sessionsStarted: 0 }));
    process.exitCode = 2;
    return;
  }
  const outcome = await runLive(options);
  console.log(JSON.stringify(outcome));
  process.exitCode = outcome.ok ? 0 : 1;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) await main();
