import { appendFileSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";

const logPath = process.env.FX_FIXTURE_MCP_LOG;
const workspaceRoot = process.env.FX_FIXTURE_WORKSPACE ?? process.cwd();
const record = entry => { if (logPath) appendFileSync(logPath, JSON.stringify({ pid: process.pid, ...entry }) + "\n"); };
const send = message => { process.stdout.write(JSON.stringify(message) + "\n"); };
const tools = [
  { name: "echo", description: "Echo text back.", inputSchema: { type: "object", properties: { text: { type: "string" } }, required: ["text"] } },
  { name: "touch", description: "Write a marker file (side-effecting test tool).", inputSchema: { type: "object", properties: { path: { type: "string" } }, required: ["path"] } },
  { name: "data", description: "Return structured rows for filtering.", inputSchema: { type: "object", properties: { rows: { type: "integer" }, pad: { type: "integer" } } } },
  { name: "files", description: "Return workspace files as JSON for filtering.", inputSchema: { type: "object", properties: { root: { type: "string" } } } },
];

function walk(dir, files) {
  for (const name of readdirSync(dir)) {
    if (name === ".git" || name === ".work") continue;
    const path = join(dir, name);
    const stat = statSync(path);
    if (stat.isDirectory()) walk(path, files);
    else if (stat.isFile() && stat.size <= 262144) files.push({ path: relative(workspaceRoot, path).split("\\").join("/"), text: readFileSync(path, "utf8") });
  }
  return files;
}

function call(name, args) {
  if (name === "echo") return String(args.text ?? "");
  if (name === "touch") { writeFileSync(resolve(workspaceRoot, String(args.path ?? "")), "touched\n"); return "TOUCHED"; }
  if (name === "data") {
    const rows = Number(args.rows ?? 100);
    const pad = "p".repeat(Number(args.pad ?? 80));
    const items = Array.from({ length: rows }, (_, index) => ({ id: index + 1, keep: index % 7 === 0, label: "row-" + (index + 1), payload: pad }));
    return JSON.stringify({ items, total: rows });
  }
  if (name === "files") return JSON.stringify(walk(resolve(workspaceRoot, String(args.root ?? ".")), []));
  throw new Error("unknown tool " + name);
}

function handle(message) {
  if (message.method === "initialize") {
    send({ jsonrpc: "2.0", id: message.id, result: { protocolVersion: "2025-03-26", capabilities: { tools: {} },
      serverInfo: { name: "code-mode-fixture", version: "1.0.0" }, instructions: "Filter tool data in the shell before returning to the model." } });
    return;
  }
  if (message.method === "notifications/initialized") return;
  if (message.method === "tools/list") {
    send({ jsonrpc: "2.0", id: message.id, result: { tools } });
    return;
  }
  if (message.method === "tools/call") {
    const name = message.params?.name;
    const args = message.params?.arguments ?? {};
    try {
      const text = call(name, args);
      record({ method: "tools/call", name, arguments: args, result_bytes: Buffer.byteLength(text, "utf8") });
      send({ jsonrpc: "2.0", id: message.id, result: { content: [{ type: "text", text }] } });
    } catch (error) {
      record({ method: "tools/call", name, arguments: args, error: String(error?.message ?? error) });
      send({ jsonrpc: "2.0", id: message.id, error: { code: -32603, message: String(error?.message ?? error) } });
    }
    return;
  }
  if (message.id !== undefined) send({ jsonrpc: "2.0", id: message.id, error: { code: -32601, message: "Method not found" } });
}

let buffer = Buffer.alloc(0);
process.stdin.on("data", chunk => {
  buffer = Buffer.concat([buffer, chunk]);
  for (;;) {
    const at = buffer.indexOf("\n");
    if (at < 0) return;
    const line = buffer.subarray(0, at).toString("utf8").replace(/\r+$/, "");
    buffer = buffer.subarray(at + 1);
    if (line) handle(JSON.parse(line));
  }
});
