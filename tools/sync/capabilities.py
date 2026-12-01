#!/usr/bin/env python3
"""Report lifecycle capabilities that an enabled harness has not demonstrated."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
STATUSES = frozenset({"verified", "manual", "unverified", "unsupported"})


class InventoryError(Exception):
    pass


def read_json(path: Path) -> Any:
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        raise InventoryError(f"cannot read {path}: {error}") from error
    except UnicodeError as error:
        raise InventoryError(f"{path} is not UTF-8: {error}") from error
    try:
        return json.loads(text)
    except json.JSONDecodeError as error:
        raise InventoryError(f"invalid JSON in {path}: {error}") from error


def load(policy_path: Path, switches_path: Path) -> tuple[list[dict[str, Any]], dict[str, bool]]:
    policy = read_json(policy_path)
    switches = read_json(switches_path)
    if not isinstance(policy, dict) or not isinstance(policy.get("capabilities"), list):
        raise InventoryError("policy snapshot has no capability inventory")
    if not isinstance(switches, dict) or not all(isinstance(value, bool) for value in switches.values()):
        raise InventoryError("harnesses.json must map every harness to a boolean")
    # This feature switch is not a harness and has no per-harness capability row.
    switches = {name: enabled for name, enabled in switches.items() if name != "pi-subagent-bridge"}
    capabilities = policy["capabilities"]
    for capability in capabilities:
        if not isinstance(capability, dict):
            raise InventoryError("capability entry must be an object")
        if not isinstance(capability.get("id"), str) or not isinstance(capability.get("label"), str):
            raise InventoryError("capability entry needs an id and label")
        status = capability.get("status")
        if not isinstance(status, dict) or set(status) != set(switches):
            raise InventoryError(f"capability {capability['id']} does not cover every harness")
        if any(value not in STATUSES for value in status.values()):
            raise InventoryError(f"capability {capability['id']} has an invalid status")
        evidence = capability.get("evidence", {})
        if evidence is None:
            evidence = {}
        if not isinstance(evidence, dict):
            raise InventoryError(f"capability {capability['id']} has malformed evidence")
        for harness, value in status.items():
            if value != "verified":
                continue
            check = evidence.get(harness)
            if not isinstance(check, str) or not check:
                raise InventoryError(f"capability {capability['id']} marks a harness verified without a named check")
        for harness in evidence:
            if harness not in status:
                raise InventoryError(f"capability {capability['id']} names an unknown harness in evidence")
    return capabilities, switches


def unverified(capabilities: list[dict[str, Any]], switches: dict[str, bool]) -> list[str]:
    lines: list[str] = []
    for harness, enabled in switches.items():
        if not enabled:
            continue
        labels = [capability["label"] for capability in capabilities
                  if capability["status"][harness] == "unverified"]
        if labels:
            lines.append(f"{harness}: unverified {', '.join(labels)}")
    return lines


def main() -> int:
    parser = argparse.ArgumentParser(
        prog="capabilities",
        description="Inspect the generated harness lifecycle capability inventory.",
        epilog="Examples:\n  capabilities --doctor\n  capabilities --json",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--policy", type=Path, default=ROOT / "tools/policy/policy.generated.json")
    parser.add_argument("--switches", type=Path, default=ROOT / "harnesses.json")
    parser.add_argument("--doctor", action="store_true", help="print one warning line per enabled harness with unverified capabilities")
    parser.add_argument("--json", action="store_true", help="print the inventory as JSON")
    options = parser.parse_args()
    capabilities, switches = load(options.policy, options.switches)
    if options.json:
        print(json.dumps({"capabilities": capabilities, "harnesses": switches,
                          "unverified": unverified(capabilities, switches)}, indent=2))
        return 0
    lines = unverified(capabilities, switches)
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except InventoryError as error:
        print(f"capabilities: {error}", file=sys.stderr)
        raise SystemExit(1) from error
