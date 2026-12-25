// Embeds Pi for pi-codex-api and pi-codex-api-interactive: Pi opens a session with its own terminal UI only as a library, and the vault key
// can stay out of Pi's reach only inside its process. SETUP_FILE, written by tools/api-launchers/pi_api_profile.xsh, holds every choice.
import { closeSync, fstatSync, readFileSync, readSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { guard, laneCatalog } from "./codex-api-guard.mjs";

delete process.env.OSC7577_TOKEN;
const setup = JSON.parse(readFileSync(process.argv[2], "utf8"));
const { policy, parent } = setup;
const checkOnly = process.argv[3] === "--check";
const offline = checkOnly || setup.list_models;
let key;
let interrupted;
let runtime;
let violation;
for (const signal of ["SIGINT", "SIGQUIT"]) process.on(signal, () => {
    interrupted ??= signal;
    process.kill(process.pid, "SIGTERM");
});
process.on("exit", () => {
    if (!interrupted) return;
    if (setup.batch) console.error("Pi API job interrupted");
    process.removeAllListeners(interrupted);
    process.kill(process.pid, interrupted);
});

const redacted = text => key ? String(text).replaceAll(key, "[redacted]") : String(text);
const emit = event => console.log(redacted(JSON.stringify(event)));

function readCredential() {
    const descriptor = process.env.PI_CODEX_API_KEY_FD;
    delete process.env.PI_CODEX_API_KEY_FD;
    if (offline) return;
    const fd = Number(descriptor);
    if (!/^\d+$/.test(descriptor ?? "") || fd < 3 || fd > 0x7fffffff) throw new Error("Pi API job requires a vault credential pipe");
    const buffer = Buffer.alloc(4097);
    try {
        const pipe = fstatSync(fd);
        if (!pipe.isFIFO() && !pipe.isSocket()) throw new Error("Pi API job requires an anonymous vault credential pipe");
        let length = 0;
        for (let count = -1; count && length < buffer.length; length += count) count = readSync(fd, buffer, length, buffer.length - length, null);
        const value = buffer.toString("utf8", 0, length);
        if (length === buffer.length || !/^sk-[A-Za-z0-9_-]+$/.test(value) || value === setup.environment.OPENAI_API_KEY) {
            throw new Error("The vault value must be an OpenAI API key");
        }
        return value;
    } finally {
        buffer.fill(0);
        closeSync(fd);
    }
}

function requestedEffort(body) {
    // Pi carries some models' effort in configuration_update items and keeps the top-level value at medium, so that the cached prefix survives.
    const updates = Array.isArray(body.input) ? body.input.filter(item => item?.type === "configuration_update") : [];
    if (!updates.length) return body.reasoning?.effort;
    const efforts = new Set(updates.map(item => item.reasoning?.effort));
    return efforts.size === 1 && body.reasoning?.effort === "medium" ? [...efforts][0] : undefined;
}

// Pi gets a placeholder key. Only a request that already has the right endpoint, model and effort gets the real one.
function guardTransport(models) {
    const transport = globalThis.fetch;
    const deny = reason => {
        violation = new Error(reason);
        void runtime?.session.abort();
        throw violation;
    };
    globalThis.fetch = async (input, init) => {
        if (violation) throw violation;
        if (!key) deny("Pi API offline startup attempted a network request");
        const request = new Request(input instanceof Request ? input.clone() : input, init);
        if (request.url !== `${policy.catalog.base_url}/responses` || request.method !== "POST" ||
            request.headers.get("authorization") !== `Bearer ${setup.environment.OPENAI_API_KEY}`) {
            deny("Pi attempted a request outside the direct OpenAI Responses API profile");
        }
        const body = await request.clone().json().catch(() => deny("Pi submitted an invalid OpenAI Responses request"));
        if (!models.has(body?.model) || (setup.wire_effort && requestedEffort(body) !== setup.wire_effort) ||
            (body.service_tier !== undefined && body.service_tier !== "default")) {
            deny("Pi submitted an OpenAI Responses request outside the selected model and reasoning profile");
        }
        request.headers.set("authorization", `Bearer ${key}`);
        const response = await transport(request, { redirect: "error" }).catch(error => {
            throw Object.assign(new Error(redacted(error.message ?? error)), { name: redacted(error.name ?? "Error") });
        });
        if (response.ok) return response;
        // A provider error can echo the rejected key, and Pi would show and persist it.
        const headers = new Headers([...response.headers].map(([name, value]) => [name, redacted(value)]));
        headers.delete("content-length");
        headers.delete("content-encoding");
        return new Response(response.body && redacted(await response.text()),
            { status: response.status, statusText: redacted(response.statusText), headers });
    };
}

function delegation(pi, registerRequiredChildExtensions, registerSubagentCapabilityCeiling) {
    const registrations = [];
    let ready = false;
    guard(pi, { catalog: policy.catalog, lanes: setup.batch && policy.lanes }, () => {
        if (!ready) throw new Error("Native Pi API worker policy is not ready");
    });
    pi.on("session_start", (_event, ctx) => {
        const sessionId = ctx.sessionManager.getSessionId();
        registrations.push(registerRequiredChildExtensions({
            sessionId, requireForAllRunners: true,
            extensions: setup.child_extensions.map((path, index) => ({ id: `pi-codex-api-${index}`, path })),
        }));
        registrations.push(registerSubagentCapabilityCeiling({ sessionId, source: "pi-codex-api", ceiling: setup.ceiling }));
        for (const [name, definition] of Object.entries(setup.roles)) {
            const request = { version: 1, name, definition };
            pi.events.emit("pi-subagents:runtime-agent-register:v1", request);
            if (!request.result?.ok) throw request.result?.error ?? new Error(`Pi did not register ${name}`);
            registrations.push(request.result.registration);
        }
        ready = true;
        if (setup.status && ctx.hasUI) ctx.ui.setStatus("pi-api", setup.status);
    });
    pi.on("tool_call", ({ toolName, input }) => {
        if (toolName !== "subagent") return;
        const { agent, task, async: background = false, options, ...rest } = input ?? {};
        const scoped = options === undefined || (!setup.batch && JSON.stringify(options) === '{"agentScope":"user"}');
        if (!ready || !Object.hasOwn(setup.roles, agent) || typeof task !== "string" || !task.trim() || background !== false || !scoped || Object.keys(rest).length) {
            return { block: true, reason: setup.refusal };
        }
    });
    pi.on("session_shutdown", () => {
        ready = false;
        for (const registration of registrations.reverse()) registration.dispose();
    });
}

function inside(root, entry) {
    const found = resolve(root, String(entry));
    if (!entry || !found.startsWith(root + "/")) throw new Error("Invalid Pi runtime package entry");
    return found;
}

async function load(path) {
    const url = pathToFileURL(path).href;
    if (!path.endsWith(".ts")) return import(url);
    const { tsImport } = await import(pathToFileURL(join(setup.runtime, "node_modules/tsx/dist/esm/api/index.mjs")).href);
    return tsImport(url, import.meta.url);
}

async function run() {
    key = readCredential();
    process.umask(0o077);
    Object.assign(process.env, setup.environment, { PI_CODEX_API_POLICY: JSON.stringify(policy) });
    const pi = join(setup.runtime, "node_modules/@earendil-works/pi-coding-agent/dist");
    const subagents = join(setup.runtime, "node_modules/pi-subagents");
    // Pi keeps the fetch it finds when its dispatcher loads and can put it back later, so the guard goes around it afterwards.
    (await load(join(pi, "core/http-dispatcher.js"))).configureHttpDispatcher();
    const models = new Set(setup.batch ? [parent.model] : []);
    guardTransport(models);
    const sdk = await load(join(pi, "index.js"));
    const { createSessionManager } = await load(join(pi, "main.js"));
    const manifest = JSON.parse(readFileSync(join(subagents, "package.json"), "utf8"));
    const { registerRequiredChildExtensions } = await load(inside(subagents, manifest.exports["./required-child-extensions"]));
    const { registerSubagentCapabilityCeiling } = await load(inside(subagents, manifest.exports["./capability-ceiling"]));
    const noWrite = async () => { throw new Error("Use vault set CODEX_API_KEY for this API profile; /login is disabled"); };
    const credentials = { read: async () => undefined, list: async () => [], modify: noWrite, delete: noWrite };
    let extensionError;

    async function createRuntime({ cwd, agentDir, sessionManager, sessionStartEvent }) {
        const settingsManager = sdk.SettingsManager.create(cwd, agentDir, { projectTrusted: false });
        const modelRuntime = await sdk.ModelRuntime.create({ credentials, modelsPath: null, allowModelNetwork: false });
        const stock = modelRuntime.getProvider(policy.catalog.provider);
        const selected = stock.getModels().find(model => model.id === parent.model);
        const allowed = laneCatalog(stock.getModels(), { catalog: policy.catalog, lanes: [] });
        if (parent.model && !allowed.includes(selected)) {
            throw new Error(`Pi did not select the direct OpenAI model '${parent.model}'; list the allowed models with pi-codex-api-interactive --list-models (Astra is prohibited)`);
        }
        laneCatalog(allowed, policy);
        if (setup.batch && !selected.reasoning) throw new Error(`${parent.model} is not a reasoning model; batch jobs need one`);
        if (!setup.batch) for (const model of allowed) models.add(model.id);
        const provider = { ...stock, auth: { apiKey: { ...stock.auth.apiKey, login: noWrite } },
            getModels: () => allowed, getAllModels: () => allowed, refreshModels: undefined };
        // Pi 1.10.0 has no option for a subset of a provider's models.
        modelRuntime.defaultBuiltins.clear();
        modelRuntime.registerNativeProvider(provider);
        await modelRuntime.refresh({ allowNetwork: false });
        if (modelRuntime.getModels().some(model => !allowed.includes(model))) throw new Error("Pi failed to restrict its API model catalog");
        const services = await sdk.createAgentSessionServices({
            cwd, agentDir, modelRuntime, settingsManager,
            resourceLoaderOptions: {
                noExtensions: true, noPromptTemplates: true, appendSystemPrompt: [setup.system],
                additionalExtensionPaths: [inside(subagents, manifest.pi.extensions[0]), ...setup.extensions, ...setup.parent_extensions],
                extensionFactories: [
                    // Parent scripts get no models global, so script code can run no classifier or image model.
                    ...(setup.tools.includes("codemode") ? [sdk.createCodemodeExtension({ models: false })] : []),
                    extension => {
                        extension.registerProvider(provider);
                        delegation(extension, registerRequiredChildExtensions, registerSubagentCapabilityCeiling);
                    },
                ],
            },
        });
        const errors = services.resourceLoader.getExtensions().errors;
        if (errors.length) throw new Error(errors.map(({ path, error }) => `${path}: ${error}`).join("\n"));
        if (services.diagnostics.some(item => item.type === "error")) throw new Error("Pi API runtime services failed");
        const result = await sdk.createAgentSessionFromServices({
            services, sessionManager, sessionStartEvent, tools: setup.tools,
            model: selected && modelRuntime.getModel(policy.catalog.provider, parent.model), thinkingLevel: parent.thinking ?? undefined,
        });
        if (setup.batch && result.session.thinkingLevel !== parent.thinking) throw new Error(`${parent.model} does not support ${parent.thinking} reasoning`);
        return { ...result, services, diagnostics: services.diagnostics };
    }

    const options = setup.session;
    const sessionManager = await createSessionManager({ continue: options.continue_last, resume: options.resume, session: options.session,
        noSession: offline || options.no_session }, process.cwd(), setup.sessions,
        sdk.SettingsManager.create(process.cwd(), setup.profile, { projectTrusted: false }));
    if (options.name && !offline) sessionManager.appendSessionInfo(options.name);
    runtime = await sdk.createAgentSessionRuntime(createRuntime, { cwd: sessionManager.getCwd(), agentDir: setup.profile, sessionManager });
    const { session } = runtime;
    if (setup.batch || offline) session.extensionRunner.onError(error => {
        extensionError ??= new Error(`${error.extensionPath} (${error.event}): ${error.error}`);
    });
    if (offline) {
        try {
            await session.bindExtensions({ mode: "print" });
            const active = session.getActiveToolNames();
            const missing = [...setup.tools.filter(name => !active.includes(name)), ...setup.commands.filter(name => !session.extensionRunner.getCommand(name))];
            if (missing.length) throw new Error(`Pi did not activate ${missing.join(", ")}`);
            if (extensionError ?? violation) throw extensionError ?? violation;
            if (checkOnly) emit({ type: "pi_api.ready", provider: session.model.provider, model: session.model.id, effort: session.thinkingLevel });
            else for (const model of await runtime.services.modelRuntime.getAvailable()) console.log(`${model.provider}/${model.id}`);
        } finally { await runtime.dispose(); }
        return;
    }
    sdk.initTheme(runtime.services.settingsManager.getTheme(), !setup.print);
    for (const signal of ["SIGTERM", "SIGHUP"]) process.prependListener(signal, () => { interrupted ??= signal; });
    if (setup.batch) return runBatch(sdk, session, () => extensionError);
    if (setup.print) {
        process.exitCode = await sdk.runPrintMode(runtime, { mode: "text", initialMessage: setup.prompt });
        if (violation) throw violation;
        return;
    }
    const interactive = new sdk.InteractiveMode(runtime, {
        initialMessage: setup.prompt || undefined, startupDiagnostics: runtime.takeUnreportedDiagnostics(),
        tuiMode: setup.fullscreen ? "fullscreen" : undefined,
    });
    try { await interactive.run(); }
    finally {
        try { interactive.stop(); }
        finally { await runtime.dispose(); }
    }
}

async function runBatch(sdk, session, extensionError) {
    const prompt = session.prompt.bind(session);
    session.prompt = async (text, options) => {
        if (extensionError()) throw extensionError();
        return prompt(text, { ...options, expandPromptTemplates: text.startsWith("/skill:") });
    };
    let settled;
    session.subscribe(event => { if (event.type === "agent_settled") settled = event; });
    const status = await sdk.runPrintMode(runtime, { mode: "json", initialMessage: setup.prompt });
    if (interrupted) return;
    const last = session.messages.findLast(message => message.role === "assistant");
    const failure = violation ?? extensionError() ?? (status || settled?.aborted !== false || last?.stopReason !== "stop"
        ? new Error(last?.errorMessage || "Pi did not finish a successful assistant turn") : undefined);
    const { tokens: { input, output, cacheRead, cacheWrite }, cost } = session.getSessionStats();
    if (failure) emit({ type: "pi_api.error", message: failure.message });
    emit({ type: "pi_api.result", success: !failure, usage: { input, output, cacheRead, cacheWrite }, cost: input + output + cacheRead + cacheWrite ? cost : null });
    if (failure) process.exitCode = 1;
}

try { await run(); }
catch (error) {
    if (setup.batch) {
        emit({ type: "pi_api.error", message: error.message });
        if (!checkOnly) emit({ type: "pi_api.result", success: false, usage: null, cost: null });
    } else console.error(`pi-codex-api-interactive: ${redacted(error.message)}`);
    process.exitCode = 1;
}
