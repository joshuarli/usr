import { join } from "node:path";
import { shellOutput } from "./fx_harness.mjs";

const quote = value => "'" + String(value).replaceAll("'", "'\\''") + "'";
const firstJsonLine = text => {
  const line = String(text ?? "").split("\n").map(candidate => candidate.trim()).find(candidate => candidate.startsWith("{"));
  return line ?? "{}";
};
const readFileText = content => {
  const text = String(content ?? "");
  const match = /<content>\n([\s\S]*?)\n<\/content>/.exec(text);
  const body = match ? match[1] : text;
  return body.split("\n").map(line => line.replace(/^\d+\t/, "")).join("\n");
};

export function createFxBench({ binary, repoRoot }) {
  const node = process.execPath;
  const capture = join(repoRoot, "tools/code-mode/capture");
  const commands = {
    findTests: "find src -name '*.test.js'",
    grepTodos: "grep -rn TODO src --include='*.js' --exclude='*.test.js'",
    test: "sh test.sh",
    multiGrep: "grep -rn 'const base = LEGACY_ENDPOINT;' src",
    multiCount: "grep -rl LEGACY_ENDPOINT src | wc -l",
    diagnose: quote(node) + " tests/run.mjs",
    exploreComposed: `"${binary}" mcp call mcp_fixture_files '{"root":"src"}' | jaq -c '[.[] | select(.path | startswith("src/"))] as $f | {testFiles: ($f | map(select(.path | endswith(".test.js"))) | group_by(.path | split("/")[1]) | map({key: (.[0].path | split("/")[1]), value: length}) | from_entries), todos: ($f | map(select((.path | endswith(".js")) and ((.path | endswith(".test.js")) | not)) | .text | split("\\n") | map(select(contains("TODO"))) | length) | add // 0)}'`,
    testComposed: `"${capture}" sh test.sh | jaq -r '.stdout'`,
    multiComposed: `"${binary}" mcp call mcp_fixture_files '{"root":"src/handlers"}' | jaq -r '.[] | select(.text | contains("LEGACY_ENDPOINT")) | .path'`,
    diagnoseComposed: quote(node) + " tests/run.mjs | grep -E '^(not ok|  at )'",
  };
  const allCommands = Object.values(commands);
  const permission = {
    "*": "deny", read: "allow", edit: "allow", shell: "allow", bash: Object.fromEntries(allCommands.map(command => [command, "allow"])),
    toolbox: "deny", capability_search: "deny", skill: "deny", mcp_select_tool: "deny", subagent: "deny", web_fetch: "deny",
    mcp_fixture_echo: "allow", mcp_fixture_data: "allow", mcp_fixture_files: "allow", mcp_fixture_touch: "deny",
  };
  const editPairs = paths => paths.flatMap(path => [
    { name: "edit_file", args: { path, old_string: "import { ENDPOINT_V2 as LEGACY_ENDPOINT } from \"../endpoints.js\";", new_string: "import { ENDPOINT_V2 } from \"../endpoints.js\";" } },
    { name: "edit_file", args: { path, old_string: "const base = LEGACY_ENDPOINT;", new_string: "const base = ENDPOINT_V2;" } },
  ]);
  const shellStep = command => ({ calls: [{ name: "shell", args: { action: "run", command } }] });
  const readStep = path => ({ calls: [{ name: "read_file", args: { path } }] });
  const editSettingsTest = [
    () => readStep("config/settings.js"),
    previous => {
      const current = /TIMEOUT_MS = \d+;/.exec(readFileText(previous[0]))?.[0];
      if (!current) throw new Error("settings.js did not contain TIMEOUT_MS");
      return { calls: [{ name: "edit_file", args: { path: "config/settings.js", old_string: current, new_string: "TIMEOUT_MS = 30;" } }] };
    },
  ];
  const multiStep = (previous, memory) => {
    const paths = [...new Set(shellOutput(previous[0]).split("\n").map(line => line.trim()).filter(line => /^src\/handlers\/h\d+\.js$/.test(line)))].sort();
    if (paths.length !== 8) throw new Error("expected 8 handler paths, got " + paths.length);
    memory.edited = paths.length;
    return { calls: editPairs(paths) };
  };
  const plans = {
    conventional: {
      explore: [
        () => ({ calls: [shellStep(commands.findTests).calls[0], shellStep(commands.grepTodos).calls[0]] }),
        previous => {
          const testFiles = {};
          for (const name of shellOutput(previous[0]).split("\n").map(line => line.trim()).filter(Boolean)) {
            if (name.startsWith("src/") && name.endsWith(".test.js")) {
              const area = name.split("/")[1];
              testFiles[area] = (testFiles[area] ?? 0) + 1;
            }
          }
          const todos = shellOutput(previous[1]).split("\n").map(line => line.trim()).filter(line => /^src\/[^:]+:\d+:/.test(line)).length;
          return { text: JSON.stringify({ testFiles, todos }) };
        },
      ],
      "edit-test": [
        ...editSettingsTest,
        () => shellStep(commands.test),
        previous => ({ text: JSON.stringify({ result: /^PASS/m.test(shellOutput(previous[0])) ? "PASS" : "FAIL" }) }),
      ],
      "multi-edit": [
        () => shellStep(commands.multiGrep),
        (previous, memory) => {
          const lines = shellOutput(previous[0]).split("\n").map(line => line.trim()).filter(line => /^src\/[^:]+:\d+:/.test(line));
          const paths = [...new Set(lines.map(line => /^([^:]+):\d+:/.exec(line)?.[1]).filter(Boolean))].sort();
          memory.edited = paths.length;
          return { calls: editPairs(paths) };
        },
        () => shellStep(commands.multiCount),
        (previous, memory) => ({ text: JSON.stringify({ changed: Number(shellOutput(previous[0]).trim().split(/\s+/)[0]) === 0 ? memory.edited : -1 }) }),
      ],
      diagnose: [
        () => shellStep(commands.diagnose),
        (previous, memory) => {
          const output = shellOutput(previous[0]);
          memory.failing = Number(/^not ok (\d+)/m.exec(output)?.[1] ?? 0);
          memory.file = /^\s*at (\S+)/m.exec(output)?.[1] ?? "";
          return readStep(memory.file);
        },
        (previous, memory) => {
          const source = readFileText(previous[0]).split("\n");
          return { text: JSON.stringify({ case: memory.failing, file: memory.file, line: source.findIndex(line => line.includes("return hi - 1")) + 1 }) };
        },
      ],
      control: [
        () => readStep("VERSION"),
        previous => ({ text: JSON.stringify({ version: readFileText(previous[0]).trim().split("\n")[0].trim() }) }),
      ],
    },
    shellComposed: {
      explore: [
        () => shellStep(commands.exploreComposed),
        previous => ({ text: firstJsonLine(shellOutput(previous[0])) }),
      ],
      "edit-test": [
        ...editSettingsTest,
        () => shellStep(commands.testComposed),
        previous => ({ text: JSON.stringify({ result: /^PASS/m.test(shellOutput(previous[0])) ? "PASS" : "FAIL" }) }),
      ],
      "multi-edit": [
        () => shellStep(commands.multiComposed),
        multiStep,
        () => shellStep(commands.multiCount),
        (previous, memory) => ({ text: JSON.stringify({ changed: Number(shellOutput(previous[0]).trim().split(/\s+/)[0]) === 0 ? memory.edited : -1 }) }),
      ],
      diagnose: [
        () => shellStep(commands.diagnoseComposed),
        (previous, memory) => {
          const output = shellOutput(previous[0]);
          memory.failing = Number(/^not ok (\d+)/m.exec(output)?.[1] ?? 0);
          memory.file = /^\s*at (\S+)/m.exec(output)?.[1] ?? "";
          return readStep(memory.file);
        },
        (previous, memory) => {
          const source = readFileText(previous[0]).split("\n");
          return { text: JSON.stringify({ case: memory.failing, file: memory.file, line: source.findIndex(line => line.includes("return hi - 1")) + 1 }) };
        },
      ],
      control: [
        () => readStep("VERSION"),
        previous => ({ text: JSON.stringify({ version: readFileText(previous[0]).trim().split("\n")[0].trim() }) }),
      ],
    },
  };
  return {
    commands,
    permission,
    plans,
    plan(workloadId, arm) {
      const table = arm === "fx-conventional" ? plans.conventional : arm === "fx-shell-composed" ? plans.shellComposed : null;
      if (!table) throw new Error("unknown FX arm " + arm);
      const steps = table[workloadId];
      if (!steps) throw new Error("unknown FX workload " + workloadId);
      return steps;
    },
  };
}
