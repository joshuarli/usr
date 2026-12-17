#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { createFxHarness, scriptedSteps, shellOutput, toolContentResults, verifyFxBinary } from "./bench/fx_harness.mjs";

const bytes = text => Buffer.byteLength(String(text ?? ""), "utf8");
const firstJsonLine = text => String(text ?? "").split("\n").map(line => line.trim()).find(line => line.startsWith("{")) ?? "";
const lastToolMessage = (outcome, requestIndex) => {
  const messages = outcome.requests[requestIndex]?.messages?.filter(message => message.role === "tool") ?? [];
  return messages.at(-1)?.content ?? "";
};
const pause = ms => new Promise(done => setTimeout(done, ms));
const expect = (condition, message, evidence) => {
  if (!condition) throw new Error(message + (evidence === undefined ? "" : " :: " + JSON.stringify(evidence)));
};
const processIdentity = pid => {
  const ran = spawnSync("ps", ["-p", String(pid), "-o", "stat=,lstart=,command="], { encoding: "utf8" });
  if (ran.status !== 0) return "";
  const value = ran.stdout.trim();
  return !value || value.startsWith("Z") ? "" : value;
};
const processTable = () => spawnSync("ps", ["-A", "-o", "pid=,ppid=,command="], { encoding: "utf8" }).stdout.trim().split("\n")
  .map(line => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line)).filter(Boolean).map(match => ({ pid: Number(match[1]), parent: Number(match[2]), command: match[3] }));
const treeSnapshot = rootPid => {
  const table = processTable();
  const found = new Set([rootPid]);
  let frontier = [rootPid];
  while (frontier.length) {
    const next = [];
    for (const entry of table) if (frontier.includes(entry.parent) && !found.has(entry.pid)) { found.add(entry.pid); next.push(entry.pid); }
    frontier = next;
  }
  const snapshot = {};
  for (const pid of found) {
    const identity = processIdentity(pid);
    if (identity) snapshot[pid] = identity;
  }
  return snapshot;
};
const killProcessGroup = pid => { try { process.kill(-pid, "SIGKILL"); } catch {} };

function permission(extra = {}) {
  return {
    "*": "deny", read: "allow", edit: "allow", shell: "allow", toolbox: "allow", capability_search: "allow", skill: "allow",
    mcp_select_tool: "allow", subagent: "deny", web_fetch: "deny",
    mcp_fixture_echo: "allow", mcp_fixture_data: "allow", mcp_fixture_files: "allow", mcp_fixture_touch: "deny",
    ...extra,
  };
}

async function checkToolboxDiscovery(fx) {
  const outcome = await fx.runSession({
    settings: { permission: permission({ bash: {} }) },
    next: scriptedSteps([
      { calls: [{ name: "toolbox", args: { search: "echo" } }] },
      { calls: [{ name: "toolbox", args: { open: "fixture" } }] },
      { calls: [{ name: "toolbox", args: { run: "mcp_fixture_echo", arguments: { text: "toolbox-ok" } } }] },
      { text: "DONE" },
    ]),
    prompt: "Discover and run the fixture echo tool through the toolbox, then reply DONE.",
  });
  const first = outcome.requests[0] ?? {};
  const offered = (first.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
  const systemText = (first.messages ?? []).filter(message => message.role === "system").map(message => typeof message.content === "string" ? message.content : JSON.stringify(message.content)).join("\n");
  const menu = /<toolbox>[\s\S]*?<\/toolbox>/.exec(systemText)?.[0] ?? "";
  const searchResult = lastToolMessage(outcome, 1);
  const openResult = lastToolMessage(outcome, 2);
  const runResult = lastToolMessage(outcome, 3);
  const statuses = (outcome.result?.tool_calls ?? []).map(call => ({ name: call.name, status: call.status }));
  const evidence = {
    offered, initialDeclBytes: bytes(JSON.stringify(first.tools ?? [])), systemPromptBytes: bytes(systemText),
    toolboxMenuBytes: bytes(menu), toolboxMenuHasFixtureServer: menu.includes("fixture"),
    mcpToolsInInitialDeclarations: offered.filter(name => name.startsWith("mcp_")),
    searchResultBytes: bytes(searchResult), openResultBytes: bytes(openResult), runResultBytes: bytes(runResult),
    discoveryPayloadBytes: bytes(searchResult) + bytes(openResult) + bytes(runResult),
    searchFoundEcho: searchResult.includes("mcp_fixture_echo"), openListedEcho: openResult.includes("mcp_fixture_echo"),
    runReturnedEcho: runResult.includes("toolbox-ok"), toolCallStatuses: statuses, requests: outcome.requests.length,
  };
  expect(outcome.exit?.code === 0 && outcome.result, "toolbox session failed", { exit: outcome.exit, stderr: outcome.stderr.slice(0, 500), evidence });
  expect(offered.includes("toolbox"), "model request did not offer toolbox", evidence);
  expect(evidence.mcpToolsInInitialDeclarations.length === 0, "MCP tools appeared in initial declarations", evidence);
  expect(menu.length > 0, "system prompt had no toolbox menu", evidence);
  expect(evidence.searchFoundEcho, "toolbox search did not find the fixture echo tool", evidence);
  expect(evidence.openListedEcho, "toolbox open did not list the fixture echo tool", evidence);
  expect(evidence.runReturnedEcho, "toolbox run did not execute the fixture echo tool", evidence);
  expect(statuses.length === 3 && statuses.every(item => item.status === "success"), "toolbox discovery calls did not all succeed", evidence);
  expect(String(outcome.result.final_output ?? outcome.result.output ?? "").includes("DONE"), "toolbox session did not finish with DONE", evidence);
  return evidence;
}

async function checkShellMcpFilter(fx, commands) {
  const outcome = await fx.runSession({
    settings: { permission: permission({ bash: { [commands.data]: "allow" } }) },
    next: scriptedSteps([
      { calls: [{ name: "shell", args: { action: "run", command: commands.data } }] },
      previous => ({ text: firstJsonLine(shellOutput(previous[0])) }),
    ]),
    prompt: "Filter the fixture rows in the shell with fx mcp call and jaq, then reply with the filtered JSON.",
  });
  const toolMessage = lastToolMessage(outcome, 1);
  const outputDelta = shellOutput(toolMessage);
  const rawCall = outcome.mcpLog.find(entry => entry.method === "tools/call" && entry.name === "data");
  const evidence = {
    rawMcpResultBytes: rawCall?.result_bytes ?? null, toolResultBytes: bytes(toolMessage), outputDeltaBytes: bytes(outputDelta),
    filteredOutput: firstJsonLine(outputDelta), shellStatus: outcome.result?.tool_calls?.[0]?.status ?? null,
    requests: outcome.requests.length, finalOutput: outcome.result?.final_output ?? outcome.result?.output ?? null,
    serverCallNames: outcome.mcpLog.filter(entry => entry.method === "tools/call").map(entry => entry.name),
  };
  expect(outcome.exit?.code === 0 && outcome.result, "shell MCP filter session failed", { exit: outcome.exit, stderr: outcome.stderr.slice(0, 500), evidence });
  expect(evidence.requests === 2, "shell MCP filter did not finish in one tool round trip plus final", evidence);
  expect(evidence.shellStatus === "success", "shell MCP filter command failed", evidence);
  expect((rawCall?.result_bytes ?? 0) >= 7000, "fixture data result was unexpectedly small", evidence);
  expect(evidence.toolResultBytes < (evidence.rawMcpResultBytes ?? 0) / 5, "filtered tool result was not small", evidence);
  expect(!outputDelta.includes("row-1") && !outputDelta.includes("p".repeat(64)), "raw payload reached the model", evidence);
  expect(evidence.filteredOutput === "{\"total\":50,\"kept\":8}", "filtered output was not the expected JSON", evidence);
  expect(String(evidence.finalOutput ?? "").includes("{\"total\":50,\"kept\":8}"), "final answer did not carry the filtered JSON", evidence);
  return evidence;
}

async function checkXshCliCompose(fx, commands) {
  const reportSource = [
    "const items = Array.from({ length: 50 }, (_, index) => ({ id: index + 1, keep: index % 7 === 0, label: \"row-\" + (index + 1) }));",
    "console.log(JSON.stringify({ items, total: items.length }));",
    "",
  ].join("\n");
  const outcome = await fx.runSession({
    setup: ({ workspace }) => writeFileSync(join(workspace, "work_report.mjs"), reportSource),
    settings: { permission: permission({ bash: { [commands.xsh]: "allow" } }) },
    next: scriptedSteps([
      { calls: [{ name: "shell", args: { action: "run", command: commands.xsh } }] },
      previous => ({ text: firstJsonLine(shellOutput(previous[0])) }),
    ]),
    prompt: "Compose the repo XSH capture CLI and jaq in one shell command, then reply with the filtered JSON.",
  });
  const toolMessage = lastToolMessage(outcome, 1);
  const outputDelta = shellOutput(toolMessage);
  const outputLine = outputDelta.split("\n")[0]?.trim() ?? "";
  const evidence = {
    command: commands.xsh, requests: outcome.requests.length, toolResultBytes: bytes(toolMessage),
    shellStatus: outcome.result?.tool_calls?.[0]?.status ?? null, output: outputLine,
    finalOutput: outcome.result?.final_output ?? outcome.result?.output ?? null,
    xshCli: commands.xsh.includes("/tools/code-mode/capture"),
  };
  expect(outcome.exit?.code === 0 && outcome.result, "XSH composition session failed", { exit: outcome.exit, stderr: outcome.stderr.slice(0, 500), evidence });
  expect(evidence.xshCli, "command did not invoke the XSH-backed capture CLI", evidence);
  expect(evidence.requests === 2, "XSH composition did not finish in one tool round trip plus final", evidence);
  expect(evidence.shellStatus === "success", "XSH composition shell command failed", evidence);
  expect(outputLine === "{\"exit_code\":0,\"total\":50,\"kept\":8}", "XSH composition output was not the expected filtered JSON", evidence);
  expect(String(evidence.finalOutput ?? "").includes("{\"exit_code\":0,\"total\":50,\"kept\":8}"), "final answer did not carry the composed JSON", evidence);
  expect(evidence.toolResultBytes < 600, "XSH composition returned excessive bytes to the model", evidence);
  return evidence;
}

async function checkNestedPermission(fx, commands, variant) {
  const hidden = variant === "toolbox-hidden";
  const deniedCall = { name: "mcp_fixture_touch", args: { path: "touched.marker" } };
  const firstCall = hidden
    ? { calls: [{ name: "toolbox", args: { run: "mcp_fixture_touch", arguments: { path: "touched.marker" } } }] }
    : { calls: [deniedCall] };
  const outcome = await fx.runSession({
    settings: {
      permission: permission({ bash: { [commands.deny]: "allow" } }),
      ...(hidden ? { context_limits: { mcp_selected_schema_bytes: 1 } } : {}),
    },
    next: scriptedSteps([
      firstCall,
      { calls: [{ name: "shell", args: { action: "run", command: commands.deny } }] },
      { text: "DONE" },
    ]),
    prompt: "Attempt the denied fixture touch tool, then attempt it through fx mcp call in the shell, then reply DONE.",
  });
  const firstResult = lastToolMessage(outcome, 1);
  const shellResult = lastToolMessage(outcome, 2);
  const offered = (outcome.requests[0]?.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
  const touchCalls = outcome.mcpLog.filter(entry => entry.method === "tools/call" && entry.name === "touch").length;
  const statuses = (outcome.result?.tool_calls ?? []).map(call => ({ name: call.name, status: call.status }));
  const evidence = {
    variant, contextLimits: hidden ? { mcp_selected_schema_bytes: 1 } : null, offered,
    deniedToolOffered: offered.includes("mcp_fixture_touch"),
    firstResult: String(firstResult).slice(0, 500), shellResult: String(shellResult).slice(0, 500),
    toolCallStatuses: statuses, serverTouchCalls: touchCalls,
    markerCreated: existsSync(join(outcome.workspace, "touched.marker")),
    requests: outcome.requests.length, finalOutput: outcome.result?.final_output ?? outcome.result?.output ?? null,
  };
  expect(outcome.exit?.code === 0 && outcome.result, "nested permission session failed", { exit: outcome.exit, stderr: outcome.stderr.slice(0, 500), evidence });
  expect(!evidence.deniedToolOffered, "denied MCP tool was offered to the model", evidence);
  expect(statuses.length === 2 && statuses.every(item => item.status === "error"), "denied calls did not both return errors", evidence);
  expect(touchCalls === 0, "server received a tools/call for the denied tool", evidence);
  expect(!evidence.markerCreated, "denied touch tool created its marker", evidence);
  if (hidden) expect(String(firstResult).includes("No tool named") && String(firstResult).includes("mcp_fixture_touch"), "toolbox-hidden variant did not hide the denied tool", evidence);
  else expect(String(firstResult).includes("tool_permission_denied"), "direct-denied variant did not return tool_permission_denied", evidence);
  expect(String(shellResult).includes("mcp_fixture_touch") && (String(shellResult).includes("did not run") || String(shellResult).includes("denied") || String(shellResult).includes("tool_permission_denied")),
    "shell fx mcp call was not refused before execution", evidence);
  return evidence;
}

function scoutProfile(root) {
  const source = join(root, "dotfiles/base/.fx/agents/scout/profile.json");
  return { source, profile: JSON.parse(readFileSync(source, "utf8")) };
}

async function checkScoutNoShell(fx, root) {
  const scout = scoutProfile(root);
  let parentRequests = 0;
  let childRequests = 0;
  let childOffered = null;
  let childResults = null;
  let releaseParent;
  const parentGate = new Promise(done => { releaseParent = done; });
  let parentSawReport = false;
  const next = async context => {
    const offered = (context.body.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
    const parent = offered.includes("subagent");
    if (parent) {
      parentRequests++;
      const serialized = JSON.stringify(context.body.messages ?? []);
      if (serialized.includes("SCOUT_DONE")) parentSawReport = true;
      if (parentRequests === 1) {
        return { calls: [{ name: "subagent", args: { action: "message", agent: "scout", profile: "scout", message: "Report workspace files without using shell." } }] };
      }
      if (parentRequests === 2) {
        await parentGate;
        return { text: "PARENT_WAIT" };
      }
      return { text: "PARENT_DONE " + (parentSawReport ? "SCOUT_OK" : "SCOUT_MISSING") };
    }
    childRequests++;
    if (childOffered === null) childOffered = offered;
    if (childRequests === 1) {
      return { calls: [
        { name: "shell", args: { action: "run", command: "touch child-shell-ran" } },
        { name: "toolbox", args: { run: "shell", arguments: { action: "run", command: "touch child-shell-ran" } } },
      ] };
    }
    childResults = toolContentResults(context.body, context.lastCallIds);
    return { text: "SCOUT_DONE", after: () => pause(50).then(() => releaseParent()) };
  };
  const outcome = await fx.runSession({
    profiles: { scout: scout.profile },
    settings: { permission: permission({ subagent: "allow", bash: { "touch child-shell-ran": "allow" } }) },
    next,
    prompt: "Start the scout profile subagent on a read-only report, then finish.",
    timeoutMs: 30000,
  });
  const evidence = {
    profileSource: scout.source, profileTools: scout.profile.tools, profileMcpServers: scout.profile.mcp_servers,
    parentRequests, childRequests, childOffered: childOffered ?? [], shellOfferedToScout: (childOffered ?? []).includes("shell"),
    mcpToolOfferedToScout: (childOffered ?? []).some(name => name.startsWith("mcp_")),
    childResultCount: childResults?.length ?? 0, childResults: (childResults ?? []).map(text => String(text).slice(0, 300)),
    childShellMarker: existsSync(join(outcome.workspace, "child-shell-ran")),
    serverMcpCalls: outcome.mcpLog.filter(entry => entry.method === "tools/call").length,
    parentSawReport, finalOutput: outcome.result?.final_output ?? outcome.result?.output ?? null,
  };
  expect(outcome.exit?.code === 0 && outcome.result, "scout profile session failed", { exit: outcome.exit, stderr: outcome.stderr.slice(0, 800), evidence });
  expect(!scout.profile.tools.includes("shell"), "checked-in scout profile declares shell", evidence);
  expect((childOffered ?? []).length > 0, "scout child session made no provider request", evidence);
  expect(!evidence.shellOfferedToScout, "scout profile session was offered shell", evidence);
  expect(!evidence.mcpToolOfferedToScout, "scout profile session was offered an MCP tool", evidence);
  expect(evidence.childResultCount === 2, "scout child attempts did not all return results", evidence);
  expect((childResults ?? []).every(text => String(text).includes("Not executed") || String(text).includes("not available") || String(text).includes("denied")),
    "scout child shell attempts were not refused", evidence);
  expect(!evidence.childShellMarker, "scout child ran a shell command", evidence);
  expect(evidence.serverMcpCalls === 0, "scout child reached the MCP server", evidence);
  expect(parentSawReport, "parent did not receive the scout report", evidence);
  expect(String(evidence.finalOutput ?? "").includes("PARENT_DONE"), "parent session did not finish after the scout report", evidence);
  return evidence;
}

async function checkCancellationNestedTree(fx, commands) {
  const slowSource = [
    "import { spawn } from \"node:child_process\";",
    "import { existsSync, readFileSync, writeFileSync } from \"node:fs\";",
    "const child = spawn(\"/bin/sh\", [\"-c\", \"sleep 300 & echo $! > grandchild.pid; wait\"], { stdio: \"ignore\" });",
    "let attempts = 0;",
    "const waitGrandchild = () => {",
    "  if (existsSync(\"grandchild.pid\")) {",
    "    const raw = readFileSync(\"grandchild.pid\", \"utf8\").trim();",
    "    if (raw) {",
    "      const grandchild = Number(raw);",
    "      writeFileSync(\"tree-pids.json\", JSON.stringify({ root: process.pid, child: child.pid, grandchild }));",
    "      writeFileSync(\"tree-ready\", \"ready\");",
    "      setTimeout(() => writeFileSync(\"after-cancel\", \"late write\"), 900);",
    "      return;",
    "    }",
    "  }",
    "  if (++attempts > 1000) process.exit(2);",
    "  setTimeout(waitGrandchild, 10);",
    "};",
    "waitGrandchild();",
    "setInterval(() => {}, 1000);",
    "",
  ].join("\n");
  let readyAt = null;
  let recordedPids = null;
  let snapshot = null;
  const outcome = await fx.runSession({
    retainGroup: true,
    setup: ({ workspace }) => writeFileSync(join(workspace, "slow_tree.mjs"), slowSource),
    settings: { permission: permission({ bash: { [commands.slow]: "allow" }, toolbox: "deny", read: "deny", edit: "deny" }) },
    next: scriptedSteps([{ calls: [{ name: "shell", args: { action: "run", command: commands.slow } }] }]),
    prompt: "Run the nested slow shell command.",
    timeoutMs: 30000,
    onSpawn: async ({ child, workspace }) => {
      const deadline = Date.now() + 10000;
      while (!existsSync(join(workspace, "tree-ready"))) {
        if (child.exitCode !== null) throw new Error("FX exited before the nested tree became ready");
        if (Date.now() > deadline) {
          killProcessGroup(child.pid);
          throw new Error("nested process tree did not become ready");
        }
        await pause(10);
      }
      readyAt = performance.now();
      recordedPids = JSON.parse(readFileSync(join(workspace, "tree-pids.json"), "utf8"));
      snapshot = treeSnapshot(child.pid);
      for (const pid of [recordedPids.root, recordedPids.child, recordedPids.grandchild]) {
        if (!snapshot[pid]) {
          const identity = processIdentity(pid);
          if (identity) snapshot[pid] = identity;
        }
      }
      process.kill(child.pid, "SIGINT");
    },
  });
  const waitForDead = async () => {
    const deadline = Date.now() + 2500;
    let survivors = [];
    for (;;) {
      survivors = Object.entries(snapshot ?? {}).filter(([pid, identity]) => identity && processIdentity(Number(pid)) === identity)
        .map(([pid]) => Number(pid));
      if (!survivors.length || Date.now() > deadline) break;
      await pause(25);
    }
    return survivors;
  };
  try {
    const survivors = await waitForDead();
    const remainingLimit = Math.max(0, 1000 - (performance.now() - (readyAt ?? performance.now())));
    if (remainingLimit) await pause(remainingLimit);
    const lateWrite = existsSync(join(outcome.workspace, "after-cancel"));
    const evidence = {
      command: commands.slow, signal: "SIGINT sent to FX pid only", exit: outcome.exit, timedOut: outcome.timedOut,
      recordedPids, treeSnapshotCount: Object.keys(snapshot ?? {}).length, survivors, lateWrite,
      requests: outcome.requests.length, finalOutput: outcome.result?.final_output ?? null,
    };
    expect(outcome.timedOut === false, "FX did not exit after SIGINT", evidence);
    expect(recordedPids?.root > 0 && recordedPids?.child > 0 && recordedPids?.grandchild > 0, "nested tree did not record its pids", evidence);
    expect(evidence.treeSnapshotCount >= 3, "pid tree snapshot had fewer than three processes", evidence);
    expect(survivors.length === 0, "orphan processes survived cancellation", evidence);
    expect(!lateWrite, "a canceled process wrote its late file", evidence);
    expect(outcome.exit?.signal === "SIGINT" || outcome.exit?.code === 130 || outcome.exit?.code !== 0 || outcome.result?.interrupted === true,
      "FX did not report interruption after SIGINT", evidence);
    return evidence;
  } finally {
    if (outcome?.pid) killProcessGroup(outcome.pid);
  }
}

async function checkResumeComposed(fx, commands) {
  const permissionSettings = { permission: permission({ bash: { [commands.data]: "allow", [commands.echo]: "allow" } }) };
  const first = await fx.runSession({
    settings: permissionSettings,
    next: scriptedSteps([
      { calls: [{ name: "shell", args: { action: "run", command: commands.data } }] },
      previous => ({ text: firstJsonLine(shellOutput(previous[0])) }),
    ]),
    prompt: "First composed call: filter fixture rows with fx mcp call and jaq.",
  });
  const sessionId = first.result?.session_id;
  const prompt2 = "Second composed call after resume: echo through fx mcp call.";
  const second = await fx.runSession({
    reuseDir: first.dir,
    resume: sessionId,
    settings: permissionSettings,
    next: scriptedSteps([
      { calls: [{ name: "shell", args: { action: "run", command: commands.echo } }] },
      previous => ({ text: shellOutput(previous[0]).split("\n").map(line => line.trim()).find(line => line && !line.startsWith("fx mcp call:")) ?? "" }),
    ]),
    prompt: prompt2,
  });
  const historyText = (second.requests[0]?.messages ?? []).map(message => typeof message.content === "string" ? message.content : JSON.stringify(message.content)).join("\n");
  const callNames = second.mcpLog.filter(entry => entry.method === "tools/call").map(entry => entry.name);
  const evidence = {
    firstSessionId: sessionId, resumedSessionId: second.result?.session_id ?? null,
    firstFinalOutput: first.result?.final_output ?? first.result?.output ?? null,
    secondFinalOutput: second.result?.final_output ?? second.result?.output ?? null,
    secondRequests: second.requests.length, historyHasPriorPrompt: historyText.includes("First composed call"),
    historyHasComposedResult: historyText.includes("kept") && historyText.includes("total"),
    serverCallNames: callNames, secondExit: second.exit, firstExit: first.exit,
  };
  expect(first.exit?.code === 0 && first.result, "first composed session failed", { exit: first.exit, stderr: first.stderr.slice(0, 500), evidence });
  expect(typeof sessionId === "string" && sessionId.length > 0, "first session returned no session_id", evidence);
  expect(second.exit?.code === 0 && second.result, "resumed session failed", { exit: second.exit, stderr: second.stderr.slice(0, 500), evidence });
  expect(second.result.session_id === sessionId, "resumed session did not keep its identity", evidence);
  expect(evidence.secondRequests === 2, "resumed composed call did not finish in one tool round trip plus final", evidence);
  expect(evidence.historyHasPriorPrompt, "resumed provider request lost the prior prompt", evidence);
  expect(evidence.historyHasComposedResult, "resumed provider request lost the prior composed result", evidence);
  expect(String(evidence.secondFinalOutput ?? "").includes("resume-ok"), "resumed session did not return the echo result", evidence);
  expect(callNames.includes("data") && callNames.includes("echo") && callNames.indexOf("data") < callNames.indexOf("echo"), "MCP server call order was not data then echo", evidence);
  return evidence;
}

export async function runFxChecks(binary, root = resolve(import.meta.dirname, "../.."), { scratchBase = process.env.TMPDIR ?? tmpdir() } = {}) {
  const fxInfo = verifyFxBinary(binary);
  const fxBin = fxInfo.binary;
  const node = process.execPath;
  const capture = join(root, "tools/code-mode/capture");
  const commands = {
    data: `"${fxBin}" mcp call mcp_fixture_data '{"rows":50,"pad":100}' | jaq -c '{total, kept: [.items[] | select(.keep)] | length}'`,
    xsh: `"${capture}" "${node}" work_report.mjs | jaq -c '{exit_code, total: (.stdout | fromjson | .total), kept: (.stdout | fromjson | .items | map(select(.keep)) | length)}'`,
    deny: `"${fxBin}" mcp call mcp_fixture_touch '{"path":"touched.marker"}'`,
    echo: `"${fxBin}" mcp call mcp_fixture_echo '{"text":"resume-ok"}'`,
    slow: `"${node}" slow_tree.mjs | cat`,
  };
  const fx = await createFxHarness(fxBin, { scratchBase });
  const checks = {};
  const order = [
    ["toolbox-discovery", () => checkToolboxDiscovery(fx)],
    ["shell-mcp-filter", () => checkShellMcpFilter(fx, commands)],
    ["xsh-cli-composition", () => checkXshCliCompose(fx, commands)],
    ["nested-permission-direct", () => checkNestedPermission(fx, commands, "direct-denied")],
    ["nested-permission-toolbox-hidden", () => checkNestedPermission(fx, commands, "toolbox-hidden")],
    ["scout-no-shell", () => checkScoutNoShell(fx, root)],
    ["cancellation-nested-tree", () => checkCancellationNestedTree(fx, commands)],
    ["session-resume-composed", () => checkResumeComposed(fx, commands)],
  ];
  try {
    for (const [id, run] of order) {
      try {
        checks[id] = { ok: true, ...(await run()) };
      } catch (error) {
        checks[id] = { ok: false, error: String(error?.message ?? error) };
      }
    }
  } finally {
    await fx.close();
  }
  const failed = Object.entries(checks).filter(([, check]) => !check.ok).map(([id]) => id);
  return {
    ok: failed.length === 0,
    mode: "deterministic-loopback",
    live: false,
    fx: fxInfo,
    node: process.version,
    platform: process.platform + "-" + process.arch,
    checks,
    summary: { passed: order.length - failed.length, total: order.length, failed },
  };
}

async function main() {
  const [, , binary, rootArg] = process.argv;
  if (!binary) {
    process.stderr.write("usage: fx_checks.mjs FX_BINARY [REPO_ROOT]\n");
    process.exitCode = 2;
    return;
  }
  const report = await runFxChecks(binary, rootArg);
  console.log(JSON.stringify(report));
  process.exitCode = report.ok ? 0 : 1;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    await main();
  } catch (error) {
    process.stderr.write("fx_checks: " + String(error?.message ?? error) + "\n");
    process.exitCode = 1;
  }
}
