#!/usr/bin/env node
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { assertChildSelection, assertLaneCatalog, childModelScope } from "./codex-api-interactive-guard.mjs";

assert(process.argv[2], "usage: node test_codex_api_interactive_runtime.mjs RUNTIME_DIR [SOURCE_ROOT]");
const runtime = resolve(process.argv[2]);
const source = resolve(process.argv[3] || process.env.PI_CODEX_API_SOURCE_ROOT || fileURLToPath(new URL("../../", import.meta.url)));
const host = join(source, "tools/pi/codex-api-interactive.mjs");
const sdk = pathToFileURL(join(runtime, "node_modules/@earendil-works/pi-coding-agent/dist/index.js")).href;
const root = mkdtempSync(join(tmpdir(), "pi-api-interactive-fixture-"));
const key = "sk-fixture-only";
const fixture = join(root, "fixture.mjs");

writeFileSync(fixture, `
import assert from "node:assert/strict";
import { appendFileSync } from "node:fs";
// Explicit post-import override for these SDK fixtures. The cold-start TUI test
// observes the real transport without importing Pi ahead of the launcher.
await import(${JSON.stringify(new URL("./core/http-dispatcher.js", sdk).href)});
assert(!Object.values(process.env).some(value => value.includes("${key}")));
let requests = 0;
globalThis.fetch = async (input, init) => {
    const request = new Request(input, init);
    const body = await request.json();
    assert.equal(request.url, "https://api.openai.com/v1/responses");
    assert.equal(request.headers.get("authorization"), "Bearer ${key}");
    assert.equal(request.redirect, "error");
    assert(!Object.values(process.env).some(value => value.includes("${key}")));
    assert.equal(process.env.PI_CODEX_API_KEY_FD, undefined);
    const scenario = process.env.FIXTURE_SCENARIO;
    const childPins = {
        "delegated": ["gpt-6.1-terra", "high"],
        "delegated-scout": ["gpt-6-luna", "medium"],
        "delegated-mechanic": ["gpt-6-luna", "medium"],
        "delegated-expert": ["gpt-6.2-sol", "medium"],
        "child-error": ["gpt-6.1-terra", "high"],
    };
    const pin = requests === 1 && childPins[scenario] || ["gpt-6.2-sol", "medium"];
    assert.equal(body.model, pin[0]);
    // Models with mid-conversation effort put the effective setting in an input
    // configuration update while keeping the request-level effort at medium.
    const configuration = body.input.findLast(item => item.type === "configuration_update");
    assert.equal(body.reasoning.effort, configuration ? "medium" : pin[1]);
    assert.equal(configuration ? configuration.reasoning?.effort : body.reasoning.effort, pin[1]);
    assert(!body.tools?.some(tool => ["create_goal", "get_goal", "update_goal"].includes(tool.name)));
    appendFileSync(process.env.FIXTURE_TRACE, JSON.stringify(body) + "\\n");
    requests++;
    if (scenario === "error" || (scenario === "child-error" && requests === 2)) {
        return new Response(JSON.stringify({ error: {
            message: "fixture rejection ${key}", type: "invalid_request_error",
        } }), { status: 400, statusText: "fixture ${key}", headers: {
            "content-type": "application/json", "x-fixture-key": "${key}",
        } });
    }
    const overrides = {
        "blocked-astra": { model: "openai/gpt-6.2-astra" },
        "blocked-model": { model: "openai/gpt-6.2-sol" },
        "blocked-effort": { thinking: "max" },
        "blocked-god": { agent: "pi-codex-api-god" },
        "blocked-async": { async: true },
        "blocked-workflow": { workflow: "fixture" },
        "blocked-runner": { runner: "other" },
    }[scenario] || {};
    const isCall = requests === 1 && scenario !== "resume";
    let item;
    if (isCall && scenario === "tool-env") {
        item = { type: "function_call", id: "fc_env", call_id: "call_env", name: "bash",
            arguments: JSON.stringify({ command: "node fixture-tool-env.cjs" }) };
    } else if (isCall) {
        item = { type: "function_call", id: "fc_1", call_id: "call_1", name: "subagent",
            arguments: JSON.stringify({ agent: scenario.startsWith("delegated-") ?
                "pi-codex-api-" + scenario.slice("delegated-".length) : "pi-codex-api-worker",
                task: "Return the child fixture proof.", ...overrides }) };
    } else {
        item = { type: "message", id: "msg_" + requests, role: "assistant", status: "completed",
            content: [{ type: "output_text", text: "Fixture answer " + requests, annotations: [] }] };
    }
    const events = [
        { type: "response.output_item.added", output_index: 0,
            item: item.type === "function_call" ? { ...item, arguments: "" } : { ...item, content: [] } },
        { type: "response.output_item.done", output_index: 0, item },
        { type: "response.completed", response: {
            id: "resp_" + requests, status: "completed", output: [item],
            usage: { input_tokens: 20, output_tokens: 7, total_tokens: 27, input_tokens_details: { cached_tokens: 0 } },
        } },
    ];
    return new Response(events.map((event, index) =>
        "event: " + event.type + "\\ndata: " + JSON.stringify({ sequence_number: index, ...event }) + "\\n\\n").join(""),
        { headers: { "content-type": "text/event-stream" } });
};
if (["ui", "ui-error"].includes(process.env.FIXTURE_SCENARIO)) {
    const { InteractiveMode } = await import(${JSON.stringify(sdk)});
    InteractiveMode.prototype.run = async function () {
        assert(this.runtimeHost.session.extensionRunner.getCommand("goal"));
        assert(this.options);
        const provider = this.runtimeHost.services.modelRuntime.getProvider("openai");
        assert.equal(provider.auth.oauth, undefined);
        await assert.rejects(provider.auth.apiKey.login(), /vault set CODEX_API_KEY/);
        appendFileSync(process.env.FIXTURE_TRACE, "ui-initialized\\n");
        if (process.env.FIXTURE_SCENARIO === "ui-error") throw new Error("fixture UI failure");
    };
}
`);

async function run(scenario, profile, sessions, options, check = false) {
    const trace = join(root, scenario + ".trace");
    const env = {
        HOME: join(root, "home"), PATH: process.env.PATH, PI_OFFLINE: "1",
        FIXTURE_TRACE: trace, FIXTURE_SCENARIO: scenario,
    };
    if (!check && !options.listModels) env.PI_CODEX_API_KEY_FD = "3";
    const args = ["--import", fixture, host, runtime, profile, sessions, JSON.stringify(options), ...(check ? ["--check"] : [])];
    const child = spawn(process.execPath, args, {
        cwd: join(root, "workspace"), env,
        stdio: env.PI_CODEX_API_KEY_FD ? ["ignore", "pipe", "pipe", "pipe"] : ["ignore", "pipe", "pipe"],
        timeout: scenario.startsWith("ui") ? 10000 : 60000, killSignal: "SIGKILL",
    });
    if (env.PI_CODEX_API_KEY_FD) child.stdio[3].end(key);
    const collect = async stream => {
        let text = "";
        for await (const chunk of stream) text += chunk;
        return text;
    };
    const [[status, signal], stdout, stderr] = await Promise.all([
        once(child, "close"), collect(child.stdout), collect(child.stderr),
    ]);
    assert.equal(signal, null, stderr);
    assert(!stdout.includes(key) && !stderr.includes(key), "credential appeared in process output");
    const raw = existsSync(trace) ? readFileSync(trace, "utf8").trim() : "";
    const requests = raw && raw !== "ui-initialized" ? raw.split("\n").map(line => JSON.parse(line)) : [];
    return { status, stdout, stderr, raw, requests };
}

function files(dir) {
    if (!existsSync(dir)) return [];
    return readdirSync(dir, { withFileTypes: true }).flatMap(entry =>
        entry.isDirectory() ? files(join(dir, entry.name)) : [join(dir, entry.name)]);
}

try {
    const pins = {
        "pi-codex-api-scout": ["gpt-6-luna", "medium"],
        "pi-codex-api-mechanic": ["gpt-6-luna", "medium"],
        "pi-codex-api-worker": ["gpt-6.1-terra", "high"],
        "pi-codex-api-expert": ["gpt-6.2-sol", "medium"],
    };
    const model = id => ({ provider: "openai", api: "openai-responses", baseUrl: "https://api.openai.com/v1", id });
    const scope = childModelScope();
    assert.equal(scope.enforce, true);
    assert.equal(scope.strict, true);
    assert.deepEqual(scope.agents, Object.fromEntries(Object.entries(pins).map(([name, [id]]) =>
        [name, { allow: ["openai/" + id] }])));
    assert.deepEqual(scope.allow, ["openai/gpt-6-luna", "openai/gpt-6.1-terra", "openai/gpt-6.2-sol"]);
    const catalog = scope.allow.map(id => model(id.slice("openai/".length)));
    assertLaneCatalog(catalog);
    for (const missing of catalog) {
        assert.throws(() => assertLaneCatalog(catalog.filter(entry => entry !== missing)), /no fallback/);
    }
    for (const [id, thinking] of Object.values(pins)) {
        const context = { model: model(id), thinkingLevel: thinking, isProjectTrusted: () => false };
        assertChildSelection(context);
        assert.throws(() => assertChildSelection({ ...context, thinkingLevel: "max" }), /outside/);
        assert.throws(() => assertChildSelection({ ...context, isProjectTrusted: () => true }), /outside/);
    }
    assert.throws(() => assertChildSelection({ model: model("gpt-6.2-astra"), thinkingLevel: "medium",
        isProjectTrusted: () => false }), /outside/);
    for (const dir of ["workspace", "home", "sessions"]) mkdirSync(join(root, dir), { recursive: true });
    const profile = name => {
        const path = join(root, name);
        mkdirSync(path);
        return path;
    };
    writeFileSync(join(root, "workspace/fixture-tool-env.cjs"), `
const assert = require("node:assert/strict");
assert(!Object.values(process.env).some(value => value.includes("${key}")));
assert.equal(process.env.PI_CODEX_API_KEY_FD, undefined);
assert.equal(process.env.OPENAI_API_KEY, "sk-pi-codex-api-placeholder");
console.log("tool environment proof");
`);
    const sessions = join(root, "sessions");
    let result = await run("check", profile("check"), sessions, {}, true);
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(JSON.parse(result.stdout), { type: "pi_api.ready" });
    assert.equal(result.requests.length, 0);

    result = await run("models", profile("models"), sessions, { listModels: true });
    assert.equal(result.status, 0, result.stderr);
    for (const id of scope.allow) assert(result.stdout.split("\n").includes(id), id);
    assert.doesNotMatch(result.stdout, /astra|anthropic|google/i);
    assert.equal(result.requests.length, 0);

    result = await run("delegated", profile("delegated"), sessions, { print: true, prompt: "Fixture parent prompt" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.requests.length, 3, JSON.stringify(result));
    assert.match(JSON.stringify(result.requests[0].input), /Fixture parent prompt/);
    assert.match(JSON.stringify(result.requests[1].input), /Return the child fixture proof/);
    const worker = result.requests[1];
    const tools = [...worker.tools ?? [], ...worker.input.flatMap(item => item.type === "additional_tools" ? item.tools : [])];
    assert(tools.some(tool => tool.name === "bash"));
    assert(!tools.some(tool => tool.name === "subagent"));

    for (const role of ["scout", "mechanic", "expert"]) {
        const scenario = "delegated-" + role;
        result = await run(scenario, profile(scenario), join(root, scenario + "-sessions"),
            { print: true, prompt: "Fixture " + role + " prompt" });
        assert.equal(result.status, 0, result.stderr);
        assert.equal(result.requests.length, 3, JSON.stringify(result));
        const child = result.requests[1];
        assert.match(JSON.stringify(child.input), /Return the child fixture proof/);
        const childTools = [...child.tools ?? [], ...child.input.flatMap(item => item.type === "additional_tools" ? item.tools : [])];
        assert(!childTools.some(tool => tool.name === "subagent"));
        assert.equal(childTools.some(tool => tool.name === "bash"), role !== "scout");
        if (role === "scout") assert(!childTools.some(tool => ["edit", "write"].includes(tool.name)));
    }

    result = await run("child-error", profile("child-error"), join(root, "child-error-sessions"),
        { print: true, prompt: "Fixture child failure" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.requests.length, 3, JSON.stringify(result));
    assert.match(JSON.stringify(result.requests[2].input), /fixture rejection/);

    result = await run("tool-env", profile("tool-env"), join(root, "tool-env-sessions"),
        { print: true, prompt: "Check tool environment" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.requests.length, 2);
    assert.match(JSON.stringify(result.requests[1].input), /tool environment proof/);

    for (const scenario of ["blocked-astra", "blocked-model", "blocked-effort", "blocked-god", "blocked-async", "blocked-workflow", "blocked-runner"]) {
        const blockedSessions = join(root, scenario + "-sessions");
        mkdirSync(blockedSessions);
        result = await run(scenario, profile(scenario), blockedSessions, { print: true, prompt: "Fixture block prompt" });
        assert.equal(result.status, 0, result.stderr);
        assert.equal(result.requests.length, 2, JSON.stringify(result));
        assert.match(JSON.stringify(result.requests[1].input), /foreground|blocked|override/i, scenario);
    }

    result = await run("resume", profile("resume"), sessions, { print: true, prompt: "Fixture resume prompt", continue: true });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.requests.length, 1);
    assert.match(JSON.stringify(result.requests[0].input), /Fixture parent prompt/);

    result = await run("error", profile("error"), sessions, { print: true, prompt: "Fixture failure" });
    assert.notEqual(result.status, 0, JSON.stringify(result));
    assert.equal(result.requests.length, 1);
    assert.match(result.stderr + result.stdout, /fixture rejection/);
    const persistedErrors = files(sessions).map(file => readFileSync(file, "utf8")).join("\n");
    assert.match(persistedErrors, /fixture rejection/);
    assert(!persistedErrors.includes(key), "provider error persisted the credential");

    result = await run("ui", profile("ui"), sessions, {});
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.raw, "ui-initialized");
    result = await run("ui-error", profile("ui-error"), sessions, {});
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, /fixture UI failure/);
    assert.equal(result.raw, "ui-initialized");

    for (const file of files(root)) {
        if (file !== fixture && !file.endsWith("fixture-tool-env.cjs")) {
            assert(!readFileSync(file).includes(key), `credential written to ${file}`);
        }
    }
    console.log("ok: offline interactive profile, native worker, policy, persistence and UI construction");
} finally {
    rmSync(root, { recursive: true, force: true });
}
