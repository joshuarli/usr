use xsh_test

type Verdict = {status: Str}

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/model-attest"
let python = process.which("python3")?
let sample = r"""{"harness": "antigravity", "requested_model": "gemini-4-neon-low", "observed_model": "gemini-4-neon-low", "requested_effort": "low", "observed_effort": "low", "probe_ok": true, "evidence": "verified host CLI receipt path (not fabricated)"}"""
let astra = r"""{"harness": "codex", "requested_model": "gpt-6.3-astra", "observed_model": "gpt-6.3-astra", "requested_effort": "EFFORT", "observed_effort": "EFFORT", "probe_ok": true, "evidence": "verified host CLI receipt path (not fabricated)"}"""
let adapter = r"""
import json
import sys
from pathlib import Path
from types import ModuleType

script = Path(sys.argv[1])
module = ModuleType("model_attest")
exec(compile(script.read_text(), str(script), "exec"), module.__dict__)
if sys.argv[2] == "evaluate":
    print(len(module.evaluate({**json.loads(sys.argv[3]), **json.loads(sys.argv[4])})))
else:
    print("true" if module.prohibited(sys.argv[3]) else "false")
"""

proc call(mode: Str, first: Str, second: Str = "{}") -> Result[Str, Error] {
  let result = xsh_test.exec([python.display(), "-I", "-B", "-c", adapter, script.display(), mode, first, second], source)?
  xsh_test.same_int(f"{mode} exit", result.code, 0)?
  Ok(result.out.trim())
}

proc problems(base: Str, change: Str) -> Result[Int, Error] {
  Ok(call("evaluate", base, change)?.parse_int() ?? -1)
}

proc blocked(label: Str, base: Str, change: Str) -> Result[Unit, Error] {
  xsh_test.expect(problems(base, change)? > 0, f"{label}: expected a blocked receipt for {change}")
}

proc passes(label: Str, base: Str, change: Str) -> Result[Unit, Error] {
  xsh_test.same_int(label, problems(base, change)?, 0)
}

proc attest(input: Str) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([python.display(), "-I", script.display()], source, input: input)
}

pure astra_sample(effort: Str) -> Str {
  astra.replace("EFFORT", with: effort)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "exact-match" => passes("sample", sample, "{}")
    "unobservable-and-alias-are-blocked" => {
      for change in [r"""{"observed_model": "flash"}""", r"""{"observed_effort": "unknown"}""",
                     r"""{"probe_ok": false}""", r"""{"evidence": ""}""", r"""{"observed_model": ""}"""] {
        blocked("unobservable", sample, change)?
      }
      Ok()
    }
    "worker-blocks-wrong-model-and-effort" => {
      for change in [r"""{"observed_model": "gemini-4-hydrogen-high"}""", r"""{"observed_model": "gemini-4-neon-high"}""",
                     r"""{"observed_effort": "high"}"""] {
        blocked("worker", sample, change)?
      }
      Ok()
    }
    "banned-families" => {
      for model in ["fable", "fable-5-2", "claude-fable-5-2", "anthropic/claude-fable-5-2", "gemini-4-carbon-high",
                    "gpt-6-astra", "openai/gpt-6.1-astra-high", "gpt-6.2-astra-low", "openai/gpt-6.1-terra-high"] {
        xsh_test.same(model, call("prohibited", model)?, "true")?
      }
      Ok()
    }
    "astra-63-receipts-still-require-exact-model-and-effort" => {
      for effort in ["medium", "high"] {
        let base = astra_sample(effort)
        passes(effort, base, "{}")?
        for change in [r"""{"observed_model": "gpt-6.2-sol"}""", r"""{"observed_model": "gpt-6.2-astra"}""",
                       r"""{"observed_effort": "low"}"""] {
          blocked(effort, base, change)?
        }
      }
      Ok()
    }
    "cli-fail-closed" => {
      let invalid = attest(sample.replace(r"""observed_model": "gemini-4-neon-low""", with: r"""observed_model": "gemini-4-carbon-high"""))?
      xsh_test.same_int("invalid exit", invalid.code, 1)?
      xsh_test.same("invalid status", json.decode(invalid.out)?.require(Verdict)?.status, "blocked")?
      let valid = attest(sample)?
      xsh_test.same_int("valid exit", valid.code, 0)?
      xsh_test.same("valid status", json.decode(valid.out)?.require(Verdict)?.status, "pass")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "exact-match", "unobservable-and-alias-are-blocked", "worker-blocks-wrong-model-and-effort", "banned-families",
  "astra-63-receipts-still-require-exact-model-and-effort", "cli-fail-closed",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
