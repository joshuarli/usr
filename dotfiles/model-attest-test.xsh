use xsh_test

type Verdict = {status: Str, reasons: List[Str]}

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/model-attest"
let sample = r"""{"harness": "antigravity", "requested_model": "gemini-4-neon-low", "observed_model": "gemini-4-neon-low", "requested_effort": "low", "observed_effort": "low", "probe_ok": true, "evidence": "verified host CLI receipt path (not fabricated)"}"""
let astra = r"""{"harness": "codex", "requested_model": "gpt-6.3-astra", "observed_model": "gpt-6.3-astra", "requested_effort": "EFFORT", "observed_effort": "EFFORT", "probe_ok": true, "evidence": "verified host CLI receipt path (not fabricated)"}"""

proc attest(input: Str, argv: List[Str] = []) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([script.display(), @argv], source, input: input)
}

proc merged(base: Str, change: Str) -> Result[Str, Error] {
  var record = json.decode(base)?.require(Map[Any])?
  let overlay = json.decode(change)?.require(Map[Any])?
  for {key, value} in overlay { record = record.set(key, value) }
  Ok(json.encode(record)?)
}

proc verdict(base: Str, change: Str) -> Result[Verdict, Error] {
  let result = attest(merged(base, change)?)?
  xsh_test.expect(result.code == 0 or result.code == 1, f"exit {result.code}: {result.err}")?
  let decoded = json.decode(result.out)?.require(Verdict)?
  xsh_test.same_int("exit matches status", result.code, if decoded.status == "pass" { 0 } else { 1 })?
  Ok(decoded)
}

proc problems(base: Str, change: Str) -> Result[Int, Error] {
  Ok(verdict(base, change)?.reasons.len())
}

proc blocked(label: Str, base: Str, change: Str) -> Result[Unit, Error] {
  xsh_test.expect(problems(base, change)? > 0, f"{label}: expected a blocked receipt for {change}")
}

proc passes(label: Str, base: Str, change: Str) -> Result[Unit, Error] {
  xsh_test.same_int(label, problems(base, change)?, 0)
}

proc prohibited(model: Str) -> Result[Bool, Error] {
  let change = json.encode({requested_model: model, observed_model: model})?
  Ok("requested model is prohibited" in verdict(sample, change)?.reasons)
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
    "helium-scout-exact-model-and-effort" => {
      let helium = sample.replace("gemini-4-neon-low", with: "gemini-helium-low")
      passes("helium low", helium, "{}")?
      for change in [r"""{"observed_model": "gemini-4-hydrogen-low"}""", r"""{"observed_model": "gemini-helium-high"}""",
                     r"""{"observed_effort": "medium"}"""] {
        blocked("helium scout", helium, change)?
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
        xsh_test.expect(prohibited(model)?, f"{model}: expected a prohibited model")?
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
    "reports-every-reason-in-order-as-sorted-json" => {
      let change = r"""{"requested_model": "fable", "observed_model": "other", "observed_effort": "high", "probe_ok": 1, "evidence": " "}"""
      let result = attest(merged(sample, change)?)?
      xsh_test.same_int("exit", result.code, 1)?
      xsh_test.same("stdout", result.out, r"""{"reasons": ["missing evidence", "requested model is prohibited", "model identity mismatch", "effective reasoning effort mismatch", "successful bounded real-tool probe not attested"], "status": "blocked"}""" + "\n")
    }
    "invalid-input-and-usage-fail-closed" => {
      let object = attest("[]")?
      xsh_test.same_int("array exit", object.code, 1)?
      xsh_test.same("array stdout", object.out, r"""{"reasons": ["attestation must be a JSON object"], "status": "blocked"}""" + "\n")?
      let garbage = attest("not json")?
      xsh_test.same_int("garbage exit", garbage.code, 1)?
      xsh_test.same("garbage stdout", garbage.out, r"""{"status":"blocked","reasons":["invalid JSON attestation"]}""" + "\n")?
      let usage = attest(sample, ["extra"])?
      xsh_test.same_int("usage exit", usage.code, 2)?
      xsh_test.same("usage stdout", usage.out, "")?
      xsh_test.same("usage stderr", usage.err, "usage: model-attest < receipt.json\n")?
      for flag in ["-h", "--help"] {
        let help = attest("", [flag])?
        xsh_test.same_int(flag, help.code, 0)?
        xsh_test.has(flag, help.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr\n")?
        xsh_test.same(flag, help.err, "")?
      }
      let separator = attest(sample, ["--"])?
      xsh_test.same_int("separator exit", separator.code, 2)
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "exact-match", "unobservable-and-alias-are-blocked", "helium-scout-exact-model-and-effort", "worker-blocks-wrong-model-and-effort", "banned-families",
  "astra-63-receipts-still-require-exact-model-and-effort", "cli-fail-closed", "reports-every-reason-in-order-as-sorted-json",
  "invalid-input-and-usage-fail-closed",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
