// Loaded with node --import: codex-api.mjs opens its own SDK sessions, so its tests can only reach the request and the session inside that process.
import { appendFileSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const originText = process.env.PI_FIXTURE_ORIGIN;
const sdkPath = process.env.PI_FIXTURE_SDK;
const bindSpec = process.env.PI_FIXTURE_BIND;
const uiMode = process.env.PI_FIXTURE_UI;
const keyFile = process.env.PI_FIXTURE_KEY_FILE;
const key = keyFile ? readFileSync(keyFile, 'utf8') : undefined;
if ((originText || bindSpec || uiMode) && sdkPath) {
    await import(pathToFileURL(join(dirname(sdkPath), 'core/http-dispatcher.js')).href);
}
if (key !== undefined && Object.values(process.env).some(value => value.includes(key))) {
    throw new Error('credential was present in the initial SDK environment');
}
const send = globalThis.fetch;
let requests = 0;
const record = (type, seen) => appendFileSync(process.env.FIXTURE_TRACE, JSON.stringify({ type, requests, ...seen }) + '\n');
const origin = originText ? new URL(originText) : null;
globalThis.fetch = (input, init) => {
    const url = new URL(typeof input === 'string' || input instanceof URL ? input : input.url);
    if (origin && url.hostname === 'api.openai.com') {
        const request = new Request(input, init);
        const expectedUrl = process.env.PI_FIXTURE_URL;
        if (expectedUrl && request.url !== expectedUrl) throw new Error('fixture request URL: ' + request.url);
        const expectedRedirect = process.env.PI_FIXTURE_REDIRECT;
        if (expectedRedirect && request.redirect !== expectedRedirect) throw new Error('fixture request redirect: ' + request.redirect);
        const placeholder = process.env.PI_FIXTURE_PLACEHOLDER;
        if (placeholder !== undefined && process.env.OPENAI_API_KEY !== placeholder) throw new Error('fixture OpenAI placeholder was not installed');
        if (process.env.PI_CODEX_API_KEY_FD !== undefined) throw new Error('fixture credential descriptor remained in the environment');
        if (key !== undefined && Object.values(process.env).some(value => value.includes(key))) throw new Error('credential was present in the SDK environment');
        requests++;
        const target = new URL(request.url);
        target.protocol = origin.protocol;
        target.host = origin.host;
        const redirected = new Request(target, request);
        return send(redirected, { redirect: request.redirect, signal: input instanceof Request ? input.signal : request.signal });
    }
    if (!['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname)) throw new Error('fixture denied network: ' + url.hostname);
    return send(input, init);
};
if ((bindSpec || uiMode) && sdkPath) {
    const sdk = await import(pathToFileURL(sdkPath).href);
    if (bindSpec) {
        const [indexText, kind, value] = bindSpec.split(':');
        const target = Number(indexText);
        const bind = sdk.AgentSession.prototype.bindExtensions;
        let bindings = 0;
        sdk.AgentSession.prototype.bindExtensions = async function (...args) {
            const hit = ++bindings === target;
            if (hit && kind === 'thinking') this.setThinkingLevel(value);
            await bind.apply(this, args);
            if (hit && kind === 'payload') this.agent.onPayload = payload => ({ ...payload, model: value });
        };
    }
    if (uiMode === 'drive') {
        // A collected signal would drop Pi's abort of a held request only now and then; collecting here makes that fail every run.
        process.on('SIGINT', () => globalThis.gc());
        const after = (prototype, method, seen) => {
            const original = prototype[method];
            prototype[method] = async function (...args) {
                const result = await original.apply(this, args);
                seen(this, ...args);
                return result;
            };
        };
        after(sdk.InteractiveMode.prototype, 'init', () => record('ui-ready'));
        after(sdk.AgentSession.prototype, 'bindExtensions', (session, bindings) => {
            if (bindings?.mode === 'tui') {
                const runtime = session.modelRuntime;
                record('bound', { model: session.model.id, thinking: session.thinkingLevel, oauth: runtime.getProvider('openai').auth.oauth !== undefined,
                    offered: runtime.getModels().map(model => model.provider + '/' + model.id) });
            }
            session.subscribe(event => { if (event.type === 'agent_settled') record('settled'); });
        });
        after(sdk.AgentSession.prototype, 'reload', () => record('reload'));
        for (const method of ['newSession', 'fork']) after(sdk.AgentSessionRuntime.prototype, method, () => record(method));
    } else if (uiMode) {
        const assert = (await import('node:assert/strict')).default;
        sdk.InteractiveMode.prototype.run = async function () {
            assert(this.runtimeHost.session.extensionRunner.getCommand('goal'));
            assert(this.options);
            const provider = this.runtimeHost.services.modelRuntime.getProvider('openai');
            assert.equal(provider.auth.oauth, undefined);
            await assert.rejects(provider.auth.apiKey.login(), /vault set CODEX_API_KEY/);
            appendFileSync(process.env.FIXTURE_TRACE, 'ui-initialized\n');
            if (uiMode === 'error') throw new Error('fixture UI failure');
        };
    }
}