##! sync_json_text against Python's json module: key order, member edits and `json.dumps(indent=2)` text, replayed from the corpus in fixtures/test_json_text/oracle.json that CPython produced.

use sync_json_text
use xsh_prepared as xp

const MODULE = "test_json_text"
const SAMPLES = "JsonTextTests.test_samples_render_as_python"
const RANDOM = "JsonTextTests.test_random_documents_render_as_python"
const FLAT = "JsonTextTests.test_flat_rendering_matches_json_dumps_defaults"
const INVALID = "JsonTextTests.test_invalid_documents_are_refused_like_python"
const EDITS = "JsonTextTests.test_member_edits_match_python_dict_order"

proc oracle(part: Str) -> Result[List[Any], Error] {
  Ok(json.read(fp"{xp.fixtures()?}/{MODULE}/oracle.json")?.require(Map[Any])?.get(part)?.require(List[Any])?)
}

proc field(row: Any, name: Str) -> Result[Str, Error] {
  Ok(row.require(Map[Any])?.get(name)?.require(Str)?)
}

proc render_pretty(text: Str, ascii: Bool) -> Result[Str, Error] {
  Ok(sync_json_text.render(sync_json_text.tokens(text)?, ascii)?)
}

proc renders(part: Str) -> Result[Unit, Error] {
  let rows = oracle(part)?
  xp.expect(rows.len() > 0, f"the oracle holds no {part} documents")?
  for row in rows {
    let text = field(row, "text")?
    xp.same(f"utf8 {text}", render_pretty(text, false)?, field(row, "utf8")?)?
    xp.same(f"ascii {text}", render_pretty(text, true)?, field(row, "ascii")?)?
  }
  Ok()
}

proc flat_rendering(c: xp.Case) -> Result[Unit, Error] {
  let rows = oracle("flat")?
  xp.expect(rows.len() > 0, "the oracle holds no flat documents")?
  for row in rows {
    let text = field(row, "text")?
    let found = sync_json_text.tokens(text)?
    xp.same(f"utf8 {text}", sync_json_text.render_flat(found, false)?, field(row, "utf8")?)?
    xp.same(f"ascii {text}", sync_json_text.render_flat(found, true)?, field(row, "ascii")?)?
  }
  Ok()
}

proc invalid_documents(c: xp.Case) -> Result[Unit, Error] {
  let rows = oracle("invalid")?
  xp.expect(rows.len() > 0, "the oracle holds no invalid documents")?
  for row in rows {
    let text = row.require(Str)?
    match sync_json_text.tokens(text) {
      Err(failure) => xp.has(f"refusing {text}", failure.message, "invalid JSON")?
      Ok(found) => match sync_json_text.render(found, false) {
        Ok(_) => xp.fail(f"{text} was accepted")?
        Err(failure) => xp.has(f"refusing {text}", failure.message, "invalid JSON")?
      }
    }
  }
  Ok()
}

proc member_edits(c: xp.Case) -> Result[Unit, Error] {
  let rows = oracle("edits")?
  xp.expect(rows.len() == 10, "the oracle does not hold the ten member edits")?
  for row in rows {
    let text = field(row, "text")?
    let action = field(row, "action")?
    let key = field(row, "key")?
    var found = sync_json_text.tokens(text)?
    if action == "remove" {
      found = sync_json_text.remove_member(found, 0, key)
    } else {
      found = sync_json_text.set_member(found, 0, key, sync_json_text.tokens(field(row, "value")?)?)
    }
    xp.same(f"{action} {key}", sync_json_text.render(found, false)?, field(row, "expected")?)?
  }
  Ok()
}

const CASES = [SAMPLES, RANDOM, FLAT, INVALID, EDITS]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "JsonTextTests.test_samples_render_as_python" => renders("samples")
    "JsonTextTests.test_random_documents_render_as_python" => renders("random")
    "JsonTextTests.test_flat_rendering_matches_json_dumps_defaults" => flat_rendering(c)
    "JsonTextTests.test_invalid_documents_are_refused_like_python" => invalid_documents(c)
    "JsonTextTests.test_member_edits_match_python_dict_order" => member_edits(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
