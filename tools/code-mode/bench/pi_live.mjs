import { execFileSync } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { ARMS, WORKLOADS, evaluate } from "./pi_workloads.mjs";
import { buildSession, countOperations, disposeSession, emitLine, finalText, installSignalCleanup, loadPi, readTree, runtimeProblem, writeSnapshot } from "./pi_harness.mjs";
import { median, scheduleFor } from "./pi_stats.mjs";

const REQUIRED_REPS = 5;
const KEEP_ENV = ["PATH", "LANG", "LC_ALL", "TZ", "TMPDIR", "TERM", "SHELL", "PI_OFFLINE"];
const NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;
const positive = text => typeof text === "string" && /^[1-9]\d*$/.test(text);

export function refusal(options) {
  if (!options.model) return "--model is required and has no default";
  if (!/^[^/\s]+\/\S+$/.test(options.model)) return "--model must be PROVIDER/MODEL";
  if (!positive(options["max-sessions"])) return "--max-sessions must be a positive integer; 0 or absent refuses";
  if (options["session-timeout-ms"] !== undefined && !positive(options["session-timeout-ms"])) return "--session-timeout-ms must be a positive integer";
  const arms = options.arms?.split(",") ?? ARMS;
  const unknown = arms.filter(arm => !ARMS.includes(arm));
  if (unknown.length) return "unknown arm " + unknown.join(",");
  if (new Set(arms).size !== arms.length) return "--arms lists an arm twice";
  if (options["env-allow"] !== undefined && !options["env-allow"].split(",").every(name => NAME.test(name))) return "--env-allow must list environment variable names";
  if (!Number.isInteger(options.reps) || options.reps < 1 || options.reps % arms.length !== 0) return "--reps must be a positive multiple of the arm count " + arms.length;
  const source = options["agent-dir"] ?? process.env.PI_CODING_AGENT_DIR;
  if (!source || !existsSync(join(resolve(source), "auth.json"))) return "--agent-dir (or PI_CODING_AGENT_DIR) must name a directory holding auth.json";
  return runtimeProblem(options.runtime);
}

export function commandApiKey(authPath, provider, env) {
  const entry = JSON.parse(readFileSync(authPath, "utf8"))[provider];
  if (entry?.type !== "api_key" || typeof entry.key !== "string" || !entry.key.startsWith("!")) return undefined;
  const extra = entry.env === undefined ? {} : entry.env;
  if (typeof extra !== "object" || extra === null || Array.isArray(extra) || !Object.values(extra).every(value => typeof value === "string"))
    throw new Error("the API key entry for provider " + provider + " has an env that is not an object of strings");
  let key;
  try {
    key = execFileSync("/bin/sh", ["-c", entry.key.slice(1)], { env: { ...env, ...extra }, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 30000 }).trim();
  } catch (caught) {
    throw new Error("the API key command for provider " + provider + " failed" + (caught?.status != null ? " with exit " + caught.status : caught?.code ? " (" + caught.code + ")" : ""));
  }
  if (!key) throw new Error("the API key command for provider " + provider + " printed nothing");
  return key;
}

const toolResultBytes = session => session.messages.filter(message => message.role === "toolResult" || message.role === "tool").reduce((sum, message) => {
  const text = typeof message.content === "string" ? message.content : (message.content ?? []).map(part => part.text ?? "").join("");
  return sum + Buffer.byteLength(text, "utf8");
}, 0);

async function liveSession(pi, root, source, runtimeKey, { workload, arm, rep }, options, index) {
  const dir = mkdtempSync(join(root, "session-"));
  const cwd = join(dir, "workspace");
  const agentDir = join(dir, "agent");
  const credentials = join(root, "credentials-" + index);
  mkdirSync(cwd, { recursive: true });
  mkdirSync(agentDir, { recursive: true });
  mkdirSync(credentials, { mode: 0o700 });
  for (const name of ["auth.json", "models.json"]) {
    if (!existsSync(join(source, name))) continue;
    copyFileSync(join(source, name), join(credentials, name));
    chmodSync(join(credentials, name), 0o600);
  }
  writeSnapshot(cwd);
  const [provider, ...rest] = options.model.split("/");
  const hookLog = [];
  const usage = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: 0 };
  let requests = 0;
  let session;
  let timedOut = false;
  let error;
  let providerError;
  let elapsedMs;
  let answerText = "";
  let bytes = 0;
  let timer;
  try {
    const modelRuntime = await pi.sdk.ModelRuntime.create({ authPath: join(credentials, "auth.json"), modelsPath: join(credentials, "models.json"),
      modelsStorePath: join(credentials, "models-store.json") });
    if (runtimeKey) await modelRuntime.setRuntimeApiKey(provider, runtimeKey);
    const model = modelRuntime.getModel(provider, rest.join("/"));
    if (!model) throw new Error("model " + options.model + " is not available with the credentials in the agent directory");
    session = await buildSession(pi, { cwd, agentDir, arm, modelRuntime, model, hookLog, retry: true, thinkingLevel: options.thinking,
      guard: [credentials, "auth.json", "models.json"] });
    session.subscribe(event => {
      if (event.type !== "message_end" || event.message?.role !== "assistant") return;
      requests++;
      if (event.message.stopReason === "error") providerError = String(event.message.errorMessage ?? "the provider returned an error");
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
  rmSync(credentials, { recursive: true, force: true, maxRetries: 5 });
  const reasons = evaluate(workload, { tree, answerText, ops: operations.ops, errors: operations.errors }, { live: true });
  const fatal = timedOut ? undefined : (error ?? providerError);
  const pass = !fatal && !timedOut && reasons.length === 0;
  const toolTrace = pass ? undefined : hookLog.map(({ phase, name, parent, isError }) => ({ phase, name, nested: parent !== null, isError }));
  return { workload: workload.id, arm, rep, pass, reasons, error, providerError, timedOut, fatal: fatal !== undefined, toolTrace,
    requests, tokens: usage, toolResultBytes: bytes, underlyingOps: operations.total, outerCalls: operations.outer, elapsedMs };
}

const spreadOf = values => values.length ? { median: median(values), min: Math.min(...values), max: Math.max(...values) } : null;

function summarize(sessions, workloads, arms, base) {
  const cells = {};
  for (const workload of workloads) {
    cells[workload.id] = {};
    for (const arm of arms) {
      const own = sessions.filter(session => session.workload === workload.id && session.arm === arm);
      const passing = own.filter(session => session.pass);
      cells[workload.id][arm] = {
        sessions: own.length,
        passed: passing.length,
        failedOracle: own.filter(session => !session.pass && !session.timedOut && !session.fatal).length,
        timedOut: own.filter(session => session.timedOut).length,
        errored: own.filter(session => session.fatal).length,
        requests: spreadOf(passing.map(session => session.requests)),
        totalTokens: spreadOf(passing.map(session => session.tokens.totalTokens)),
        toolResultBytes: spreadOf(passing.map(session => session.toolResultBytes)),
        elapsedMs: spreadOf(passing.map(session => session.elapsedMs)),
        cost: spreadOf(passing.map(session => session.tokens.cost)),
        costPerSuccess: passing.length ? own.reduce((sum, session) => sum + session.tokens.cost, 0) / passing.length : null,
      };
    }
  }
  const failed = sessions.filter(session => !session.pass).length;
  const complete = sessions.length === base.sessionsPlanned && base.reps >= REQUIRED_REPS;
  let verdict;
  if (base.interrupted) verdict = "interrupted by " + base.interrupted + " after " + sessions.length + " sessions";
  else if (base.stoppedEarly) verdict = "stopped: " + base.stoppedEarly.reason;
  else if (failed) verdict = "failed: " + failed + " of " + sessions.length + " sessions failed the oracle, timed out or errored; metrics cover passing sessions only";
  else if (complete) verdict = "complete";
  else verdict = "partial, inconclusive: fewer than " + REQUIRED_REPS + " paired repetitions of every cell ran, so no arm may be called faster or better";
  return { event: "summary", ok: !base.interrupted && !base.stoppedEarly && failed === 0, benchmark: "pi-code-mode-live", ...base, sessionsRun: sessions.length,
    sessionsFailed: failed, verdict, cells };
}

export async function runLive(options) {
  const cap = Number(options["max-sessions"]);
  const reps = options.reps;
  const workloads = options.only ? WORKLOADS.filter(workload => options.only.includes(workload.id)) : WORKLOADS;
  const arms = options.arms?.split(",") ?? ARMS;
  const full = scheduleFor(reps, workloads, arms).flatMap(({ rep, workload, arms: order }) => order.map(arm => ({ rep, workload, arm })));
  const chosen = full.slice(0, cap);
  const base = { model: options.model, thinking: options.thinking ?? null, authorization: options.authorization ?? null, maxSessions: cap,
    sessionsPlanned: full.length, reps };
  const sessions = [];
  const pi = await loadPi(options.runtime);
  const root = mkdtempSync(join(tmpdir(), "pi-live-"));
  const releaseSignals = installSignalCleanup("pi-live", () => [root], signal => emitLine(summarize(sessions, workloads, arms, { ...base, interrupted: signal })));
  const source = resolve(options["agent-dir"] ?? process.env.PI_CODING_AGENT_DIR);
  const saved = { ...process.env };
  const kept = new Set([...KEEP_ENV, ...(options["env-allow"]?.split(",") ?? [])]);
  let stoppedEarly;
  try {
    mkdirSync(join(root, "home"));
    for (const name of Object.keys(process.env)) if (!kept.has(name)) delete process.env[name];
    Object.assign(process.env, { HOME: join(root, "home"), XDG_CONFIG_HOME: join(root, "home/config"), XDG_DATA_HOME: join(root, "home/data"),
      XDG_STATE_HOME: join(root, "home/state"), PI_SKIP_VERSION_CHECK: "1" });
    for (const [index, item] of chosen.entries()) {
      let record;
      let runtimeKey;
      try {
        runtimeKey = commandApiKey(join(source, "auth.json"), options.model.split("/")[0], saved);
      } catch (caught) {
        stoppedEarly = { reason: String(caught?.message ?? caught), sessionIndex: index };
        break;
      }
      try {
        record = await liveSession(pi, root, source, runtimeKey, item, options, index);
      } catch (caught) {
        stoppedEarly = { reason: String(caught?.message ?? caught), sessionIndex: index };
        break;
      }
      sessions.push(record);
      emitLine({ event: "session", index, ...record });
      if (record.fatal) {
        stoppedEarly = { reason: "session " + index + " failed with an authentication, model or provider error: " + (record.error ?? record.providerError), sessionIndex: index };
        break;
      }
    }
  } finally {
    rmSync(root, { recursive: true, force: true, maxRetries: 5 });
    for (const name of Object.keys(process.env)) delete process.env[name];
    Object.assign(process.env, saved);
    releaseSignals();
  }
  const outcome = summarize(sessions, workloads, arms, { ...base, ...(stoppedEarly ? { stoppedEarly } : {}) });
  emitLine(outcome);
  return outcome;
}
