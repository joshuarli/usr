import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
const undiciUrl = pathToFileURL(process.env.FIXTURE_RUNTIME + "/node_modules/undici/index.js").href;
const key = readFileSync(process.env.FIXTURE_KEY_FILE, "utf8");
import { appendFileSync } from "node:fs";
// Import only undici: importing Pi here changes which fetch its dispatcher captures.
const { EnvHttpProxyAgent, MockAgent } = await import(undiciUrl);
const mock = new MockAgent();
mock.disableNetConnect();
let requests = 0;
const record = data => appendFileSync(process.env.FIXTURE_TRACE, JSON.stringify(data) + "\n");
mock.get("https://api.openai.com").intercept({ path: "/v1/responses", method: "POST" })
    .reply(200, () => {
        const n = requests;
        const item = n === 1 ? {
            type: "function_call", id: "fc_tui", call_id: "call_tui", name: "subagent",
            arguments: JSON.stringify({ agent: "pi-codex-api-worker", task: "Return the native worker proof" }),
        } : {
            type: "message", id: `message_${n}`, role: "assistant", status: "completed",
            content: [{ type: "output_text", text: `Fixture TUI answer ${n}`, annotations: [] }],
        };
        const events = [
            { type: "response.output_item.added", output_index: 0,
              item: item.type === "function_call" ? { ...item, arguments: "" } : { ...item, content: [] } },
            { type: "response.output_item.done", output_index: 0, item },
            { type: "response.completed", response: { id: `response_${n}`, status: "completed",
              output: [item], usage: { input_tokens: 20, output_tokens: 7, total_tokens: 27 } } },
        ];
        return events.map((event, sequence_number) =>
            `event: ${event.type}\ndata: ${JSON.stringify({ sequence_number, ...event })}\n\n`).join("");
    }, { headers: { "content-type": "text/event-stream" } }).persist();
// Never call the original dispatch: even failed assertions cannot reach the network.
EnvHttpProxyAgent.prototype.dispatch = function (options, handler) {
    (async () => {
        const headers = new Headers(options.headers);
        const chunks = [];
        for await (const chunk of options.body) chunks.push(Buffer.from(chunk));
        const bytes = Buffer.concat(chunks);
        const body = JSON.parse(bytes.toString());
        requests++;
        const update = body.input?.findLast(item => item.type === "configuration_update");
        record({ type: "request", requests, auth: headers.get("authorization") === `Bearer ${key}`,
                 model: body.model, effort: update?.reasoning?.effort ?? body.reasoning?.effort,
                 baseEffort: body.reasoning?.effort, hasUpdate: !!update });
        mock.dispatch({ ...options, body: bytes }, handler);
    })().catch(error => handler.onError(error));
    return true;
};
