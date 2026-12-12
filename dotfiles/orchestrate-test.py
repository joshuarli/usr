#!/usr/bin/env python3
"""Structural policy tests for native and shared-bridge delegation."""
from collections import Counter
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
POLICY = json.loads((ROOT / "tools/policy/policy.generated.json").read_text())
TIERS = POLICY["tiers"]
HARNESSES = POLICY["harnesses"]
BRIDGE_ENABLED = HARNESSES["pi-subagent-bridge"]
NATIVE_CONTRACTS = {"opencode": "dotfiles/base/.config/opencode/AGENTS.md", "devin": "dotfiles/base/.config/devin/AGENTS.md",
                    "command-code": "dotfiles/base/.commandcode/AGENTS.md", "antigravity": "dotfiles/base/.gemini/config/AGENTS.md",
                    "copilot": "dotfiles/base/.copilot/copilot-instructions.md"}
NATIVE_LABELS = {"opencode": "OpenCode", "devin": "Devin", "command-code": "Command Code", "antigravity": "Antigravity", "copilot": "Copilot CLI"}


def read(path: str) -> str:
    return (ROOT / path).read_text()


def inline_code(text: str) -> list[str]:
    return [match for match in re.findall(r"`([^`\n]+)`", text) if isinstance(match, str)]


def parse_blocks(text: str, yaml: bool = False) -> dict[str, str]:
    if yaml:
        marker = re.compile(r"^# policy:(begin|end) ([a-z0-9-]+)$", re.MULTILINE)
        token = "# policy:"
    else:
        marker = re.compile(r"^<!-- policy:(begin|end) ([a-z0-9-]+) -->$", re.MULTILINE)
        token = "<!-- policy:"
    candidates = [line for line in text.splitlines() if token in line]
    matches = list(marker.finditer(text))
    if len(candidates) != len(matches):
        raise ValueError("malformed generated policy marker")
    blocks: dict[str, str] = {}
    active: str | None = None
    start: int | None = None
    for match in matches:
        kind, name = match.group(1), match.group(2)
        if not isinstance(kind, str) or not isinstance(name, str):
            raise ValueError("malformed generated policy marker")
        if kind == "begin":
            if active is not None or name in blocks:
                raise ValueError("duplicate or nested generated policy block: " + name)
            active = name
            start = match.end()
        else:
            if active != name:
                raise ValueError("unmatched generated policy block: " + name)
            blocks[name] = text[start:match.start()]
            active = None
            start = None
    if active is not None:
        raise ValueError("unclosed generated policy block: " + active)
    return blocks


def html_blocks(path: str) -> dict[str, str]:
    return parse_blocks(read(path))


def yaml_blocks(path: str) -> dict[str, str]:
    return parse_blocks(read(path), yaml=True)


def split_markdown_row(line: str) -> list[str]:
    return [cell.strip() for cell in line.strip().strip("|").split("|")]


def markdown_tables(text: str) -> list[list[dict[str, str]]]:
    tables = []
    lines = []
    for line in text.splitlines() + [""]:
        if line.startswith("|"):
            lines.append(line)
            continue
        if len(lines) >= 2:
            header = split_markdown_row(lines[0])
            rows: list[dict[str, str]] = []
            for row in lines[1:]:
                cells = split_markdown_row(row)
                if all(re.fullmatch(r":?-{3,}:?", cell) for cell in cells):
                    continue
                if len(cells) != len(header):
                    raise ValueError("generated Markdown table row width mismatch")
                rows.append({header[index]: cells[index] for index in range(len(header))})
            tables.append(rows)
        lines = []
    return tables


def plain(cell: str) -> str:
    return cell.replace("`", "").strip()


def route_segments(cell: str) -> list[tuple[str, str, str]]:
    if not inline_code(cell):
        return []
    routes: list[tuple[str, str, str]] = []
    for part in cell.split(";"):
        match = re.fullmatch(r"\s*([^`]+?)\s*`([^`]+)`\s*\(`([^`]+)`\)\s*", part)
        if not match:
            raise ValueError("malformed generated route: " + part)
        label, model, effort = match.groups()
        routes.append((label.strip().lower().replace(" ", "-"), model, effort))
    return routes


def policy_route(route: dict[str, str]) -> tuple[str, str, str]:
    model = route["model"]
    if route["executor"] == "pi":
        model = route["providerID"] + "/" + model
    return (route["executor"], model, route["effort"])


def yaml_fields(block: str) -> dict[str, str | list[str]]:
    fields: dict[str, str | list[str]] = {}
    current = None
    for line in block.strip().splitlines():
        if not line.strip() or line.startswith("# Generated"):
            continue
        if line.startswith("  - "):
            if current is None:
                raise ValueError("generated YAML list item without a key")
            items = fields[current]
            if not isinstance(items, list):
                raise ValueError("generated YAML list item after a scalar value")
            items.append(line[4:].strip())
            continue
        if line.startswith(" "):
            raise ValueError("unexpected generated YAML indentation: " + line)
        key, separator, value = line.partition(":")
        if not separator:
            raise ValueError("malformed generated YAML line: " + line)
        key = key.strip()
        value = value.strip()
        if value:
            fields[key] = value
            current = None
        else:
            fields[key] = []
            current = key
    return fields


class OrchestrateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = read("dotfiles/base/.agents/skills/orchestrate/SKILL.md")
        cls.skill_blocks = html_blocks("dotfiles/base/.agents/skills/orchestrate/SKILL.md")
        cls.pins_blocks = html_blocks("dotfiles/base/.agents/skills/orchestrate/references/pins.md")

    def block(self, name: str) -> str:
        labels: dict[str, str | tuple[str, ...]] = {**NATIVE_LABELS, "native-fallback": ("Claude Code", "Codex")}
        if name in labels:
            body = self.pins_blocks["native-parents"]
            found: list[str] = []
            value = labels[name]
            values: tuple[str, ...] = value if isinstance(value, tuple) else (value,)
            for label in values:
                match = re.search(r"(?ms)^\*\*" + re.escape(label) + r"[^\n]*.*?(?=^\*\*|\Z)", body)
                if match:
                    found.append(match.group(0).strip())
            return "\n\n".join(found)
        self.assertIn(name, self.skill_blocks)
        return self.skill_blocks[name]

    def assert_summary_identifiers(self, block: str, bridge_identifier: bool = False) -> None:
        if not BRIDGE_ENABLED:
            self.assertEqual(Counter(inline_code(block)), Counter(["god", *POLICY["bannedModels"]]))
            self.assertIn("native subagents directly", block)
            self.assertIn("bridge is disabled in harnesses.json", block)
            return
        expert = POLICY["rootRoutes"]["expert"]
        expected = Counter(TIERS)
        expected.update(["expert", "god"])
        if expert:
            expected.update([policy_route(expert[0])[1], expert[0]["effort"]])
        if HARNESSES["claude"]:
            expected.update(["opus", "xhigh"])
        expected.update(POLICY["bannedModels"])
        if bridge_identifier:
            expected.update(["pi-subagent-bridge"])
        self.assertEqual(Counter(inline_code(block)), expected)

    def assert_generated_route_table(self):
        blocks = html_blocks("tools/pi-subagent-bridge/README.md")
        tables = markdown_tables(blocks["routing-summary"])
        self.assertEqual(len(tables), 1)
        rows = tables[0]
        self.assertEqual([row["Tier"] for row in rows], TIERS)
        for row in rows:
            tier = row["Tier"]
            routes = POLICY["rootRoutes"][tier]
            self.assertEqual(route_segments(row["Primary"]), [policy_route(routes[0])] if routes else [])
            self.assertEqual(route_segments(row["Fallback (in order)"]), [policy_route(route) for route in routes[1:]])

    def assert_generated_pi_nesting_table(self):
        blocks = html_blocks("tools/pi-subagent-bridge/README.md")
        tables = markdown_tables(blocks["pi-nesting"])
        if not HARNESSES["pi"] or not HARNESSES["opencode-go"]:
            self.assertEqual(tables, [])
            return
        self.assertEqual(len(tables), 1)
        rows = tables[0]
        delegation = POLICY["nativePi"]["delegation"]
        self.assertEqual([row["Pi parent"].split()[0] for row in rows], list(delegation))
        for row in rows:
            tier = row["Pi parent"].split()[0]
            children = [child.strip() for child in row["Allowed nested child"].split(",")]
            self.assertEqual(children, delegation[tier])

    def test_generated_policy_blocks_exist_exactly_once(self):
        html_expectations = {
            "dotfiles/base/.agents/skills/orchestrate/SKILL.md": {
                "devin-entry", "routing-intro", "go-boundary", "expert-guidance", "coordinator-lanes", "devin-review", "nesting",
                "pin-check", "native-scope", "bridge",
            },
            "dotfiles/base/.agents/skills/orchestrate/references/pins.md": {"native-parents", "coordinator-lanes"},
            "dotfiles/base/.agents/instructions/AGENTS.md": {"delegation", "routing-advice", "shared-rules"},
            "dotfiles/base/.agents/instructions/lean.md": {"delegation", "shared-rules"},
            "tools/pi-subagent-bridge/README.md": {"routing-summary", "pi-nesting"},
            "docs/pi.md": {"routing-summary"},
            "docs/agent-setup.md": {"routing-summary", "capability-definitions", "capability-matrix", "capability-evidence"},
        }
        for path, expected in html_expectations.items():
            self.assertEqual(set(html_blocks(path)), expected, path)
        yaml_paths = []
        yaml_paths += ["dotfiles/base/.gemini/config/agents/" + pin["name"] + ".md" for pin in POLICY["antigravityDirect"]["tiers"].values()]
        yaml_paths += ["dotfiles/base/.copilot/agents/" + pin["name"] + ".agent.md" for pin in POLICY["copilotNative"].values()]
        yaml_paths += ["dotfiles/base/.commandcode/agents/" + pin["name"] + ".md" for pin in POLICY["commandNative"].values()]
        yaml_paths += ["dotfiles/base/.config/devin/agents/" + pin["name"] + ".md" for pin in POLICY["devinNative"].values()]
        for path in yaml_paths:
            self.assertEqual(set(yaml_blocks(path)), {"native-agent"}, path)

    def test_delegation_path_matches_bridge_switch(self):
        block = self.block("routing-intro")
        self.assert_summary_identifiers(block, bridge_identifier=any(POLICY["rootRoutes"].values()))
        if not BRIDGE_ENABLED:
            self.assertFalse(any(POLICY["rootRoutes"].values()))
            self.assertIn("Native subagents in every harness", block)
            self.assertIn("If a harness has no native subagent capability, the parent does the work", block)
            self.assertEqual(self.block("bridge").strip(), "")
            self.assertNotRegex(self.text, r"\bworker_(?:model_check|start|status|resume|steer|reply|handoff|cancel)\b")
            self.assertNotIn("pi-subagent-bridge scope-check", self.text)
            self.assertNotIn("Return to the bridge when capacity recovers", self.text)
            self.assertIn("native harness's configured depth", self.block("nesting"))
            self.assertIn("Pi's native subagent tool", self.block("go-boundary"))
            return
        for harness, label in NATIVE_LABELS.items():
            if HARNESSES[harness]:
                self.assertIn(label, block)
            else:
                self.assertNotIn(label, block)
        methods = ("worker_model_check", "worker_start", "worker_status", "worker_resume")
        paragraphs = re.split(r"\n\s*\n", self.text)
        self.assertTrue(any(all("`" + method + "`" in paragraph for method in methods) for paragraph in paragraphs))
        self.assertIn("`pi-subagent-bridge`", self.text)

    def test_generated_policy_has_distinct_root_and_native_domains(self):
        self.assertEqual(len(set(TIERS)), len(TIERS))
        self.assertEqual(set(POLICY["rootRoutes"]), set(TIERS))
        self.assertEqual(set(POLICY["nativePi"]["goModels"]), set(TIERS))
        self.assertEqual(set(POLICY["nativePi"]["devinModels"]), set(TIERS))
        for routes in POLICY["rootRoutes"].values():
            for route in routes:
                self.assertTrue(HARNESSES[route["executor"]])
                if route["executor"] == "pi":
                    self.assertTrue(HARNESSES[route["providerID"]])
        self.assertLessEqual(len(POLICY["rootRoutes"]["expert"]), 1)
        self.assertNotIn("antigravity", {route["executor"] for routes in POLICY["rootRoutes"].values() for route in routes})
        self.assertNotIn("god", POLICY["rootRoutes"])
        for family in POLICY["bannedModels"]:
            for routes in POLICY["rootRoutes"].values():
                self.assertTrue(all(route["model"] != family and not route["model"].startswith(family + "-")
                                    for route in routes))
        self.assert_generated_route_table()
        self.assert_generated_pi_nesting_table()
        self.assert_summary_identifiers(html_blocks("docs/pi.md")["routing-summary"])
        self.assert_summary_identifiers(html_blocks("docs/agent-setup.md")["routing-summary"])
        readme_summary = html_blocks("tools/pi-subagent-bridge/README.md")["routing-summary"]
        self.assert_summary_identifiers(readme_summary.split("\n\n", 1)[0])

    def test_direct_antigravity_models_require_an_availability_check(self):
        self.assertNotIn("Antigravity main:", read("dotfiles/base/.agents/instructions/AGENTS.md"))
        delegation = html_blocks("dotfiles/base/.gemini/config/AGENTS.md")["delegation"]
        direct = delegation.split("\n- ")[-1] if "Antigravity main:" in delegation else ""
        if not HARNESSES["antigravity"]:
            self.assertEqual(direct.strip(), "")
            self.assertEqual(self.block("antigravity"), "")
            return
        direct_models = POLICY["antigravityDirect"]
        for model in direct_models["models"]:
            self.assertIn("`" + model + "`", direct)
            self.assertNotIn(model, {route["model"] for routes in POLICY["rootRoutes"].values() for route in routes})
        expected = Counter([direct_models["main"]["model"], direct_models["main"]["effort"],
                            direct_models["god"]["model"], direct_models["god"]["effort"], "usr-*"])
        for pin in direct_models["tiers"].values():
            expected.update([pin["name"], pin["model"], pin["effort"]])
        expected.update(["pi-subagent-bridge", "model: flash/pro", "agy models"])
        expected.update(direct_models["models"])
        expected.update([direct_models["manualCarbon"]])
        self.assertEqual(Counter(inline_code(direct)), expected)
        block = self.block("antigravity")
        tables = markdown_tables(block)
        self.assertEqual(len(tables), 1)
        rows = tables[0]
        self.assertEqual(set(rows[0]), {"Tier", "Native agent", "Target model", "Target effort", "CLI selector"})
        self.assertEqual([row["Tier"] for row in rows], list(direct_models["tiers"]))
        for tier, pin in direct_models["tiers"].items():
            row = rows[list(direct_models["tiers"]).index(tier)]
            self.assertEqual(plain(row["Native agent"]), pin["name"])
            self.assertEqual(plain(row["Target model"]), pin["model"])
            self.assertEqual(plain(row["Target effort"]), pin["effort"])
            self.assertEqual(plain(row["CLI selector"]), pin["selector"])
            fields = yaml_fields(yaml_blocks("dotfiles/base/.gemini/config/agents/" + pin["name"] + ".md")["native-agent"])
            self.assertEqual(fields["model"], pin["selector"])
            self.assertEqual(fields["subagent"], "true")
            self.assertEqual(fields["mainAgent"], "false")
            self.assertNotIn(pin["model"], fields.values())
        for identifier in ("agy", "invoke_subagent", "usr-*"):
            self.assertIn("`" + identifier + "`", block)

    def test_orchestrate_uses_the_active_pin_check(self):
        if BRIDGE_ENABLED:
            self.assertIn("`worker_model_check`", self.block("pin-check"))
            self.assertIn("tools/pi-subagent-bridge/README.md", self.block("pin-check"))
        else:
            self.assertIn("Use the native tier mappings in [references/pins.md]", self.block("pin-check"))
            self.assertIn("worker tools are disabled", self.block("pin-check"))
            self.assertNotIn("`worker_model_check`", self.text)
        for table in markdown_tables(self.text):
            self.assertNotEqual(set(table[0]), {"Tier", "Primary", "Fallback (in order)"})
        self.assert_generated_route_table()

    def test_no_old_mcp_registration(self):
        codex = read("dotfiles/base/.codex/config.toml")
        section = re.search(r"(?ms)^\[mcp_servers\.pi-subagent-bridge\]\n(.*?)(?=^\[|\Z)", codex)
        if BRIDGE_ENABLED and HARNESSES["codex"]:
            if section is None:
                self.fail("missing pi-subagent-bridge MCP section")
            self.assertIn('command = "pi-subagent-bridge"', section.group(1))
            self.assertIn('"mcp"', section.group(1))
        else:
            self.assertIsNone(section, "disabled bridge must not be registered with Codex")
        self.assertNotIn("usr-opencode-worker", codex)
        opencode = json.loads(read("dotfiles/base/.config/opencode/opencode.json"))
        self.assertNotIn("pi-subagent-bridge", json.dumps(opencode.get("mcp", {})))
        self.assertNotIn("usr-opencode-worker", json.dumps(opencode))

    def test_native_subagents_cover_claude_code(self):
        block = self.block("native-fallback")
        if not HARNESSES["claude"]:
            self.assertNotIn("**Claude Code native subagents:**", block)
            return
        claude = block.split("**Codex native subagents:**")[0]
        mappings = re.findall(r"\b(scout|mechanic|worker|expert)\s*:\s*`([^`]+)`", claude)
        fallback = POLICY["nativeFallback"]
        self.assertEqual(set(fallback["claudeModels"]), set(fallback["tiers"]))
        expected = Counter((tier, fallback["claudeModels"][tier]) for tier in fallback["tiers"])
        self.assertEqual(Counter(mappings), expected)
        self.assertNotIn("expert", fallback["tiers"])
        self.assertNotIn("expert", fallback["claudeModels"])
        self.assertIn("expert", inline_code(claude))
        if BRIDGE_ENABLED:
            self.assertIn("`USR_DELEGATION=native`", claude)
            self.assertIn("pi-subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE", self.text)
            self.assertIn("pi-subagent-bridge scope-check --lane ID", self.text)
        else:
            self.assertIn("Use tier-matched native subagents directly", claude)
            self.assertIn("no bridge lane registration is needed", claude)
            self.assertIn("`opus` with `xhigh` effort", claude)
            self.assertNotIn("USR_DELEGATION", claude)
        for path in ("dotfiles/base/.agents/instructions/normal.claude.md", "dotfiles/base/.agents/instructions/lean.claude.md",
                     "dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md"):
            generated = html_blocks(path)["delegation"]
            if BRIDGE_ENABLED:
                self.assertIn("`USR_DELEGATION=native`", generated, path)
                self.assertRegex(generated, r"quota|exhaust", path)
            else:
                self.assertIn("native subagents directly", generated, path)
                self.assertIn("without bridge probes, fallback or lane registration", generated, path)
                self.assertNotIn("USR_DELEGATION", generated, path)
        settings = json.loads(read("dotfiles/base/.claude/settings.json"))
        pre_tool = [hook.get("command", "") for group in settings.get("hooks", {}).get("PreToolUse", []) for hook in group.get("hooks", [])]
        self.assertFalse([command for command in pre_tool if "tier-gate" in command], pre_tool)
        self.assertFalse((ROOT / "dotfiles/base/.local/bin/agent-tier-gate").exists())

    def test_native_subagents_cover_codex(self):
        block = self.block("native-fallback")
        if not HARNESSES["codex"]:
            self.assertNotIn("**Codex native subagents:**", block)
            return
        self.assertIn("**Codex native subagents:**", block)
        codex = block.split("**Codex native subagents:**", 1)[1]
        mappings = re.findall(r"\b(scout|mechanic|worker|expert|god)\s*:\s*`([^`]+)`\s*\(`([^`]+)`\)", codex)
        fallback = POLICY["nativeFallback"]
        self.assertEqual(set(fallback["codexModels"]), set(fallback["tiers"]))
        self.assertEqual(set(fallback["codexEfforts"]), set(fallback["tiers"]))
        native = POLICY["codexNative"]
        expected = Counter((tier, pin["model"], pin["effort"]) for tier, pin in native.items())
        self.assertEqual(Counter(mappings), expected)
        self.assertNotIn("expert", fallback["codexModels"])
        self.assertNotIn("god", fallback["codexModels"])
        for tier in fallback["tiers"]:
            self.assertEqual(native[tier], {"model": fallback["codexModels"][tier],
                                           "effort": fallback["codexEfforts"][tier]})
        if BRIDGE_ENABLED:
            self.assertIn("`USR_DELEGATION=native`", codex)
            self.assertIn("`expert` and `god` assignments always use these native lanes", codex)
        else:
            self.assertIn("Use tier-matched native subagents directly", codex)
            self.assertNotIn("USR_DELEGATION", codex)
        self.assertIn("If a configured pin is unavailable, report that lane unavailable", codex)
        self.assertIn("cybersecurity content filter stops a lane", codex)
        self.assertIn("fresh session on `gpt-6.3-astra`", codex)
        self.assertIn('`fork_turns="none"` with a self-contained brief', codex)
        self.assertIn("unspecified-child defaults", codex)
        self.assertIn("No hook gates native subagents", codex)
        for path in ("dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md"):
            self.assertIn("Codex native subagents", html_blocks(path)["delegation"])
            self.assertIn("unspecified-child defaults", html_blocks(path)["delegation"])

    def test_opencode_exception(self):
        block = self.block("opencode")
        if not HARNESSES["opencode"]:
            self.assertEqual(block, "")
            return
        policy = POLICY["opencode"]
        tables = markdown_tables(block)
        self.assertEqual(len(tables), 1)
        rows = tables[0]
        self.assertEqual(set(rows[0]), {"Tier", "Model", "Effort"})
        self.assertEqual({row["Tier"].split()[0]: plain(row["Model"]) for row in rows}, policy["models"])
        self.assertEqual({row["Tier"].split()[0]: plain(row["Effort"]) for row in rows}, policy["efforts"])
        self.assertIn("free", policy["models"]["scout"])
        for identifier in ("pi-subagent-bridge", "general", "explore", "shell", "edit"):
            self.assertIn("`" + identifier + "`", block)
        config = json.loads(read("dotfiles/base/.config/opencode/opencode.json"))
        agents = config["agents"]
        self.assertEqual(
            {tier: agents[tier]["model"] for tier in policy["efforts"]},
            {tier: policy["models"][tier] + "#" + policy["efforts"][tier] for tier in policy["efforts"]},
        )
        self.assertNotIn("god", agents)
        scout_rules = agents["scout"]["permissions"]
        denied = {(rule["action"], rule["effect"]) for rule in scout_rules}
        self.assertIn(("shell", "deny"), denied)
        self.assertIn(("edit", "deny"), denied)
        self.assertIn("OpenCode", html_blocks("dotfiles/base/.config/opencode/AGENTS.md")["delegation"])
        for path in ("dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md"):
            self.assertNotIn("OpenCode", html_blocks(path)["delegation"])

    def test_devin_native_agents_pin_swe21_variants(self):
        block = self.block("devin")
        if not HARNESSES["devin"]:
            self.assertEqual(block, "")
            return
        pins = POLICY["devinNative"]
        self.assertEqual(set(pins), set(TIERS))
        tables = markdown_tables(block)
        if HARNESSES["devin-free"]:
            self.assertEqual(len(tables), 1)
            rows = tables[0]
            self.assertEqual(set(rows[0]), {"Tier", "Native agent", "Model"})
            self.assertEqual([row["Tier"] for row in rows], list(pins))
        else:
            self.assertEqual(tables, [])
            self.assertIn("Fusion owns", block)
        for tier, pin in pins.items():
            if HARNESSES["devin-free"]:
                row = tables[0][list(pins).index(tier)]
                self.assertEqual(plain(row["Native agent"]), pin["name"])
                self.assertEqual(plain(row["Model"]), pin["model"])
            self.assertEqual(pin["name"], "usr-" + tier)
            self.assertEqual(pin["model"], "swe-2-1-max")
            content = yaml_blocks("dotfiles/base/.config/devin/agents/" + pin["name"] + ".md")
            fields = yaml_fields(content["native-agent"])
            self.assertEqual(fields, {"model": pin["model"]})
        for identifier in (("pi-subagent-bridge", "run_subagent", "subagent_explore", "subagent_general") if HARNESSES["devin-free"] else ("pi-subagent-bridge",)):
            self.assertIn("`" + identifier + "`", block)
        scout = read("dotfiles/base/.config/devin/agents/usr-scout.md")
        self.assertNotIn("  - exec\n", scout)
        self.assertNotIn("  - edit\n", scout)
        self.assertNotIn("  - write\n", scout)

    def test_copilot_native_pilot_has_required_pins_and_leaf_tools(self):
        directory = ROOT / "dotfiles/base/.copilot"
        pins = POLICY["copilotNative"]
        self.assertEqual(set(pins), set(TIERS))
        block = self.block("copilot")
        if not HARNESSES["copilot"]:
            self.assertEqual(block, "")
            return
        tables = markdown_tables(block)
        self.assertEqual(len(tables), 1)
        rows = tables[0]
        self.assertEqual(set(rows[0]), {"Tier", "Native agent", "Candidate model", "Effort"})
        self.assertEqual([row["Tier"] for row in rows], list(pins))
        self.assertNotIn("copilot", {route["executor"] for routes in POLICY["rootRoutes"].values() for route in routes})
        settings = json.loads((directory / "settings.json").read_text())
        self.assertNotEqual(settings["model"], "auto")
        self.assertFalse(settings["remoteExport"])
        self.assertEqual(settings["subagents"]["maxDepth"], 1)
        for tier, pin in pins.items():
            row = rows[list(pins).index(tier)]
            self.assertEqual(plain(row["Native agent"]), pin["name"])
            self.assertEqual(plain(row["Candidate model"]), pin["model"])
            self.assertEqual(plain(row["Effort"]), pin["effort"])
            self.assertEqual(pin["name"], "usr-" + tier)
            self.assertNotEqual(pin["model"].lower(), "auto")
            profile = (directory / "agents" / (pin["name"] + ".agent.md")).read_text()
            fields = yaml_fields(parse_blocks(profile, yaml=True)["native-agent"])
            self.assertEqual(fields, {
                "model": pin["model"],
                "reasoning-effort": pin["effort"],
                "model-policy": "required",
            })
            self.assertNotIn("reasoningEffort:", profile)
            self.assertNotIn("modelPolicy:", profile)
            self.assertIn("strict-tools-list: true", profile)
            self.assertIn("infer: false", profile)
            if tier == "scout":
                match = re.search(r"^tools:\s*(\[.*\])$", profile, re.MULTILINE)
                if match is None:
                    self.fail("missing scout tools for " + tier)
                self.assertEqual(json.loads(match.group(1)), ["read", "grep", "glob"])
        for identifier in ("task", "Auto"):
            self.assertIn(identifier, block)

    def test_command_code_native_agents_are_pinned(self):
        block = self.block("command-code")
        config = POLICY["commandNative"]
        self.assertEqual(set(config), set(TIERS) | {"pilot"})
        if not HARNESSES["command-code"]:
            self.assertEqual(block, "")
            self.assertNotIn("Command Code", self.text)
            for pin in config.values():
                content = yaml_blocks("dotfiles/base/.commandcode/agents/" + pin["name"] + ".md")
                expected = {"model": pin["model"]}
                if "effort" in pin:
                    expected["reasoningEffort"] = pin["effort"]
                self.assertEqual(yaml_fields(content["native-agent"]), expected)
            return
        tables = markdown_tables(block)
        self.assertEqual(len(tables), 1)
        rows = tables[0]
        self.assertEqual(set(rows[0]), {"Tier", "Native agent", "Model", "Effort"})
        self.assertEqual(len(rows), len(config))
        for row in rows:
            tier = "pilot" if "pilot" in row["Tier"] else row["Tier"].split()[0]
            self.assertIn(tier, config)
            pin = config[tier]
            self.assertEqual(plain(row["Native agent"]), pin["name"])
            self.assertEqual(plain(row["Model"]), pin["model"])
            if "effort" in pin:
                self.assertEqual(plain(row["Effort"]), pin["effort"])
            else:
                self.assertEqual(inline_code(row["Effort"]), [])
            content = yaml_blocks("dotfiles/base/.commandcode/agents/" + pin["name"] + ".md")
            expected = {"model": pin["model"]}
            if "effort" in pin:
                expected["reasoningEffort"] = pin["effort"]
            self.assertEqual(yaml_fields(content["native-agent"]), expected)
        scout_name = config["scout"]["name"]
        scout = read("dotfiles/base/.commandcode/agents/" + scout_name + ".md")
        tools_line = re.search(r"^tools:\s*(.+)$", scout, re.MULTILINE)
        if tools_line is None:
            self.fail("missing Command Code scout tools")
        tools = [tool.strip() for tool in tools_line.group(1).split(",")]
        self.assertEqual(tools, ["read_file", "read_directory", "grep", "glob"])
        self.assertNotIn("shell_command", tools)
        self.assertNotIn("edit_file", tools)
        for identifier in ("agent", "pi-subagent-bridge", "cmd --list-models", "/model", "agent_output"):
            self.assertIn("`" + identifier + "`", block)
        self.assertEqual("`scope-check --lane`" in block, BRIDGE_ENABLED)

    def test_global_rule(self):
        for path in ("dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md"):
            generated = html_blocks(path)["delegation"]
            if not HARNESSES["codex"]:
                self.assertIn("this harness is disabled in harnesses.json", generated)
            elif not BRIDGE_ENABLED:
                self.assertIn("native subagents directly", generated)
                self.assertIn("without bridge probes, fallback or lane registration", generated)
            elif any(POLICY["rootRoutes"].values()):
                self.assertIn("`pi-subagent-bridge`", generated)
            else:
                self.assertIn("blocked", generated)
            self.assertIn("`orchestrate`", generated)
            self.assertIn("`god`", generated)
            for family in POLICY["bannedModels"]:
                self.assertIn("`" + family + "`", generated)
            for label in NATIVE_LABELS.values():
                self.assertNotIn(label, generated)
        for harness, label in NATIVE_LABELS.items():
            generated = html_blocks(NATIVE_CONTRACTS[harness])["delegation"]
            if HARNESSES[harness]:
                self.assertIn(label, generated)
            else:
                self.assertIn("Delegation is blocked: this harness is disabled", generated)
            self.assertIn("disabled in harnesses.json" if not HARNESSES[harness] else "native", generated)
            self.assertNotIn("`pi-subagent-bridge` by default", generated)
        generated = html_blocks("dotfiles/base/.agents/instructions/AGENTS.md")["delegation"]
        if not BRIDGE_ENABLED and HARNESSES["codex"]:
            self.assertIn("Codex native subagents", generated)
            self.assertNotIn("admits only Pi", generated)
        elif HARNESSES["codex"] and any(POLICY["rootRoutes"].values()):
            self.assertIn("Codex native subagents always handle expert and god assignments", generated)
        else:
            self.assertIn("blocked", generated)


    def test_native_only_writer_scope_guards_ignore_the_bridge_switch(self):
        groups = (
            ("dotfiles/base/.gemini/config/agents", POLICY["antigravityDirect"]["tiers"], ".md"),
            ("dotfiles/base/.copilot/agents", POLICY["copilotNative"], ".agent.md"),
            ("dotfiles/base/.commandcode/agents", POLICY["commandNative"], ".md"),
            ("dotfiles/base/.config/devin/agents", POLICY["devinNative"], ".md"),
        )
        for directory, pins, extension in groups:
            for tier, pin in pins.items():
                path = directory + "/" + pin["name"] + extension
                guards = html_blocks(path)
                if tier == "scout":
                    self.assertNotIn("lane-guard", guards, path)
                    continue
                guard = guards["lane-guard"]
                self.assertNotRegex(read(path), r"(?i)\bpush\b", path)
                for field in ("assigned worktree", "base revision", "writable paths", "acceptance proof"):
                    self.assertIn(field, guard, path)
                self.assertIn("missing native scope", guard, path)
                self.assertNotIn("`pi-subagent-bridge", guard, path)
                self.assertNotIn("scope-check", guard, path)
                self.assertIn("ACCEPTANCE: not met", guard, path)
        scope = self.block("native-scope")
        self.assertIn("must push the reviewed lane branch before terminal handoff", scope)
        self.assertIn("never amend pre-existing commits", scope)
        self.assertIn("force-push", scope)
        if BRIDGE_ENABLED:
            self.assertIn("pi-subagent-bridge scope-check --lane ID", scope)
        else:
            for field in ("base revision", "writable paths", "acceptance proof", "stop conditions"):
                self.assertIn(field, scope)
            self.assertIn("git diff --check", scope)
            self.assertIn("untracked paths and the final branch", scope)
            self.assertNotIn("`pi-subagent-bridge", scope)

    def test_policy_claim_guidance(self):
        self.assertIn("make policy-claim", self.text)
        self.assertIn("make policy-release", self.text)
        self.assertIn("make policy-claims", self.text)
        self.assertIn("Before editing model policy", self.text)

    def test_coordinator_headless_lanes_routing(self):
        skill_block = self.skill_blocks["coordinator-lanes"]
        pins_block = self.pins_blocks["coordinator-lanes"]
        if not HARNESSES["antigravity"]:
            self.assertEqual(skill_block.strip(), "")
            self.assertEqual(pins_block.strip(), "")
            return
        for block in (skill_block, pins_block):
            self.assertIn("`gemini-4-neon-medium`", block)
            self.assertIn("Neon XHigh", block)
            self.assertIn("`god`", block)
            self.assertIn("docs/antigravity-native.md", block)
        self.assertIn("not a change to any harness's native subagent pins", skill_block)
        self.assertIn("agy -p", pins_block)
        self.assertIn("--dangerously-skip-permissions", pins_block)
        self.assertIn("requested <model>", pins_block)
        if HARNESSES["codex"]:
            self.assertIn("flagged for possible cybersecurity risk", skill_block)
            self.assertIn("codex exec", pins_block)
            self.assertIn("turn.failed", pins_block)
            self.assertIn("independent reviewer", skill_block)

if __name__ == "__main__":
    unittest.main()
