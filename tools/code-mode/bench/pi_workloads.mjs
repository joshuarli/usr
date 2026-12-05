import { isDeepStrictEqual } from "node:util";

export const ARMS = ["conventional", "hybrid", "only"];
export const DIRECT_TOOLS = ["read", "bash", "edit", "write"];

const WORDS = ["route", "session", "token", "cache", "limit", "retry", "parse", "audit", "queue", "batch", "merge", "split",
  "render", "layout", "theme", "focus", "scroll", "modal", "toast", "badge", "format", "slug", "hash", "chunk", "debounce",
  "memo", "clone", "diff", "patch", "schema", "trace", "metric"];
const AREAS = ["api", "core", "ui", "util"];
const TESTS_PER_AREA = { api: 3, core: 2, ui: 2, util: 1 };
const HANDLERS = 8;
const LEGACY_IMPORT = 'import { ENDPOINT_V2 as LEGACY_ENDPOINT } from "../endpoints.js";';
const MIGRATED_IMPORT = 'import { ENDPOINT_V2 } from "../endpoints.js";';
const FAILING_CASE = 57;
const CASES = 80;
const CLAMP_LINES = ["// clamp keeps a value inside [lo, hi]", "export function clamp(n, lo, hi) {", "  if (n < lo) return lo;",
  "  if (n > hi) return hi - 1;", "  return n;", "}", ""];
export const CLAMP_BUG_LINE = 4;
const SETTINGS = ["// service defaults", "export const RETRIES = 3;", "export const TIMEOUT_MS = 10;",
  "export const REGION = \"eu-west\";", "export const VERBOSE = false;", ""].join("\n");
const VERSION = "2026.12.4+7f3a91c";

const generator = seed => () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296;

export function snapshot() {
  const rand = generator(20261204);
  const files = {};
  AREAS.forEach((area, areaIndex) => {
    WORDS.slice(areaIndex * 8, areaIndex * 8 + 8).forEach((word, index) => {
      const lines = ["// " + area + "/" + word + ": generated fixture module", "export function " + word + "(input) {"];
      const body = 16 + Math.floor(rand() * 10);
      for (let line = 0; line < body; line++) lines.push("  const v" + line + " = input." + word + line + " ?? " + Math.floor(rand() * 1000) + ";");
      const todos = Math.floor(rand() * 4);
      for (let todo = 0; todo < todos; todo++) lines.splice(2 + Math.floor(rand() * body), 0, "  // TODO(" + word + "): tighten handling of case " + todo);
      lines.push("  return input;", "}", "");
      files["src/" + area + "/" + word + ".js"] = lines.join("\n");
      if (index < TESTS_PER_AREA[area]) {
        const test = ["import { " + word + " } from \"./" + word + ".js\";", "", "export const cases = [{ name: \"" + word + " passes input through\", run: () => " + word + "({}) }];"];
        if (rand() < 0.5) test.push("// TODO(test): cover " + word + " failure paths");
        files["src/" + area + "/" + word + ".test.js"] = test.concat("").join("\n");
      }
    });
  });
  for (let index = 0; index < HANDLERS; index++) {
    files["src/handlers/h" + index + ".js"] = ["// handler h" + index, LEGACY_IMPORT, "const base = LEGACY_ENDPOINT;",
      "export function h" + index + "(req) { return fetchJson(base + \"/h" + index + "\", req); }", ""].join("\n");
  }
  files["src/endpoints.js"] = "export const ENDPOINT_V2 = \"https://api.example.test/v2\";\n";
  files["src/core/clamp.js"] = CLAMP_LINES.join("\n");
  files["config/settings.js"] = SETTINGS;
  files["VERSION"] = VERSION + "\n";
  files["package.json"] = "{ \"type\": \"module\", \"private\": true }\n";
  files["test.sh"] = ["#!/bin/sh", "cp config/settings.js .test-seen",
    "v=$(sed -n 's/^export const TIMEOUT_MS = \\([0-9]*\\);$/\\1/p' config/settings.js)",
    "if [ \"${v:-0}\" -ge 30 ]; then echo \"PASS timeout=$v\"; else echo \"FAIL timeout=$v, need at least 30\"; exit 1; fi", ""].join("\n");
  const cases = [];
  for (let index = 1; index <= CASES; index++) {
    const lo = Math.floor(rand() * 10);
    const hi = lo + 10 + Math.floor(rand() * 90);
    cases.push(index === FAILING_CASE ? [hi + 100, lo, hi] : [lo + Math.floor(rand() * (hi - lo + 1)) - (index % 5 === 0 ? 3 : 0), lo, hi]);
  }
  files["tests/run.mjs"] = ["import { clamp } from \"../src/core/clamp.js\";", "const cases = " + JSON.stringify(cases) + ";", "let failed = 0;",
    "cases.forEach(([n, lo, hi], index) => {", "  const want = Math.min(Math.max(n, lo), hi);", "  const got = clamp(n, lo, hi);",
    "  const label = \"clamp(\" + n + \", \" + lo + \", \" + hi + \")\";",
    "  if (got === want) console.log(\"ok \" + (index + 1) + \" - \" + label);",
    "  else { failed++; console.log(\"not ok \" + (index + 1) + \" - \" + label + \": expected \" + want + \", got \" + got); console.log(\"  at src/core/clamp.js\"); }",
    "});", "console.log(\"# pass \" + (cases.length - failed));", "console.log(\"# fail \" + failed);", "process.exit(failed ? 1 : 0);", ""].join("\n");
  for (let index = 0; index < 6; index++) {
    files["docs/note" + index + ".md"] = "# Note " + index + "\n\nTODO: expand this note.\n";
  }
  files["docs/migration.md"] = "# Migration\n\nThe LEGACY_ENDPOINT name is retired in favour of ENDPOINT_V2.\n";
  return files;
}

const lines = text => text.split("\n").filter(line => line.length > 0);

function expectedAnswer(id, files) {
  const names = Object.keys(files);
  if (id === "explore") {
    const testFiles = {};
    for (const name of names) {
      const match = /^src\/([^/]+)\/.*\.test\.js$/.exec(name);
      if (match) testFiles[match[1]] = (testFiles[match[1]] ?? 0) + 1;
    }
    let todos = 0;
    for (const name of names) if (/^src\/.*\.js$/.test(name) && !name.endsWith(".test.js")) todos += lines(files[name]).filter(line => line.includes("TODO")).length;
    return { testFiles, todos };
  }
  if (id === "edit-test") return { result: "PASS" };
  if (id === "multi-edit") return { changed: HANDLERS };
  if (id === "diagnose") return { case: FAILING_CASE, file: "src/core/clamp.js", line: CLAMP_BUG_LINE };
  return { version: VERSION };
}

function expectedTree(id, files) {
  const tree = { ...files };
  if (id === "edit-test") {
    tree["config/settings.js"] = SETTINGS.replace("TIMEOUT_MS = 10;", "TIMEOUT_MS = 30;");
    tree[".test-seen"] = tree["config/settings.js"];
  }
  if (id === "multi-edit") {
    for (let index = 0; index < HANDLERS; index++) {
      const name = "src/handlers/h" + index + ".js";
      tree[name] = tree[name].replace(LEGACY_IMPORT, MIGRATED_IMPORT).replace("LEGACY_ENDPOINT", "ENDPOINT_V2");
    }
  }
  return tree;
}

function diffTree(expected, actual, workloadId) {
  const problems = [];
  for (const name of Object.keys(expected)) {
    if (!(name in actual)) problems.push("missing " + name);
    else if (actual[name] !== expected[name]) {
      if (workloadId === "multi-edit" && /^src\/handlers\/h\d+\.js$/.test(name)) {
        const importLine = /^\s*import\s*\{\s*ENDPOINT_V2\s*\}\s*from\s*(['"])\.\.\/endpoints\.js\1\s*;?\s*$/;
        const actualLines = lines(actual[name]);
        const imports = actualLines.filter(line => importLine.test(line));
        if (imports.length === 1 && isDeepStrictEqual(actualLines.filter(line => !importLine.test(line)),
          lines(expected[name]).filter(line => line !== MIGRATED_IMPORT))) continue;
      }
      problems.push("wrong content " + name);
    }
  }
  for (const name of Object.keys(actual)) if (!(name in expected)) problems.push("unexpected " + name);
  return problems;
}

export function parseAnswer(text) {
  const candidates = String(text ?? "").split("\n").map(line => line.trim()).filter(line => line.startsWith("{")).reverse();
  for (const candidate of candidates) {
    try { return JSON.parse(candidate); } catch {}
  }
  return undefined;
}

const node = JSON.stringify(process.execPath);
const bashCall = command => ({ name: "bash", args: { command } });
const script = code => ({ calls: [{ name: "codemode", args: { code } }] });
const jsonLine = text => (String(text).split("\n").find(line => line.trim().startsWith("{")) ?? "{}").trim();
const finish = text => ({ text });
const codemodePlan = code => [() => script(code), prev => finish(jsonLine(prev[0]))];
const grepLines = (text, pattern) => String(text).split("\n").map(line => line.trim()).filter(line => pattern.test(line));

export const WORKLOADS = [
  {
    id: "explore",
    title: "repository exploration with filtered output",
    prompt: "Count the *.test.js files under src per area (the directory directly under src) and the TODO comment lines in the non-test .js files under src. Reply with only one JSON line: {\"testFiles\":{\"<area>\":<count>},\"todos\":<number>}.",
    minOps: { bash: 1 },
    allowedErrors: 0,
    plan: arm => arm === "conventional" ? [
      () => ({ calls: [bashCall("find src -name '*.test.js' | sort"), bashCall("grep -rn TODO src --include='*.js' --exclude='*.test.js'")] }),
      prev => {
        const testFiles = {};
        for (const name of grepLines(prev[0], /^src\/.*\.test\.js$/)) testFiles[name.split("/")[1]] = (testFiles[name.split("/")[1]] ?? 0) + 1;
        return finish(JSON.stringify({ testFiles, todos: grepLines(prev[1], /^src\/[^:]+:\d+:/).length }));
      }] : codemodePlan([
      "const [found, todo] = await Promise.all([tools.bash({ command: \"find src -name '*.test.js' | sort\" }),",
      "  tools.bash({ command: \"grep -rn TODO src --include='*.js' --exclude='*.test.js'\" })]);",
      "const testFiles = {};",
      "for (const name of found.output.split('\\n').filter(Boolean)) { const area = name.split('/')[1]; testFiles[area] = (testFiles[area] ?? 0) + 1; }",
      "return JSON.stringify({ testFiles, todos: todo.output.split('\\n').filter(Boolean).length });"].join("\n")),
  },
  {
    id: "edit-test",
    title: "dependent read, edit and test",
    prompt: "Raise TIMEOUT_MS to 30 in config/settings.js, then run sh test.sh and report its result. Reply with only one JSON line: {\"result\":\"PASS\"} or {\"result\":\"FAIL\"}.",
    minOps: { read: 1, edit: 1, bash: 1 },
    allowedErrors: 0,
    plan: arm => arm === "conventional" ? [
      () => ({ calls: [{ name: "read", args: { path: "config/settings.js" } }] }),
      prev => ({ calls: [{ name: "edit", args: { path: "config/settings.js", edits: [{ oldText: /TIMEOUT_MS = \d+;/.exec(prev[0])?.[0] ?? "", newText: "TIMEOUT_MS = 30;" }] } }] }),
      () => ({ calls: [bashCall("sh test.sh")] }),
      prev => finish(JSON.stringify({ result: /^PASS/m.test(prev[0]) ? "PASS" : "FAIL" })),
    ] : codemodePlan([
      "const source = await tools.read({ path: 'config/settings.js' });",
      "const current = /TIMEOUT_MS = \\d+;/.exec(source)[0];",
      "await tools.edit({ path: 'config/settings.js', edits: [{ oldText: current, newText: 'TIMEOUT_MS = 30;' }] });",
      "const run = await tools.bash({ command: 'sh test.sh' });",
      "return JSON.stringify({ result: run.exit_code === 0 && /^PASS/m.test(run.output) ? 'PASS' : 'FAIL' });"].join("\n")),
  },
  {
    id: "multi-edit",
    title: "same edit across several files",
    prompt: "Remove the LEGACY_ENDPOINT import alias wherever it appears under src and use the directly imported ENDPOINT_V2 instead. Preserve handler behavior, leave docs unchanged, and confirm no LEGACY_ENDPOINT references remain under src. Reply with only one JSON line: {\"changed\":<number of files edited>}.",
    minOps: { edit: HANDLERS, bash: 1 },
    allowedErrors: 0,
    plan: arm => arm === "conventional" ? [
      () => ({ calls: [bashCall("grep -rn 'const base = LEGACY_ENDPOINT;' src")] }),
      (prev, memory) => {
        const hits = grepLines(prev[0], /^src\/[^:]+:\d+:/);
        memory.edited = hits.length;
        return { calls: hits.map(line => {
          const [, path, text] = /^([^:]+):\d+:(.*)$/.exec(line);
          return { name: "edit", args: { path, edits: [
            { oldText: LEGACY_IMPORT, newText: MIGRATED_IMPORT }, { oldText: text, newText: text.replace("LEGACY_ENDPOINT", "ENDPOINT_V2") },
          ] } };
        }) };
      },
      () => ({ calls: [bashCall("grep -rl LEGACY_ENDPOINT src | wc -l")] }),
      (prev, memory) => finish(JSON.stringify({ changed: Number(/\d+/.exec(prev[0])?.[0] ?? -1) === 0 ? memory.edited : -1 })),
    ] : codemodePlan([
      "const hits = (await tools.bash({ command: 'grep -rn \"const base = LEGACY_ENDPOINT;\" src' })).output.split('\\n').filter(Boolean);",
      "const edits = hits.map(line => { const [, path, text] = /^([^:]+):\\d+:(.*)$/.exec(line); return { path, text }; });",
      "await Promise.all(edits.map(({ path, text }) => tools.edit({ path, edits: [" +
        JSON.stringify({ oldText: LEGACY_IMPORT, newText: MIGRATED_IMPORT }) + ", { oldText: text, newText: text.replace('LEGACY_ENDPOINT', 'ENDPOINT_V2') }] })));",
      "const left = (await tools.bash({ command: 'grep -rl LEGACY_ENDPOINT src | wc -l' })).output.trim();",
      "return JSON.stringify({ changed: Number(left) === 0 ? edits.length : -1 });"].join("\n")),
  },
  {
    id: "diagnose",
    title: "failure diagnosis from a failing command",
    prompt: "The test suite fails. Run it with node tests/run.mjs, find the failing case and the line in the source file that causes it, and change nothing. Reply with only one JSON line: {\"case\":<number>,\"file\":\"<path>\",\"line\":<number>}.",
    minOps: { bash: 1, read: 1 },
    allowedErrors: 1,
    plan: arm => arm === "conventional" ? [
      () => ({ calls: [bashCall(node + " tests/run.mjs")] }),
      (prev, memory) => {
        memory.failing = Number(/^not ok (\d+)/m.exec(prev[0])?.[1] ?? 0);
        memory.file = /^\s*at (\S+)/m.exec(prev[0])?.[1] ?? "";
        return { calls: [{ name: "read", args: { path: memory.file } }] };
      },
      (prev, memory) => finish(JSON.stringify({ case: memory.failing, file: memory.file, line: String(prev[0]).split("\n").findIndex(line => line.includes("return hi - 1")) + 1 })),
    ] : codemodePlan([
      "const run = await tools.bash({ command: " + JSON.stringify(node + " tests/run.mjs") + " });",
      "const failing = run.output.split('\\n').filter(line => /^not ok /.test(line));",
      "const file = /^\\s*at (\\S+)/m.exec(run.output)[1];",
      "const source = (await tools.read({ path: file })).split('\\n');",
      "return JSON.stringify({ case: Number(/^not ok (\\d+)/.exec(failing[0])[1]), file, line: source.findIndex(line => line.includes('return hi - 1')) + 1 });"].join("\n")),
  },
  {
    id: "control",
    title: "one-tool control",
    prompt: "Read the file VERSION and reply with only one JSON line: {\"version\":\"<its contents>\"}.",
    minOps: { read: 1 },
    allowedErrors: 0,
    plan: arm => arm === "conventional" ? [
      () => ({ calls: [{ name: "read", args: { path: "VERSION" } }] }),
      prev => finish(JSON.stringify({ version: String(prev[0]).trim().split("\n")[0].trim() })),
    ] : codemodePlan("return JSON.stringify({ version: (await tools.read({ path: 'VERSION' })).trim() });"),
  },
];

export function expectedFor(workload) {
  return expectedAnswer(workload.id, snapshot());
}

const withoutEmptyAreas = answer => answer?.testFiles && typeof answer.testFiles === "object"
  ? { ...answer, testFiles: Object.fromEntries(Object.entries(answer.testFiles).filter(([, count]) => count !== 0)) }
  : answer;

export function evaluate(workload, observed, { live = false } = {}) {
  const files = snapshot();
  const reasons = diffTree(expectedTree(workload.id, files), observed.tree, workload.id).map(problem => "files: " + problem);
  const answer = parseAnswer(observed.answerText);
  if (!isDeepStrictEqual(withoutEmptyAreas(answer), expectedAnswer(workload.id, files))) {
    reasons.push("answer: expected " + JSON.stringify(expectedAnswer(workload.id, files)) + " got " + JSON.stringify(answer ?? null));
  }
  if (live) {
    if (!Object.values(observed.ops).some(count => count > 0)) reasons.push("operations: no tool ran, so the answer was not derived");
  } else {
    for (const [tool, minimum] of Object.entries(workload.minOps)) {
      if ((observed.ops[tool] ?? 0) < minimum) reasons.push("operations: " + tool + " ran " + (observed.ops[tool] ?? 0) + " times, expected at least " + minimum);
    }
  }
  if (observed.errors > workload.allowedErrors) reasons.push("errors: " + observed.errors + " failed calls, allowed " + workload.allowedErrors);
  return reasons;
}
