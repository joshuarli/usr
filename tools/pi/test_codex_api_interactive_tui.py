#!/usr/bin/env python3
"""Exercise Pi's real terminal editor, native worker and session lifecycle offline."""

import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time


ROOT = Path(__file__).resolve().parents[2]
KEY = "sk-fixture-tui-only"


def main() -> None:
    if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] not in ("--sigint", "--cold-start")):
        raise SystemExit("usage: test_codex_api_interactive_tui.py RUNTIME_DIR [--sigint|--cold-start]")
    interrupt = sys.argv[2:] == ["--sigint"]
    cold_start = sys.argv[2:] == ["--cold-start"]
    runtime = Path(sys.argv[1]).resolve()
    node = shutil.which("node")
    if not node:
        raise RuntimeError("Node is required")
    sdk = (runtime / "node_modules/@earendil-works/pi-coding-agent/dist/index.js").as_uri()
    dispatcher = (runtime / "node_modules/@earendil-works/pi-coding-agent/dist/core/http-dispatcher.js").as_uri()
    source = Path(os.environ.get("PI_CODEX_API_SOURCE_ROOT", str(ROOT)))
    with tempfile.TemporaryDirectory(prefix="pi-api-tui-") as name:
        root = Path(name)
        for directory in ("home", "workspace", "profile", "sessions"):
            (root / directory).mkdir()
        trace = root / "trace.jsonl"
        fixture = root / "transport.mjs"
        fixture.write_text("const dispatcherUrl = " + json.dumps(dispatcher) + ";\nconst sdkUrl = " + json.dumps(sdk) + ";\nconst key = " + json.dumps(KEY) + ";\n" + r'''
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
    assert.equal(body.model, requests === 1 ? "gpt-6.1-terra" : "gpt-6.2-sol");
    const update = body.input?.findLast(item => item.type === "configuration_update");
    if (update) assert.equal(body.reasoning.effort, "medium");
    assert.equal(update?.reasoning?.effort ?? body.reasoning.effort, requests === 1 ? "high" : "medium");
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
''')
        if cold_start:
            undici = (runtime / "node_modules/undici/index.js").as_uri()
            fixture.write_text("const undiciUrl = " + json.dumps(undici) + ";\nconst key = " + json.dumps(KEY) + ";\n" + r'''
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
''')
        master, slave = pty.openpty()
        before = termios.tcgetattr(slave)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 32, 110, 0, 0))
        key_read, key_write = os.pipe()
        env = {"HOME": str(root / "home"), "PATH": os.environ.get("PATH", ""),
               "TERM": "xterm-256color", "PI_CODEX_API_KEY_FD": str(key_read),
               "FIXTURE_TRACE": str(trace), "TMPDIR": str(root), "FIXTURE_INTERRUPT": str(int(interrupt))}
        process = subprocess.Popen([node, "--expose-gc", "--import", str(fixture),
                                    str(source / "tools/pi/codex-api-interactive.mjs"),
                                    str(runtime), str(root / "profile"), str(root / "sessions"), "{}"],
                                   cwd=root / "workspace", env=env, stdin=slave,
                                   stdout=slave, stderr=slave, pass_fds=(key_read,))
        os.close(key_read)
        with os.fdopen(key_write, "wb") as sink:
            sink.write(KEY.encode())
        output = bytearray()

        def wait_for(predicate, label: str) -> None:
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if select.select([master], [], [], 0.05)[0]:
                    output.extend(os.read(master, 65536))
                events = [json.loads(line) for line in trace.read_text().splitlines()] if trace.exists() else []
                if predicate(events):
                    return
                if process.poll() is not None:
                    break
            raise AssertionError(f"Timed out waiting for {label}; exit={process.poll()}\n{output.decode(errors='replace')[-5000:]}")

        def settled(count: int) -> None:
            wait_for(lambda events: any(event["type"] == "settled" and event["requests"] >= count for event in events),
                     f"settled request {count}")

        try:
            if cold_start:
                wait_for(lambda _events: b"OpenAI API" in output, "cold native TUI")
            else:
                wait_for(lambda events: any(event["type"] == "ui-ready" for event in events), "native TUI")
            os.write(master, b"Delegate a fixture task\r")
            if cold_start:
                wait_for(lambda events: len(events) >= 3 or any(not event["auth"] for event in events),
                         "parent and native worker requests")
                events = [json.loads(line) for line in trace.read_text().splitlines()]
                assert all(not event["hasUpdate"] or event["baseEffort"] == "medium" for event in events), events
                assert all(event["auth"] for event in events), f"fixture authorization missing: {events}"
                assert [(event["model"], event["effort"]) for event in events[:3]] == [
                    ("gpt-6.2-sol", "medium"), ("gpt-6.1-terra", "high"), ("gpt-6.2-sol", "medium")], events
                os.write(master, b"\x04")
                wait_for(lambda _events: process.poll() is not None, "Ctrl-D exit")
                assert process.returncode == 0, output.decode(errors="replace")[-5000:]
                assert termios.tcgetattr(slave) == before, "Pi left the terminal in raw mode"
                assert KEY.encode() not in output, "credential appeared in terminal output"
                print("ok: cold TUI parent and native worker requests carry fixture authorization")
                return
            if interrupt:
                wait_for(lambda events: any(event["type"] == "request" for event in events), "active request")
                os.kill(process.pid, signal.SIGINT)
                wait_for(lambda _events: process.poll() is not None, "SIGINT cleanup")
                assert process.returncode == -signal.SIGINT, output.decode(errors="replace")[-5000:]
                assert termios.tcgetattr(slave) == before, "interrupt left the terminal in raw mode"
                events = [json.loads(line) for line in trace.read_text().splitlines()]
                assert sum(event["type"] == "request" for event in events) == 1
                for history in (root / "sessions").glob("*.jsonl"):
                    for line in history.read_text().splitlines():
                        json.loads(line)
                print("ok: real TUI mid-request SIGINT cancels transport, preserves history and restores terminal")
                return
            settled(3)
            os.write(master, b"/new\r")
            wait_for(lambda events: any(event["type"] == "newSession" for event in events), "new session")
            os.write(master, b"New session proof\r")
            settled(4)
            os.write(master, b"/reload\r")
            wait_for(lambda events: any(event["type"] == "reload" for event in events), "reload")
            os.write(master, b"Reload proof\r")
            settled(5)
            os.write(master, b"/fork\r")
            wait_for(lambda _events: b"Fork from Message" in output, "fork picker")
            os.write(master, b"\r")
            wait_for(lambda events: any(event["type"] == "fork" for event in events), "forked session")
            os.write(master, b"\r")
            settled(6)
            os.write(master, b"\x04")
            wait_for(lambda _events: process.poll() is not None, "Ctrl-D exit")
            assert process.returncode == 0, output.decode(errors="replace")[-5000:]
            assert termios.tcgetattr(slave) == before, "Pi left the terminal in raw mode"
            assert KEY.encode() not in output, "credential appeared in terminal output"
            assert len(list((root / "sessions").glob("*.jsonl"))) >= 3, "new/fork sessions were not retained"
            print("ok: real Pi TUI, native worker, /new, /reload, /fork, Ctrl-D and terminal restoration")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            os.close(master)
            os.close(slave)


if __name__ == "__main__":
    main()
