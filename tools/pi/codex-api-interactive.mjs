import { existsSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { allowedModel, credentialPlaceholder, effort, modelId, provider, readCredential } from "./codex-api-guard.mjs";
import { assertLaneCatalog, assertParent, childModelScope, codemodeEnabled, codingTools, guardInteractiveResponses, policyExtension, roles, useCodemode } from "./codex-api-interactive-guard.mjs";

delete process.env.OSC7577_TOKEN;
const [runtimeDir, agentDir, sessionDir, optionsJson, mode, ...extra] = process.argv.slice(2);
const checkOnly = mode === "--check";
const repo = fileURLToPath(new URL("../../", import.meta.url));
const childGuard = fileURLToPath(new URL("./codex-api-interactive-child-guard.mjs", import.meta.url));
const extensionRoot = join(repo, "dotfiles/base/.pi/agent/extensions");
const codingGuards = ["git-execution-guard.js", "disk-pressure.js"].map(name => join(extensionRoot, name));
const goalExtension = join(extensionRoot, "pi-goal/index.ts");
let key;
let interrupted;
// Pi restores the terminal for TERM/HUP. Treat QUIT the same way, including
// signals delivered to the whole foreground process group.
for (const signal of ["SIGINT", "SIGQUIT"]) process.on(signal, () => {
    interrupted ??= signal;
    process.kill(process.pid, "SIGTERM");
});
process.on("exit", () => {
    if (interrupted) {
        process.removeAllListeners(interrupted);
        process.kill(process.pid, interrupted);
    }
});

function ownedJson(path, value) {
    const text = JSON.stringify(value) + "\n";
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    try { writeFileSync(path, text, { flag: "wx", mode: 0o600 }); }
    catch (error) {
        if (error.code !== "EEXIST" || readFileSync(path, "utf8") !== text) throw error;
    }
}

function prepareProfile(options) {
    for (const filename of ["auth.json", "models.json", "models-store.json", "mcp.json"]) {
        if (existsSync(join(agentDir, filename))) throw new Error("The Pi API profile contains unexpected configuration");
    }
    ownedJson(join(agentDir, "settings.json"), {
        defaultProvider: provider, defaultModel: options.model ?? modelId,
        defaultThinkingLevel: options.thinking ?? effort,
        theme: "dark", quietStartup: true, lastChangelogVersion: "1.10.0",
        cacheWarming: "off", packages: [], skills: ["~/.agents/skills"],
        subagents: {
            disableBuiltins: true, defaultProvider: provider, defaultModel: roles["pi-codex-api-scout"].model,
            defaultThinking: effort, maxThinking: "high", defaultExtensions: [],
            agentExcludeDirs: ["~/.agents"],
            modelScope: childModelScope(),
        },
    });
    ownedJson(join(agentDir, "extensions/subagent/config.json"), {
        toolActivation: "eager", enableSlashCommands: false, asyncByDefault: false,
        maxSubagentDepth: 1, programStatus: false, scheduledRuns: { enabled: false },
        disabledFeatures: ["agent-management", "watchdog", "panes", "missions",
            "external-machines", "extension-bindings", "workflow-scripts"],
    });
}

function packageEntry(root, entry) {
    if (typeof entry !== "string" || !resolve(root, entry).startsWith(root + "/")) {
        throw new Error("Invalid Pi runtime package entry");
    }
    return resolve(root, entry);
}

async function run() {
    if (![runtimeDir, agentDir, sessionDir].every(path => path?.startsWith("/")) || extra.length || (mode && !checkOnly)) {
        throw new Error("usage: codex-api-interactive.mjs RUNTIME_DIR AGENT_DIR SESSION_DIR OPTIONS_JSON [--check]");
    }
    const options = JSON.parse(optionsJson);
    if (!options || typeof options !== "object" || Array.isArray(options)) throw new Error("Invalid Pi API options");
    key = readCredential(checkOnly || options.listModels);
    process.umask(0o077);
    const piRoot = join(runtimeDir, "node_modules/@earendil-works/pi-coding-agent");
    const subagents = join(runtimeDir, "node_modules/pi-subagents");
    Object.assign(process.env, {
        PI_CODING_AGENT_DIR: agentDir, PI_CODING_AGENT_SESSION_DIR: sessionDir,
        PI_SUBAGENTS_PI_CODING_AGENT_PACKAGE_ROOT: piRoot,
        PI_SUBAGENTS_TEMP_ROOT: join(agentDir, "tmp"),
        PI_OFFLINE: "1", PI_PROGRAM_STATUS: "1", PI_SKIP_VERSION_CHECK: "1", OPENAI_API_KEY: credentialPlaceholder,
    });
    prepareProfile(options);
    const importFile = async path => {
        const url = pathToFileURL(path).href;
        if (!path.endsWith(".ts")) return import(url);
        const { tsImport } = await import(pathToFileURL(join(runtimeDir, "node_modules/tsx/dist/esm/api/index.mjs")).href);
        return tsImport(url, import.meta.url);
    };
    // Pi records the current fetch on dispatcher import and may replace that
    // baseline at TUI startup. Initialize its transport before wrapping it so
    // startup, session changes and /settings preserve our credential guard.
    const { configureHttpDispatcher } = await importFile(join(piRoot, "dist/core/http-dispatcher.js"));
    configureHttpDispatcher();
    const allowedIds = new Set();
    let activeRuntime;
    const assertTransport = guardInteractiveResponses(key, allowedIds, checkOnly, () => { void activeRuntime?.session.abort(); });
    const sdk = await importFile(join(piRoot, "dist/index.js"));
    const { createSessionManager } = await importFile(join(piRoot, "dist/main.js"));
    const manifest = JSON.parse(readFileSync(join(subagents, "package.json"), "utf8"));
    const [{ registerRequiredChildExtensions }, { registerSubagentCapabilityCeiling }] = await Promise.all([
        importFile(packageEntry(subagents, manifest.exports["./required-child-extensions"])),
        importFile(packageEntry(subagents, manifest.exports["./capability-ceiling"])),
    ]);
    const denyCredentialWrite = async () => { throw new Error("Use vault set CODEX_API_KEY for this API profile; /login is disabled"); };
    const credentials = { read: async () => undefined, list: async () => [], modify: denyCredentialWrite, delete: denyCredentialWrite };
    async function filteredRuntime() {
        const models = await sdk.ModelRuntime.create({ credentials, modelsPath: null, allowModelNetwork: false });
        const stock = models.getProvider(provider);
        const allowed = stock.getModels().filter(allowedModel);
        assertLaneCatalog(allowed);
        for (const model of allowed) allowedIds.add(model.id);
        const selected = options.model ?? modelId;
        if (!allowedIds.has(selected)) throw new Error(`Model '${selected}' is not allowed; use --list-models (Astra is prohibited)`);
        const filtered = { ...stock,
            auth: { apiKey: { ...stock.auth.apiKey, login: denyCredentialWrite } },
            getModels: () => allowed, getAllModels: () => allowed, refreshModels: undefined };
        // Pi 1.10.0 has no provider-subset constructor option. Prune its pinned built-in
        // collection before registration; preflight verifies the resulting public catalog.
        models.defaultBuiltins.clear();
        models.registerNativeProvider(filtered);
        await models.refresh({ allowNetwork: false });
        if (models.getModels().some(model => !allowedModel(model))) throw new Error("Pi failed to restrict its API model catalog");
        return { models, filtered };
    }
    const initialSettings = sdk.SettingsManager.create(process.cwd(), agentDir, { projectTrusted: false });
    if (options.session && (options.session.includes("/") || options.session.endsWith(".jsonl"))) {
        const sessionPath = realpathSync(resolve(options.session));
        if (!sessionPath.startsWith(realpathSync(sessionDir) + "/")) {
            throw new Error("--session paths must be inside this API profile's history; use /import to copy external history");
        }
        options.session = sessionPath;
    }
    const parsed = { continue: options.continue, resume: options.resume, session: options.session,
        noSession: checkOnly || options.listModels || options.noSession };
    const sessionManager = await createSessionManager(parsed, process.cwd(), sessionDir, initialSettings);
    if (options.name && !checkOnly) sessionManager.appendSessionInfo(options.name);
    const createRuntime = async ({ cwd, agentDir: profile, sessionManager: sessions, sessionStartEvent }) => {
        const settingsManager = sdk.SettingsManager.create(cwd, profile, { projectTrusted: false });
        const { models, filtered } = await filteredRuntime();
        const state = { ready: false };
        const services = await sdk.createAgentSessionServices({
            cwd, agentDir: profile, modelRuntime: models, settingsManager,
            resourceLoaderOptions: {
                noExtensions: true, noPromptTemplates: true,
                additionalExtensionPaths: [packageEntry(subagents, manifest.pi.extensions[0]), ...codingGuards,
                    ...(!options.print ? [goalExtension] : [])],
                // Parent scripts get no models global, so script code can run no classifier or image model.
                extensionFactories: [...(codemodeEnabled ? [sdk.createCodemodeExtension({ models: false })] : []), policyExtension({ stockProvider: filtered,
                    registerRequiredChildExtensions, registerSubagentCapabilityCeiling,
                    childExtensions: [childGuard, ...codingGuards], state })],
                appendSystemPrompt: [`Use native subagent with one of ${Object.entries(roles).map(([name, role]) => `${name} (${role.model}/${role.thinking})`).join(", ")} and task. This profile spends API credits: choose the cheapest capable lane, scout for read-only discovery, mechanic for mechanical edits, worker for substantive implementation, expert only for difficult judgment. Prefer doing trivial tasks directly to spawning a child. Do not automatically escalate or substitute a more expensive model on failure; report the failed lane and wait for explicit approval before escalating. No god tier. Delegate in the foreground without model, runner, or background overrides. Scout is read-only; other roles can edit. No further delegation.`],
            },
        });
        const errors = services.resourceLoader.getExtensions().errors;
        if (errors.length) throw new Error(errors.map(({ path, error }) => `${path}: ${error}`).join("\n"));
        if (services.diagnostics.some(item => item.type === "error")) throw new Error("Pi API runtime services failed");
        const result = await sdk.createAgentSessionFromServices({
            services, sessionManager: sessions, sessionStartEvent,
            model: options.model ? models.getModel(provider, options.model) : undefined,
            thinkingLevel: options.thinking ?? undefined, tools: [...codingTools, "subagent", ...(codemodeEnabled ? ["codemode"] : [])],
        });
        assertParent({ model: result.session.model, isProjectTrusted: () => settingsManager.isProjectTrusted() });
        return { ...result, services, diagnostics: services.diagnostics };
    };
    activeRuntime = await sdk.createAgentSessionRuntime(createRuntime, {
        cwd: sessionManager.getCwd(), agentDir, sessionManager,
    });
    if (checkOnly || options.listModels) {
        let extensionError;
        try {
            await activeRuntime.session.bindExtensions({ mode: "print", onError: error => { extensionError = error; } });
            if (extensionError) throw new Error(`Pi API extension failed: ${extensionError.error}`);
            if (!activeRuntime.session.getActiveToolNames().includes("subagent")) throw new Error("Native Pi subagent tool is unavailable");
            if (activeRuntime.session.getActiveToolNames().includes("codemode") !==
                useCodemode(activeRuntime.session.model.id, activeRuntime.session.thinkingLevel)) {
                throw new Error("Pi Code Mode tool exposure does not match policy");
            }
            if (!options.print && !activeRuntime.session.extensionRunner.getCommand("goal")) throw new Error("Pi /goal command is unavailable");
            assertTransport();
            if (checkOnly) console.log(JSON.stringify({ type: "pi_api.ready" }));
            else for (const model of await activeRuntime.services.modelRuntime.getAvailable()) console.log(`${model.provider}/${model.id}`);
        } finally { await activeRuntime.dispose(); }
        return;
    }
    sdk.initTheme(activeRuntime.services.settingsManager.getTheme(), !options.print);
    for (const signal of ["SIGTERM", "SIGHUP"]) process.prependListener(signal, () => { interrupted ??= signal; });
    if (options.print) {
        process.exitCode = await sdk.runPrintMode(activeRuntime, { mode: "text", initialMessage: options.prompt });
        assertTransport();
    } else {
        const interactive = new sdk.InteractiveMode(activeRuntime, {
            initialMessage: options.prompt || undefined,
            startupDiagnostics: activeRuntime.takeUnreportedDiagnostics(),
            tuiMode: options.fullscreen ? "fullscreen" : undefined,
        });
        try { await interactive.run(); }
        finally {
            try { interactive.stop(); }
            finally { await activeRuntime.dispose(); }
        }
    }
}

try { await run(); }
catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(`pi-codex-api-interactive: ${key ? message.replaceAll(key, "[redacted]") : message}`);
    process.exitCode = 1;
}
