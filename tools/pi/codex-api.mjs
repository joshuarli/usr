import { closeSync, existsSync, fstatSync, mkdirSync, readFileSync, readSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { once } from "node:events";
import guardModel, { assertDirectModel, assertSelection, credentialPlaceholder, effort, guardResponses, modelId, provider } from "./codex-api-guard.mjs";

const [runtime, agentDir, mode, ...extra] = process.argv.slice(2);
const checkOnly = mode === "--check";
const roleName = "pi-codex-api-worker";
const codingTools = ["read", "bash", "edit", "write", "grep", "find", "ls"];
const guardPath = fileURLToPath(new URL("./codex-api-guard.mjs", import.meta.url));
const repo = fileURLToPath(new URL("../../", import.meta.url));
const codingGuards = ["git-execution-guard.js", "disk-pressure.js"].map(name =>
    join(repo, "dotfiles/base/.pi/agent/extensions", name));
const emptyUsage = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
let usage = emptyUsage;
let cost = null;
let key;
let interrupted;

function emit(event) {
    const line = JSON.stringify(event);
    process.stdout.write((key ? line.replaceAll(key, "[redacted]") : line) + "\n");
}

function writeOwnedJson(path, value) {
    const content = JSON.stringify(value) + "\n";
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    try {
        writeFileSync(path, content, { flag: "wx", mode: 0o600 });
    } catch (error) {
        if (error.code !== "EEXIST" || readFileSync(path, "utf8") !== content) throw error;
    }
}

function prepareProfile() {
    for (const filename of ["auth.json", "models.json", "models-store.json", "mcp.json"]) {
        if (existsSync(join(agentDir, filename))) throw new Error("The Pi API profile contains unexpected configuration");
    }
    writeOwnedJson(join(agentDir, "settings.json"), {
        defaultProvider: provider,
        defaultModel: modelId,
        defaultThinkingLevel: effort,
        cacheWarming: "off",
        packages: [],
        subagents: {
            disableBuiltins: true,
            defaultProvider: provider,
            defaultModel: modelId,
            defaultThinking: effort,
            maxThinking: effort,
            defaultExtensions: [],
            agentExcludeDirs: ["~/.agents"],
            modelScope: { enforce: true, strict: true, allow: [`${provider}/${modelId}`] },
        },
    });
    writeOwnedJson(join(agentDir, "extensions/subagent/config.json"), {
        toolActivation: "eager",
        enableSlashCommands: false,
        asyncByDefault: false,
        maxSubagentDepth: 1,
        programStatus: false,
        scheduledRuns: { enabled: false },
        disabledFeatures: [
            "agent-management", "watchdog", "panes", "missions",
            "external-machines", "extension-bindings", "workflow-scripts",
        ],
    });
}

function packageEntry(root, entry) {
    if (typeof entry !== "string" || !resolve(root, entry).startsWith(root + "/")) {
        throw new Error("Invalid Pi runtime package entry");
    }
    return resolve(root, entry);
}

function parentGuard(registerRequiredChildExtensions, registerSubagentCapabilityCeiling, state) {
    return pi => {
        guardModel(pi);
        const registrations = [];
        pi.on("session_start", (_event, ctx) => {
            assertSelection(ctx);
            const sessionId = ctx.sessionManager.getSessionId();
            registrations.push(registerRequiredChildExtensions({
                sessionId,
                extensions: [guardPath, ...codingGuards].map((path, index) => ({ id: `pi-codex-api-${index}`, path })),
                requireForAllRunners: true,
            }));
            registrations.push(registerSubagentCapabilityCeiling({
                sessionId,
                source: "pi-codex-api",
                ceiling: { allowedAgents: [roleName], allowedTools: codingTools },
            }));

            const request = {
                version: 1,
                name: roleName,
                definition: {
                    description: "Local GPT-6.2 Sol worker for a focused delegated coding task",
                    systemPrompt: "Complete the assigned task in the current project and report your findings or edits.",
                    model: `${provider}/${modelId}`,
                    thinking: effort,
                    runner: { type: "pi" },
                    tools: codingTools,
                    extensions: [],
                    defaultContext: "fresh",
                    defaultAsync: false,
                    defaultTimeoutMs: 14_400_000,
                    inheritProjectContext: true,
                },
            };
            pi.events.emit("pi-subagents:runtime-agent-register:v1", request);
            if (!request.result?.ok) {
                throw request.result?.error ?? new Error("Pi did not register the API worker");
            }
            registrations.push(request.result.registration);
            state.ready = true;
        });
        pi.on("tool_call", event => {
            if (event.toolName !== "subagent") return;
            const input = event.input;
            if (!state.ready || input?.agent !== roleName ||
                typeof input.task !== "string" || !input.task.trim() ||
                (input.async !== undefined && input.async !== false) ||
                Object.keys(input).some(name => !["agent", "task", "async"].includes(name))) {
                return { block: true, reason: `Use ${roleName} with a task and optional async:false. Model and launch overrides are disabled.` };
            }
        });
        pi.on("session_shutdown", () => {
            state.ready = false;
            for (const registration of registrations.reverse()) registration.dispose();
        });
    };
}

function readCredential() {
    const descriptor = process.env.PI_CODEX_API_KEY_FD;
    delete process.env.PI_CODEX_API_KEY_FD;
    if (checkOnly) return;

    const fd = Number(descriptor);
    if (!/^\d+$/.test(descriptor ?? "") || !Number.isSafeInteger(fd) || fd < 3 || fd > 0x7fffffff) {
        throw new Error("Pi API job requires a vault credential pipe");
    }
    const pipe = fstatSync(fd);
    const buffer = Buffer.alloc(4097);
    try {
        if (!pipe.isFIFO() && !pipe.isSocket()) throw new Error("Pi API job requires an anonymous vault credential pipe");
        let length = 0;
        while (length < buffer.length) {
            const count = readSync(fd, buffer, length, buffer.length - length, null);
            if (count === 0) break;
            length += count;
        }
        const value = buffer.toString("utf8", 0, length);
        if (length === buffer.length || !/^sk-[A-Za-z0-9_-]+$/.test(value) || value === credentialPlaceholder) {
            throw new Error("The vault value must be an OpenAI API key");
        }
        return value;
    } finally {
        buffer.fill(0);
        closeSync(fd);
    }
}

async function readPrompt() {
    const chunks = [];
    for await (const chunk of process.stdin) chunks.push(chunk);
    const input = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    if (typeof input?.prompt !== "string" || !input.prompt.trim()) throw new Error("No prompt entered");
    return input.prompt;
}

function collectUsage(session) {
    // The bundled subagent tool attaches its reported usage to the tool result. Pi's native
    // statistics include those tool results along with parent responses and compactions.
    const { tokens, cost: estimatedCost } = session.getSessionStats();
    usage = Object.fromEntries(Object.keys(emptyUsage).map(name => [name, tokens[name]]));
    if (Object.values(usage).some(Boolean)) cost = estimatedCost;
}

async function run() {
    if (!runtime?.startsWith("/") || !agentDir?.startsWith("/") || extra.length || (mode && !checkOnly)) {
        throw new Error("usage: codex-api.mjs RUNTIME_DIR AGENT_DIR [--check]");
    }
    key = readCredential();
    const importFile = async path => {
        const url = pathToFileURL(path).href;
        if (!path.endsWith(".ts")) return import(url);
        // The full runtime ships app extensions as TypeScript. The headless runtime's
        // precompiled .js entries need no loader.
        const loader = pathToFileURL(join(runtime, "node_modules/tsx/dist/esm/api/index.mjs")).href;
        const { tsImport } = await import(loader);
        return tsImport(url, import.meta.url);
    };
    const piRoot = join(runtime, "node_modules/@earendil-works/pi-coding-agent");
    const subagents = join(runtime, "node_modules/pi-subagents");
    const manifest = JSON.parse(readFileSync(join(subagents, "package.json"), "utf8"));

    Object.assign(process.env, {
        PI_CODING_AGENT_DIR: agentDir,
        PI_CODING_AGENT_SESSION_DIR: join(agentDir, "sessions"),
        PI_SUBAGENTS_PI_CODING_AGENT_PACKAGE_ROOT: piRoot,
        PI_SUBAGENTS_TEMP_ROOT: join(agentDir, "tmp"),
        PI_OFFLINE: "1",
        PI_SKIP_VERSION_CHECK: "1",
        OPENAI_API_KEY: credentialPlaceholder,
    });
    process.umask(0o077);
    prepareProfile();
    let activeSession;
    const assertTransport = guardResponses(key, checkOnly, () => { void activeSession?.abort(); });
    const prompt = checkOnly ? undefined : await readPrompt();

    const { DefaultResourceLoader, ModelRuntime, SessionManager, SettingsManager, createAgentSession } =
        await importFile(join(piRoot, "dist/index.js"));
    const [{ registerRequiredChildExtensions }, { registerSubagentCapabilityCeiling }, { toJsonEvent }] = await Promise.all([
        importFile(packageEntry(subagents, manifest.exports?.["./required-child-extensions"])),
        importFile(packageEntry(subagents, manifest.exports?.["./capability-ceiling"])),
        importFile(join(piRoot, "dist/modes/json-event.js")),
    ]);
    const cwd = process.cwd();
    const settingsManager = SettingsManager.create(cwd, agentDir, { projectTrusted: false });
    const denyCredentialWrite = async () => { throw new Error("The Pi API profile cannot store credentials"); };
    const credentials = { read: async () => undefined, list: async () => [], modify: denyCredentialWrite, delete: denyCredentialWrite };
    const modelRuntime = await ModelRuntime.create({ credentials, modelsPath: null, allowModelNetwork: false });
    const model = modelRuntime.getModel(provider, modelId);
    assertDirectModel(model);
    const state = { ready: false };
    const resourceLoader = new DefaultResourceLoader({
        cwd,
        agentDir,
        settingsManager,
        noExtensions: true,
        noPromptTemplates: true,
        appendSystemPrompt: [`For a focused delegated coding task, call subagent with agent "${roleName}" and a task. The worker runs in the foreground.`],
        additionalExtensionPaths: [packageEntry(subagents, manifest.pi?.extensions?.[0]), ...codingGuards],
        extensionFactories: [parentGuard(registerRequiredChildExtensions, registerSubagentCapabilityCeiling, state)],
    });
    await resourceLoader.reload();
    const extensionErrors = resourceLoader.getExtensions().errors;
    if (extensionErrors.length) {
        throw new Error(extensionErrors.map(({ path, error }) => `${path}: ${error}`).join("\n"));
    }
    const { session } = await createAgentSession({
        cwd, agentDir, modelRuntime, model, settingsManager, resourceLoader,
        sessionManager: SessionManager.create(cwd, join(agentDir, "sessions")),
        thinkingLevel: effort,
        tools: [...codingTools, "subagent"],
    });
    activeSession = session;

    let settled;
    let extensionError;
    const unsubscribe = session.subscribe(event => {
        if (event.type === "agent_settled") settled = event;
        if (!checkOnly) emit(toJsonEvent(event));
    });
    const unsubscribeBackpressure = session.agent.subscribe(async () => {
        if (process.stdout.writableNeedDrain) await once(process.stdout, "drain");
    });
    const interrupt = signal => {
        interrupted ??= signal;
        void session.abort();
    };
    const signals = ["SIGTERM", "SIGHUP", "SIGINT", "SIGQUIT"];
    for (const signal of signals) process.on(signal, interrupt);
    let failure;
    try {
        await session.bindExtensions({
            mode: "print",
            onError: error => {
                extensionError ??= new Error(`${error.extensionPath} (${error.event}): ${error.error}`);
            },
        });
        assertTransport();
        if (extensionError) throw extensionError;
        if (!state.ready || !session.getActiveToolNames().includes("subagent")) {
            throw new Error("Pi did not activate the native API worker and its guards");
        }
        if (interrupted) throw new Error("Pi API job interrupted");
        if (!checkOnly) {
            await session.prompt(prompt, { expandPromptTemplates: prompt.startsWith("/skill:") });
            await session.waitForIdle();
            assertTransport();
            if (extensionError) throw extensionError;
            const terminal = session.messages.findLast(message => message.role === "assistant");
            if (settled?.aborted !== false || terminal?.stopReason !== "stop") {
                throw new Error(terminal?.errorMessage || "Pi did not finish a successful assistant turn");
            }
        }
    } catch (error) {
        failure = error;
    }
    try {
        await session.abort();
        await session.extensionRunner.emit({ type: "session_shutdown", reason: "quit" });
        await modelRuntime.settleCredentialWrites();
        if (!checkOnly) collectUsage(session);
        assertTransport();
        if (extensionError) throw extensionError;
    } catch (error) {
        if (!failure) failure = error;
        else if (failure !== error) failure = new AggregateError([failure, error], `${failure.message}\nWhile closing the Pi session: ${error.message}`);
    } finally {
        unsubscribe();
        unsubscribeBackpressure();
        session.dispose();
        for (const signal of signals) process.removeListener(signal, interrupt);
    }
    if (failure) throw failure;
}

try {
    await run();
    if (interrupted) throw new Error("Pi API job interrupted");
    if (checkOnly) emit({ type: "pi_api.ready", model: modelId, provider, effort });
    else emit({ type: "pi_api.result", success: true, usage, cost });
} catch (error) {
    if (interrupted) {
        process.stderr.write("Pi API job interrupted\n");
        process.removeAllListeners(interrupted);
        process.kill(process.pid, interrupted);
    } else {
        emit({ type: "pi_api.error", message: error instanceof Error ? error.message : String(error) });
        if (!checkOnly) emit({ type: "pi_api.result", success: false, usage, cost });
        process.exitCode = 1;
    }
}
