// Holds one Pi SDK session for an XSH parent: sdk-host.mjs RUNTIME_DIRECTORY. sdk_host.xsh is its client.
// Protocol 1, one JSON value per line. stdin: {id, op, ...}, and op quit ends it. stdout: {ready}, then {id, result, ms} or {id, error}, and {event, ...} for what the session does.
import { createInterface } from 'node:readline';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const PROTOCOL = 1;
const root = join(process.argv[2], 'node_modules/@earendil-works/pi-coding-agent');
const load = path => import(pathToFileURL(join(root, path)).href);
const loadSibling = path => import(pathToFileURL(join(process.argv[2], 'node_modules', path)).href);
const say = value => process.stdout.write(JSON.stringify(value) + '\n');
const diagnostics = [];
const writeError = console.error;
console.log = console.info = console.debug = writeError;
console.error = (...parts) => { diagnostics.push(parts.map(part => String(part)).join(' ')); writeError(...parts); };
console.warn = (...parts) => { diagnostics.push(parts.map(part => String(part)).join(' ')); writeError(...parts); };

const sdk = await load('dist/index.js');
let session;
let models;
let events;
let museHost;
let museBridge;

const observe = block => pi => {
    events = pi.events;
    pi.on('tool_call', ({ toolName, toolCallId, parentToolCallId, input }) => {
        say({ event: 'tool_call', name: toolName, call: toolCallId, parent: parentToolCallId ?? null });
        const text = JSON.stringify(input ?? {});
        const rule = block.find(({ tool, contains }) => (!tool || tool === toolName) && (!contains || text.includes(contains)));
        if (rule) return { block: true, reason: rule.reason };
    });
    pi.on('tool_result', ({ toolName, toolCallId, parentToolCallId, isError }) => {
        say({ event: 'tool_result', name: toolName, call: toolCallId, parent: parentToolCallId ?? null, isError: isError === true });
    });
};

async function builtins(names) {
    const found = [];
    for (const name of names) {
        if (name === 'codemode') found.push(sdk.createCodemodeExtension());
        else if (name === 'mcp') found.push(sdk.createMcpExtension());
        else found.push((await load('dist/extensions/index.js')).builtInExtensions.find(extension => 'builtin:' + extension.name === name));
        if (!found.at(-1)) throw new Error('the runtime has no extension ' + name);
    }
    return found;
}

const model = ([provider, id]) => {
    const found = models.getModel(provider, id);
    if (!found) throw new Error('the runtime has no model ' + provider + '/' + id);
    return found;
};

const ops = {
    async open({ cwd, agentDir, credentialDir = agentDir, runtimeKey, settings, selected, thinkingLevel, tools, noTools, extensions = [], builtin = [], block = [], sessionDir, observe: watch = true }) {
        if (session) throw new Error('a session is open');
        models = await sdk.ModelRuntime.create({ authPath: join(credentialDir, 'auth.json'), modelsPath: join(credentialDir, 'models.json'),
            modelsStorePath: join(credentialDir, 'models-store.json') });
        if (runtimeKey) await models.setRuntimeApiKey(selected[0], runtimeKey);
        const settingsManager = settings ? sdk.SettingsManager.inMemory(settings) : sdk.SettingsManager.create(cwd, agentDir, { projectTrusted: false });
        const resourceLoader = new sdk.DefaultResourceLoader({ cwd, agentDir, settingsManager, noExtensions: true, noSkills: true, noPromptTemplates: true,
            noThemes: true, noContextFiles: true, additionalExtensionPaths: extensions,
            extensionFactories: [...await builtins(builtin), ...(watch ? [observe(block)] : [])] });
        await resourceLoader.reload();
        const loaded = resourceLoader.getExtensions();
        if (loaded.errors.length) throw new Error('extension load errors: ' + loaded.errors.map(({ path, error }) => path + ': ' + error).join('; '));
        ({ session } = await sdk.createAgentSession({ cwd, agentDir, modelRuntime: models, model: selected && model(selected), thinkingLevel, settingsManager,
            resourceLoader, tools, noTools, sessionManager: sessionDir ? sdk.SessionManager.create(cwd, sessionDir) : sdk.SessionManager.inMemory(cwd) }));
        session.subscribe(({ type, message }) => {
            if (type === 'message_end') say({ event: 'message', message });
        });
        await session.bindExtensions({});
        return { extensions: loaded.extensions.length, active: session.getActiveToolNames() };
    },
    prompt: ({ text, options }) => session.prompt(text, options),
    custom: ({ message, options }) => session.sendCustomMessage(message, options),
    abort: () => session.abort(),
    select: ({ selected }) => session.setModel(model(selected)),
    tools: () => session.getAllTools().map(({ name, exposure }) => ({ name, exposure: exposure ?? null })),
    models: ({ provider }) => ({ ids: models.getAllModels(provider).map(({ id }) => id), auth: models.hasConfiguredAuth(provider) }),
    listen: ({ channel }) => { events.on(channel, data => say({ event: 'channel', channel, data })); },
    emit: ({ channel, data }) => { events.emit(channel, data); },
    diagnostics: () => diagnostics,
    async protocol({ module: modulePath, factory, provider, api = null, baseUrl = null, context, options }) {
        const ai = await loadSibling('@earendil-works/pi-ai/dist/index.js');
        const providers = await loadSibling(modulePath);
        const collection = ai.createModels();
        collection.setProvider(providers[factory]());
        const candidates = collection.getModels(provider);
        const found = api ? candidates.find(entry => entry.api === api) : candidates[0];
        if (!found) throw new Error('the runtime has no ' + provider + (api ? ' protocol ' + api : ' model'));
        const model = baseUrl ? { ...found, baseUrl } : found;
        const result = await collection.completeSimple(model, context, options);
        return { stopReason: result.stopReason ?? null, content: result.content ?? [], errorMessage: result.errorMessage ?? null };
    },
    async call_failure({ module: modulePath, name, args = [] }) {
        const loaded = await loadSibling(modulePath);
        try {
            const result = loaded[name](...args);
            if (result && typeof result.then === 'function') void result.catch(() => {});
            return { threw: false, message: null, stack: null };
        } catch (error) {
            return { threw: true, message: String(error?.message ?? error), stack: String(error?.stack ?? '') };
        }
    },
    async muse_open({ hostModule, bridgeModule, spec, options }) {
        if (museHost || museBridge) throw new Error('a Muse host is open');
        const [{ MuseHost }, { McpBridge }] = await Promise.all([import(pathToFileURL(hostModule).href), import(pathToFileURL(bridgeModule).href)]);
        const bridge = new McpBridge();
        try {
            museHost = await MuseHost.open(spec, { museBin: options.museBin, contributorMode: options.contributorMode, bridge,
                baseDir: options.baseDir, userConfigDir: options.userConfigDir, skillsOff: async () => ({}),
                env: { ...process.env, ...options.env } });
        } catch (error) {
            bridge.close();
            throw error;
        }
        museBridge = bridge;
        return { xdg: museHost.xdg ?? null, sessionId: museHost.sessionId ?? null, busy: museHost.busy === true };
    },
    async call_export({ module: modulePath, name, args = [] }) {
        const loaded = await import(pathToFileURL(modulePath).href);
        const fn = loaded[name];
        if (typeof fn !== 'function') throw new Error('module ' + modulePath + ' has no export ' + name);
        const revive = value => {
            if (Array.isArray(value)) return value.map(revive);
            if (value && typeof value === 'object') {
                const keys = Object.keys(value);
                if (keys.length === 1 && keys[0] === '$returns') {
                    const answer = value.$returns;
                    return () => answer;
                }
                const out = {};
                for (const key of keys) out[key] = revive(value[key]);
                return out;
            }
            return value;
        };
        return await fn(...revive(args));
    },
    async muse_close() {
        const host = museHost;
        const bridge = museBridge;
        museHost = undefined;
        museBridge = undefined;
        try { if (host) { host.close(); await host.exited; } }
        finally { bridge?.close(); }
        return null;
    },
    async close() {
        if (museHost || museBridge) await ops.muse_close();
        await session?.extensionRunner.emit({ type: 'session_shutdown' });
        session?.dispose();
        session = undefined;
    },
};

async function answer({ id, op, ...request }) {
    const began = performance.now();
    try {
        const result = await ops[op](request);
        say({ id, result: result ?? null, ms: performance.now() - began });
    } catch (error) {
        say({ id, error: String(error?.message ?? error) });
    }
}

async function quit() {
    await ops.close();
    process.exit(0);
}

// macOS does not wake a FIFO reader when the last writer closes, so a parent that died shows only as a new parent process.
const parent = process.ppid;
setInterval(() => { if (process.ppid !== parent) void quit(); }, 1000);
say({ ready: PROTOCOL });
for await (const line of createInterface({ input: process.stdin })) {
    const request = JSON.parse(line);
    if (request.op === 'quit') break;
    void answer(request);
}
await quit();
