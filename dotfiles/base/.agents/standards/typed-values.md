+++
name = "typed-values"
summary = "Closed sets and domain values are typed: text is parsed into enums and records once at the boundary, and no decision reads free-form strings, error messages or stderr."

[[trigger]]
paths = ["*", "!*.md", "!*.txt", "!*.rst", "!*.json", "!*.jsonl", "!*.log", "!*.csv", "!*.tsv", "!*.svg", "!*.snap", "!*.lock", "!*.toml", "!*.yml", "!*.yaml"]
content = ['(==|!=)\s*["\x27]', '["\x27]\s*(==|!=)', '^\s*["\x27]\S*["\x27]\s*(=>|->)', '\bcase\s+["\x27]\S+["\x27]\s*:', '\b(in|not in)\s*[\[(]\s*["\x27]', '\b(includes|contains|startswith|endswith|starts_with|ends_with|hasPrefix|hasSuffix)\(\s*["\x27]', '\b(e|err|error|exc|ex|failure)\.(message|msg|stderr|output|description)\b', '\bstr\(\s*(e|err|error|exc|ex)\s*\)', '\.Error\(\)', '\b(e|err|error)\.to_string\(\)', '\.stderr\b', '\b(kind|type|status|state|severity|level|mode|profile|format|category|action|op|role|rule|id)\s*:\s*(Str|str|string|String|&str)\b']

[examples]
match = [{ path = "tools/lint/src/main.xsh", text = "type Finding = {id: Str, severity: Str}\n" }, { path = "src/fetch.rs", text = "if err.to_string().contains(\"timed out\") {\n" }, { path = "tools/run.py", text = "if \"not found\" in str(exc):\n" }, { path = "src/cli.ts", text = "if (mode === \"strict\") {\n" }, { path = "tools/check.xsh", text = "if result.stderr != \"\" {\n" }]
skip = [{ path = "src/x.rs", text = "let total = a + b;\n" }, { path = "docs/errors.md", text = "if err.to_string().contains(\"x\") {\n" }, { path = "fixtures/out.json", text = "{\"severity\": \"error\"}\n" }]
+++

# Typed Values

A value from a closed set, or a decision about an outcome, is a type the compiler checks, not a string a typo or a reworded message can silently change. The method for designing those types is the `make-invalid-states-unrepresentable` skill; this standard is the rule the gate applies.

## Code

- **Closed sets are enums or sum types.** Rule IDs, severities, statuses, kinds, modes, profiles, formats, commands, platforms and states are variants, matched exhaustively. A record field holding one of them has the enum type, never `Str`, `str` or `String`. A list of allowed strings checked at runtime is the same closed set written as text; make it the enum.
- **Parse at the edge, render at the edge.** CLI flags, config, environment, wire formats and file contents become typed values once, where they enter, and an unknown value fails there with a typed error naming it. Strings come back only at output: JSON, text, logs, protocol. Interior code passes the typed value.
- **Decode structured data into declared records,** not untyped maps, `Any` or `Value` walked by string keys across the program. Keep the loose form at the boundary that reads it.
- **No decision reads free-form text.** Never branch on an error message, `stderr`, a log line, an exception's string form, or human-readable output. Match the error's type, variant, code or a structured field. When an owned producer only offers text, give it a typed error or a machine-readable mode (see `owned-tools`) rather than matching the text.
- **Unavoidable foreign text has one adapter.** When a third-party tool has no machine-readable output (`--json`, porcelain, exit codes) and you must parse its text, one boundary function converts it to a typed value or typed error, fails loudly on text it does not recognise, and a fixture test pins the exact text it depends on.
- **Distinct identifiers get distinct types** where swapping them is plausible: IDs, digests, versions, paths, URLs. Do not wrap a string that has no rule and no plausible mix-up.
- **Tests assert types, variants and fields.** Assert a full message only where the text is itself the contract, such as CLI output or golden files.

**The test:** could a typo in a string literal or a reworded error message change what the program does without a type error or a failing test?

**Report:** the closed sets you typed, the boundary where each is parsed and rendered, and any foreign-text adapter with the fixture that pins it.

## Adoption

Find closed sets carried as strings (fields named kind, status, severity, mode and the like typed as strings; runtime lists of allowed literals) and decisions on error or output text (`.message`, `stderr`, `str(exc)`, `err.Error()`, `to_string().contains`), and convert each to the typed form above, one module per change.
