import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
const piDist = process.env.FIXTURE_RUNTIME + "/node_modules/@earendil-works/pi-coding-agent/dist";
const dispatcherUrl = pathToFileURL(piDist + "/core/http-dispatcher.js").href;
const sdkUrl = pathToFileURL(piDist + "/index.js").href;
const key = readFileSync(process.env.FIXTURE_KEY_FILE, "utf8");
import assert from "node:assert/strict";
import { appendFileSync } from "node:fs";
await import(dispatcherUrl);
let requests = 0;
// Undici links a derived Request's abort signal to its source through a weak
// reference. Hold the pending request so garbage collection cannot drop the
// only path from Pi's abort to this held response; collecting on SIGINT makes
// a dropped link fail every run instead of intermittently.
const inflight = new Set();
if (process.env.FIXTURE_INTERRUPT === "1") process.on("SIGINT", () => globalThis.gc());
const record = (type, data = {}) => appendFileSync(process.env.FIXTURE_TRACE,
    JSON.stringify({ type, requests, ...data }) + "\n");
globalThis.fetch = async (input, init) => {
    const request = new Request(input, init);
    const body = await request.json();
    assert.equal(request.url, "https://api.openai.com/v1/responses");
    assert.equal(request.headers.get("authorization"), `Bearer ${key}`);
    assert.equal(body.model, "gpt-6.2-sol");
    const update = body.input?.findLast(item => item.type === "configuration_update");
    if (update) assert.equal(body.reasoning.effort, "medium");
    assert.equal(update?.reasoning?.effort ?? body.reasoning.effort, "medium");
    assert(!Object.values(process.env).some(value => value.includes(key)));
    requests++;
    if (process.env.FIXTURE_INTERRUPT === "1") {
        return new Promise((_resolve, reject) => {
            inflight.add(request);
            request.signal.addEventListener("abort", () => reject(request.signal.reason), { once: true });
            record("request");
            if (request.signal.aborted) reject(request.signal.reason);
        });
    }
    record("request");
    const item = requests === 1 ? {
        type: "function_call", id: "fc_tui", call_id: "call_tui", name: "subagent",
        arguments: JSON.stringify({ agent: "pi-codex-api-worker", task: "Return the native worker proof" }),
    } : {
        type: "message", id: `message_${requests}`, role: "assistant", status: "completed",
        content: [{ type: "output_text", text: `Fixture TUI answer ${requests}`, annotations: [] }],
    };
    const events = [
        { type: "response.output_item.added", output_index: 0,
          item: item.type === "function_call" ? { ...item, arguments: "" } : { ...item, content: [] } },
        { type: "response.output_item.done", output_index: 0, item },
        { type: "response.completed", response: { id: `response_${requests}`, status: "completed",
          output: [item], usage: { input_tokens: 20, output_tokens: 7, total_tokens: 27 } } },
    ];
    return new Response(events.map((event, sequence_number) =>
        `event: ${event.type}\ndata: ${JSON.stringify({ sequence_number, ...event })}\n\n`).join(""),
        { headers: { "content-type": "text/event-stream" } });
};
const { AgentSession, AgentSessionRuntime, InteractiveMode } = await import(sdkUrl);
const init = InteractiveMode.prototype.init;
InteractiveMode.prototype.init = async function (...args) {
    await init.apply(this, args);
    record("ui-ready");
};
const bind = AgentSession.prototype.bindExtensions;
AgentSession.prototype.bindExtensions = async function (...args) {
    const result = await bind.apply(this, args);
    if (args[0]?.mode === "interactive") {
        assert(this.modelRuntime.getModels().every(model => model.provider === "openai" && !/astra/i.test(model.id)));
        assert.equal(this.model.id, "gpt-6.2-sol");
        assert.equal(this.thinkingLevel, "medium");
        assert.equal(this.modelRuntime.getProvider("openai").auth.oauth, undefined);
    }
    this.subscribe(event => { if (event.type === "agent_settled") record("settled"); });
    return result;
};
for (const [prototype, method] of [[AgentSession.prototype, "reload"],
    [AgentSessionRuntime.prototype, "newSession"], [AgentSessionRuntime.prototype, "fork"]]) {
    const original = prototype[method];
    prototype[method] = async function (...args) {
        const result = await original.apply(this, args);
        record(method);
        return result;
    };
}
