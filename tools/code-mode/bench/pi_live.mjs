import { copyFileSync, existsSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { ARMS, WORKLOADS, evaluate } from "./pi_workloads.mjs";
import { buildSession, countOperations, disposeSession, finalText, installSignalCleanup, loadPi, readTree, writeSnapshot } from "./pi_harness.mjs";
import { median, scheduleFor } from "./pi_stats.mjs";

const REQUIRED_REPS = 5;

export function refusal(options) {
  if (!options.model) return "--model is required and has no default";
  if (!/^[^/\s]+\/\S+$/.test(options.model)) return "--model must be PROVIDER/MODEL";
  const cap = options["max-sessions"];
  if (cap === undefined || !/^\d+$/.test(cap) || Number(cap) < 1) return "--max-sessions must be a positive integer; 0 or absent refuses";
  const source = options["agent-dir"] ?? process.env.PI_CODING_AGENT_DIR;
  if (!source || !existsSync(join(resolve(source), "auth.json"))) return "--agent-dir (or PI_CODING_AGENT_DIR) must name a directory holding auth.json";
  const arms = options.arms?.split(",") ?? ARMS;
  const unknown = arms.filter(arm => !ARMS.includes(arm));
  if (unknown.length) return "unknown arm " + unknown.join(",");
  return undefined;
}

const toolResultBytes = session => session.messages.filter(message => message.role === "toolResult" || message.role === "tool").reduce((sum, message) => {
  const text = typeof message.content === "string" ? message.content : (message.content ?? []).map(part => part.text ?? "").join("");
  return sum + Buffer.byteLength(text, "utf8");
}, 0);

async function liveSession(pi, root, source, { workload, arm, rep }, options) {
  const dir = mkdtempSync(join(root, "session-"));
  const cwd = join(dir, "workspace");
  const agentDir = join(dir, "agent");
  mkdirSync(cwd, { recursive: true });
  mkdirSync(agentDir, { recursive: true });
  for (const name of ["auth.json", "models.json"]) if (existsSync(join(source, name))) copyFileSync(join(source, name), join(agentDir, name));
  process.env.PI_CODING_AGENT_DIR = agentDir;
  writeSnapshot(cwd);
  const [provider, ...rest] = options.model.split("/");
  const hookLog = [];
  const usage = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: 0 };
  let requests = 0;
  let session;
  let timedOut = false;
  let error;
  let elapsedMs;
  let answerText = "";
  let bytes = 0;
  let timer;
  try {
    const modelRuntime = await pi.sdk.ModelRuntime.create({ authPath: join(agentDir, "auth.json"), modelsPath: join(agentDir, "models.json") });
    const model = modelRuntime.getModel(provider, rest.join("/"));
    if (!model) throw new Error("model " + options.model + " is not available with the credentials in the agent directory");
    session = await buildSession(pi, { cwd, agentDir, arm, modelRuntime, model, hookLog, retry: true, thinkingLevel: options.thinking });
    session.subscribe(event => {
      if (event.type !== "message_end" || event.message?.role !== "assistant") return;
      requests++;
      const used = event.message.usage ?? {};
      for (const key of ["input", "output", "cacheRead", "cacheWrite", "totalTokens"]) usage[key] += used[key] ?? 0;
      usage.cost += used.cost?.total ?? 0;
    });
    timer = setTimeout(() => { timedOut = true; session.abort(); }, Number(options["session-timeout-ms"] ?? 300000));
    const started = performance.now();
    await session.prompt(workload.prompt);
    elapsedMs = performance.now() - started;
    answerText = finalText(session);
    bytes = toolResultBytes(session);
  } catch (caught) {
    error = String(caught?.message ?? caught);
  } finally {
    clearTimeout(timer);
    if (session) await disposeSession(session);
  }
  const operations = countOperations(hookLog);
  const tree = readTree(cwd);
  rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  const reasons = evaluate(workload, { tree, answerText, ops: operations.ops, errors: operations.errors });
  return { workload: workload.id, arm, rep, pass: !error && !timedOut && reasons.length === 0, reasons, error, timedOut, requests, tokens: usage,
    toolResultBytes: bytes, underlyingOps: operations.total, outerCalls: operations.outer, elapsedMs };
}

const spreadOf = values => values.length ? { median: median(values), min: Math.min(...values), max: Math.max(...values) } : null;

export async function runLive(options) {
  const cap = Number(options["max-sessions"]);
  const reps = options.reps;
  const workloads = options.only ? WORKLOADS.filter(workload => options.only.includes(workload.id)) : WORKLOADS;
  const arms = options.arms?.split(",") ?? ARMS;
  const full = scheduleFor(reps, workloads, arms).flatMap(({ rep, workload, arms: order }) => order.map(arm => ({ rep, workload, arm })));
  const chosen = full.slice(0, cap);
  const root = mkdtempSync(join(tmpdir(), "pi-live-"));
  const releaseSignals = installSignalCleanup("pi-live", () => [root]);
  const source = resolve(options["agent-dir"] ?? process.env.PI_CODING_AGENT_DIR);
  const saved = { HOME: process.env.HOME, PI_CODING_AGENT_DIR: process.env.PI_CODING_AGENT_DIR };
  const sessions = [];
  try {
    Object.assign(process.env, { HOME: root, XDG_CONFIG_HOME: join(root, "config"), XDG_DATA_HOME: join(root, "data"), PI_SKIP_VERSION_CHECK: "1" });
    const pi = await loadPi(options.runtime);
    for (const item of chosen) sessions.push(await liveSession(pi, root, source, item, options));
  } finally {
    rmSync(root, { recursive: true, force: true, maxRetries: 5 });
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
    releaseSignals();
  }
  const cells = {};
  for (const workload of workloads) {
    cells[workload.id] = {};
    for (const arm of arms) {
      const own = sessions.filter(session => session.workload === workload.id && session.arm === arm);
      cells[workload.id][arm] = { sessions: own.length, passed: own.filter(session => session.pass).length,
        requests: spreadOf(own.map(session => session.requests)), totalTokens: spreadOf(own.map(session => session.tokens.totalTokens)),
        toolResultBytes: spreadOf(own.map(session => session.toolResultBytes)), elapsedMs: spreadOf(own.filter(session => session.elapsedMs !== undefined).map(session => session.elapsedMs)) };
    }
  }
  const complete = chosen.length === full.length && reps >= REQUIRED_REPS;
  return {
    ok: sessions.every(session => !session.error),
    benchmark: "pi-code-mode-live",
    model: options.model,
    thinking: options.thinking ?? null,
    authorization: options.authorization ?? null,
    maxSessions: cap,
    sessionsRun: sessions.length,
    sessionsPlanned: full.length,
    reps,
    verdict: complete ? "complete" : "partial, inconclusive: fewer than " + REQUIRED_REPS + " paired repetitions of every cell ran, so no arm may be called faster or better",
    cells,
    sessions,
  };
}
