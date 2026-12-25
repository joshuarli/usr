#!/usr/bin/env node
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { spawn } from "node:child_process";
import { once } from "node:events";

assert(process.argv[2], "usage: node tools/pi/test_codex_api_runtime.mjs RUNTIME_DIRECTORY");
const runtime = resolve(process.argv[2]);
const sdk = pathToFileURL(join(runtime, "node_modules/@earendil-works/pi-coding-agent/dist/index.js")).href;
const host = fileURLToPath(new URL("./codex-api.mjs", import.meta.url));
const root = mkdtempSync(join(tmpdir(), "pi-codex-api-fixture-"));
const fixture = join(root, "transport.mjs");
const key = "sk-fixture-only";
const placeholder = "sk-pi-codex-api-placeholder";
const role = "pi-codex-api-worker";
const prompt = "@literal prompt with --flags";

writeFileSync(fixture, `
import assert from "node:assert/strict";
import { appendFileSync } from "node:fs";

// Keep this fetch fixture as an explicit post-import override when Pi configures
// its dispatcher. The cold-start TUI check mocks below fetch instead.
await import(${JSON.stringify(new URL("./core/http-dispatcher.js", sdk).href)});
if (process.env.FIXTURE_SCENARIO !== "missing-fd") {
    assert(!Object.values(process.env).some(value => value.includes("${key}")), "credential was present in the initial SDK environment");
}
let requests = 0;
globalThis.fetch = async (input, init) => {
    const request = new Request(input, init);
    const body = await request.json();
    appendFileSync(process.env.FIXTURE_TRACE, JSON.stringify({ url: request.url, method: request.method, body }) + "\\n");
    assert.equal(request.url, "https://api.openai.com/v1/responses");
    assert.equal(request.method, "POST");
    assert.equal(request.headers.get("authorization"), "Bearer ${key}");
    assert.equal(request.redirect, "error");
    assert.equal(process.env.OPENAI_API_KEY, "${placeholder}");
    assert.equal(process.env.PI_CODEX_API_KEY_FD, undefined);
    assert(!Object.values(process.env).some(value => value.includes("${key}")), "credential was present in the SDK environment");
    assert.equal(body.model, process.env.FIXTURE_MODEL);
    const updates = body.input.filter(item => item.type === "configuration_update").map(item => item.reasoning.effort);
    const wireEffort = process.env.FIXTURE_EFFORT === "off" ? "none" : process.env.FIXTURE_EFFORT;
    assert.equal(body.reasoning.effort, updates.length ? "medium" : wireEffort);
    assert(updates.every(effort => effort === wireEffort), JSON.stringify(updates));
    requests++;
    const scenario = process.env.FIXTURE_SCENARIO;
    if (scenario === "interrupt") {
        setImmediate(() => process.kill(process.pid, "SIGTERM"));
        return new Promise((_resolve, reject) => {
            request.signal.addEventListener("abort", () => reject(request.signal.reason), { once: true });
        });
    }
    if (scenario === "provider-error") {
        return Response.json({ error: { message: "fixture provider rejected request", type: "invalid_request_error" } }, { status: 400 });
    }
    let item;
    if (scenario === "tool-env" && (requests === 1 || requests === 3)) {
        item = {
            type: "function_call", id: "fc_env_" + requests, call_id: "call_env_" + requests, name: "bash",
            arguments: JSON.stringify({ command: "node fixture-tool-env.cjs" }),
        };
    } else if (requests === (scenario === "tool-env" ? 2 : 1) && scenario !== "parent-mismatch") {
        const input = scenario === "blocked-astra" ? { model: "openai/gpt-6.3-astra" } :
            scenario === "blocked-async" ? { async: true } :
            scenario === "blocked-workflow" ? { workflow: "fixture" } :
            scenario === "blocked-machine" ? { machine: "other-host" } : {};
        item = {
            type: "function_call", id: "fc_fixture", call_id: "call_fixture", name: "subagent",
            arguments: JSON.stringify({ agent: "${role}", task: "Return the child fixture proof.", ...input }),
        };
    } else {
        const text = "Fixture answer " + requests;
        item = {
            type: "message", id: "msg_" + requests, role: "assistant", status: "completed",
            content: [{ type: "output_text", text, annotations: [] }],
        };
    }
    const events = [
        { type: "response.output_item.added", output_index: 0,
          item: item.type === "function_call" ? { ...item, arguments: "" } : { ...item, content: [] } },
        { type: "response.output_item.done", output_index: 0, item },
        { type: "response.completed", response: {
            id: "resp_" + requests, status: "completed", output: [item],
            usage: { input_tokens: 20, output_tokens: 7, total_tokens: 27,
                     input_tokens_details: { cached_tokens: 2, cache_write_tokens: 3 } },
        } },
    ];
    return new Response(events.map((event, index) =>
        "event: " + event.type + "\\ndata: " + JSON.stringify({ sequence_number: index, ...event }) + "\\n\\n").join(""),
        { headers: { "content-type": "text/event-stream" } });
};

if (["parent-mismatch", "child-mismatch", "wire-mismatch"].includes(process.env.FIXTURE_SCENARIO)) {
    const { AgentSession } = await import(${JSON.stringify(sdk)});
    const bind = AgentSession.prototype.bindExtensions;
    let bindings = 0;
    AgentSession.prototype.bindExtensions = async function (...args) {
        const target = ++bindings === (process.env.FIXTURE_SCENARIO === "parent-mismatch" ? 1 : 2);
        if (target && process.env.FIXTURE_SCENARIO !== "wire-mismatch") this.setThinkingLevel("high");
        await bind.apply(this, args);
        if (target && process.env.FIXTURE_SCENARIO === "wire-mismatch") {
            this.agent.onPayload = payload => ({ ...payload, model: "gpt-6.3-astra" });
        }
    };
}
`);

async function start(scenario, dir, checkOnly = false, input = prompt, model = "gpt-6.2-sol", effort = "medium") {
    const trace = join(root, [scenario, model, effort].join("-") + ".requests");
    const cwd = join(root, "workspace");
    const home = join(root, "home");
    const env = {
        HOME: home,
        PATH: process.env.PATH,
        XDG_CONFIG_HOME: join(home, "config"),
        XDG_DATA_HOME: join(home, "data"),
        XDG_CACHE_HOME: join(home, "cache"),
        XDG_STATE_HOME: join(home, "state"),
        OPENAI_API_KEY: scenario === "missing-fd" ? key : "sk-ambient-ignored",
        PI_OFFLINE: "1",
        PI_CODING_AGENT_DIR: dir,
        FIXTURE_TRACE: trace,
        FIXTURE_SCENARIO: scenario,
        FIXTURE_MODEL: model,
        FIXTURE_EFFORT: effort,
    };
    const sendCredential = !checkOnly && scenario !== "missing-fd";
    if (sendCredential) env.PI_CODEX_API_KEY_FD = "3";
    const child = spawn(process.execPath, ["--import", fixture, host, runtime, dir, model, effort, ...(checkOnly ? ["--check"] : [])], {
        cwd, env, stdio: sendCredential ? ["pipe", "pipe", "pipe", "pipe"] : ["pipe", "pipe", "pipe"],
        timeout: 180000, killSignal: "SIGKILL",
    });
    const output = async stream => {
        let text = "";
        stream.setEncoding("utf8");
        for await (const chunk of stream) text += chunk;
        return text;
    };
    const closed = once(child, "close");
    child.stdin.end(JSON.stringify({ prompt: input }));
    if (sendCredential) child.stdio[3].end(key);
    const [[status, signal], stdout, stderr] = await Promise.all([closed, output(child.stdout), output(child.stderr)]);
    assert.equal(signal, scenario === "interrupt" ? "SIGTERM" : null, stderr);
    assert(!stdout.includes(key) && !stderr.includes(key), "fixture key appeared in process output");
    try {
        const events = stdout.trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
        let requests = [];
        try {
            requests = readFileSync(trace, "utf8").trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
        } catch (error) {
            if (error.code !== "ENOENT") throw error;
        }
        return { status, stderr, events, requests };
    } catch (error) {
        throw new Error("Invalid fixture trace or SDK event output: " + stdout.slice(0, 2000), { cause: error });
    }
}

function profile(name) {
    const dir = join(root, name);
    mkdirSync(dir, { mode: 0o700 });
    return dir;
}

function result(run, success) {
    const diagnostic = JSON.stringify({ stderr: run.stderr, tail: run.events.slice(-4) }).slice(-4500);
    assert.equal(run.status, success ? 0 : 1, diagnostic);
    assert.equal(run.events.filter(event => event.type === "pi_api.result").length, 1, diagnostic);
    assert.equal(run.events.at(-1)?.success, success, diagnostic);
    return run.events.at(-1);
}

try {
    const workspace = join(root, "workspace");
    const userSkill = join(root, "home/.agents/skills/fixture-user-skill");
    mkdirSync(userSkill, { recursive: true });
    writeFileSync(join(userSkill, "SKILL.md"),
        "---\nname: fixture-user-skill\ndescription: fixture user skill discovery\n---\nFixture skill.\n");
    mkdirSync(join(workspace, ".pi/extensions"), { recursive: true });
    writeFileSync(join(workspace, "AGENTS.md"), "Project fixture instructions.\n");
    writeFileSync(join(workspace, "fixture-tool-env.cjs"), `
const assert = require("node:assert/strict");
assert.equal(process.env.OPENAI_API_KEY, "${placeholder}");
assert.equal(process.env.PI_CODEX_API_KEY_FD, undefined);
assert(!Object.values(process.env).some(value => value.includes("${key}")));
console.log("Tool credential placeholder proof");
`);
    writeFileSync(join(workspace, ".pi/extensions/fixture.js"), 'throw new Error("project extension loaded");\n');
    writeFileSync(join(workspace, ".pi/settings.json"), JSON.stringify({
        subagents: { modelScope: { enforce: true, strict: true, allow: ["openai/gpt-6.3-astra"] } },
    }));
    const dir = profile("shared-profile");
    const ready = await start("preflight", dir, true);
    assert.equal(ready.status, 0, JSON.stringify(ready));
    assert.deepEqual(ready.events, [{ type: "pi_api.ready", model: "gpt-6.2-sol", provider: "openai", effort: "medium" }]);
    assert.equal(ready.requests.length, 0);
    assert(!existsSync(join(dir, "auth.json")), "preflight wrote credential storage");

    const missing = await start("missing-fd", profile("missing-fd"));
    result(missing, false);
    assert.equal(missing.requests.length, 0);
    assert.match(JSON.stringify(missing.events), /requires a vault credential pipe/);

    const delegated = await start("delegated", dir);
    const totals = result(delegated, true);
    assert.equal(delegated.requests.length, 3, JSON.stringify(delegated.events.slice(-4)));
    const parentInput = JSON.stringify(delegated.requests[0].body.input);
    assert.match(parentInput, /@literal prompt with --flags/);
    assert.match(parentInput, /Project fixture instructions/);
    assert.match(parentInput, /fixture user skill discovery/);
    assert(parentInput.includes(role), "parent did not advertise the available worker");
    assert.match(JSON.stringify(delegated.requests[1].body.input), /Return the child fixture proof/);
    const worker = delegated.requests[1].body;
    const tools = [...worker.tools ?? [], ...worker.input.flatMap(item => item.type === "additional_tools" ? item.tools : [])];
    assert(tools.some(tool => tool.name === "bash"), "worker did not receive coding tools");
    assert(!tools.some(tool => tool.name === "subagent"), "worker exposed further delegation");
    assert(totals.usage.input > 0 && totals.usage.output === 21 && totals.cost > 0, JSON.stringify(totals));
    const workerAuth = join(dir, "auth.json");
    if (existsSync(workerAuth)) assert.deepEqual(JSON.parse(readFileSync(workerAuth, "utf8")), {});

    for (const [model, effort] of [["gpt-6-luna", "low"], ["gpt-6-luna", "off"], ["gpt-6.2-sol", "high"], ["gpt-6.1-terra", "max"]]) {
        const name = `selected-${model}-${effort}`;
        const selected = await start("selected", profile(name), false, prompt, model, effort);
        result(selected, true);
        assert.deepEqual(selected.requests.map(request => request.body.model), [model, model, model], name);
    }
    for (const [model, effort, reason] of [
        ["gpt-6.3-astra", "medium", /did not select the direct OpenAI model/], ["no-such-model", "medium", /did not select the direct OpenAI model/],
        ["gpt-4.1", "off", /is not a reasoning model/],
        ["gpt-6.2-sol", "off", /does not support off reasoning/], ["gpt-6-luna", "minimal", /does not support minimal reasoning/],
    ]) {
        const refused = await start("refused", profile(`refused-${model}-${effort}`), true, prompt, model, effort);
        assert.equal(refused.status, 1, JSON.stringify(refused));
        assert.match(JSON.stringify(refused.events), reason);
        assert.equal(refused.requests.length, 0);
    }

    const toolEnv = await start("tool-env", profile("tool-env"));
    result(toolEnv, true);
    assert.equal(toolEnv.requests.length, 5);
    assert.match(JSON.stringify(toolEnv.requests[1].body.input), /Tool credential placeholder proof/);
    assert.match(JSON.stringify(toolEnv.requests[3].body.input), /Tool credential placeholder proof/);

    for (const scenario of ["blocked-astra", "blocked-async", "blocked-workflow", "blocked-machine", "child-mismatch"]) {
        const denied = await start(scenario, profile(scenario));
        result(denied, true);
        assert.equal(denied.requests.length, 2, `${scenario} made an unexpected child request`);
        const execution = denied.events.find(event => event.type === "tool_execution_end" && event.toolName === "subagent");
        assert(execution?.isError, `${scenario} was not denied: ${JSON.stringify(execution)}`);
        if (scenario === "child-mismatch") assert.match(JSON.stringify(execution), /unexpected reasoning level/);
    }

    const parentMismatch = await start("parent-mismatch", profile("parent-mismatch"));
    result(parentMismatch, false);
    assert.equal(parentMismatch.requests.length, 0);
    assert.match(JSON.stringify(parentMismatch.events), /unexpected reasoning level/);
    const wireMismatch = await start("wire-mismatch", profile("wire-mismatch"));
    result(wireMismatch, false);
    assert.equal(wireMismatch.requests.length, 1, "an invalid child request reached transport");
    assert.match(JSON.stringify(wireMismatch.events), /outside the selected model and reasoning profile/);
    const failure = await start("provider-error", profile("provider-error"), false, "/skill:fixture-user-skill check");
    result(failure, false);
    assert.equal(failure.requests.length, 1);
    assert.match(JSON.stringify(failure.requests[0].body.input), /Fixture skill/);
    assert.match(JSON.stringify(failure.events), /fixture provider rejected request/);

    const interrupted = await start("interrupt", profile("interrupt"));
    assert.equal(interrupted.status, null);
    assert.equal(interrupted.requests.length, 1);
    assert.match(interrupted.stderr, /Pi API job interrupted/);
    assert(!interrupted.events.some(event => event.type === "pi_api.result"));

    console.log("ok: real Pi API SDK used the exact OpenAI Responses route for its parent and native worker");
} finally {
    rmSync(root, { recursive: true, force: true });
}
