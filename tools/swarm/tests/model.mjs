// Stands in for the API that Claude Code gets its model from: it asks for one tool call after another, then ends the turn.
// Usage: node model.mjs CALLS PORT_FILE REQUEST_LOG
import fs from "node:fs";
import http from "node:http";

const [callsFile, portFile, requestLog] = process.argv.slice(2);
const calls = JSON.parse(fs.readFileSync(callsFile, "utf8"));

http
  .createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += chunk));
    request.on("end", () => {
      fs.appendFileSync(requestLog, body + "\n");
      if (!request.url.startsWith("/v1/messages") || request.url.includes("count_tokens")) {
        response.writeHead(404, { "content-type": "application/json" }).end("{}");
        return;
      }
      const { model, messages } = JSON.parse(body);
      const answered = messages.flatMap((message) => (Array.isArray(message.content) ? message.content : [])).filter((part) => part.type === "tool_result").length;
      const call = calls[answered];
      const send = (type, data) => response.write(`event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`);
      response.writeHead(200, { "content-type": "text/event-stream" });
      send("message_start", { message: { id: `msg_${answered}`, type: "message", role: "assistant", model, content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 1, output_tokens: 1 } } });
      send("content_block_start", { index: 0, content_block: call ? { type: "tool_use", id: `toolu_${answered}`, name: call.name, input: {} } : { type: "text", text: "" } });
      send("content_block_delta", { index: 0, delta: call ? { type: "input_json_delta", partial_json: JSON.stringify(call.input) } : { type: "text_delta", text: "made every call" } });
      send("content_block_stop", { index: 0 });
      send("message_delta", { delta: { stop_reason: call ? "tool_use" : "end_turn", stop_sequence: null }, usage: { output_tokens: 1 } });
      send("message_stop", {});
      response.end();
    });
  })
  .listen(0, "127.0.0.1", function () {
    fs.writeFileSync(portFile, String(this.address().port));
  });
