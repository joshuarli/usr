##! Typed readers over decoded JSON: Claude transcript records, hook log lines and the other documents the qualification journeys inspect.

## A decoded object's fields, empty for any other value.
export proc members(value: Any) -> Map[Any] {
  var found: Map[Any] = {}
  match value.require(Map[Any]) {
    Ok(object) => { found = object }
    Err(_) => {}
  }
  found
}

## A decoded array's elements, empty for any other value.
export proc items(value: Any) -> List[Any] {
  var found: List[Any] = []
  match value.require(List[Any]) {
    Ok(array) => { found = array }
    Err(_) => {}
  }
  found
}

## The value at steps inside value, or null when any step is missing.
export proc any_at(value: Any, steps: List[Any]) -> Any {
  json.get(value, steps, null)
}

## The string at steps, or null when the value there is not a string.
export proc str_at(value: Any, steps: List[Any]) -> Str? {
  var found: Str? = null
  match any_at(value, steps).require(Str) {
    Ok(text) => { found = text }
    Err(_) => {}
  }
  found
}

## The string at steps, or an empty string.
export proc text_at(value: Any, steps: List[Any]) -> Str {
  str_at(value, steps) ?? ""
}

## Whether the value is a JSON object.
export proc is_object(value: Any) -> Bool {
  match value.require(Map[Any]) {
    Ok(_) => { true }
    Err(_) => { false }
  }
}

## The object elements of the message content of a transcript record.
export proc blocks(record: Any) -> List[Any] {
  var found: List[Any] = []
  for block in items(any_at(record, ["message", "content"])) {
    if is_object(block) { found = found.push(block) }
  }
  found
}

## JSON truthiness: false for null, false, an empty string, zero and an empty array or object.
export proc truthy(value: Any) -> Bool {
  match value.require(Bool) {
    Ok(flag) => { return flag }
    Err(_) => {}
  }
  match value.require(Str) {
    Ok(text) => { return text != "" }
    Err(_) => {}
  }
  match value.require(Int) {
    Ok(number) => { return number != 0 }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(array) => { return array.len() > 0 }
    Err(_) => {}
  }
  match value.require(Map[Any]) {
    Ok(object) => { return object.len() > 0 }
    Err(_) => {}
  }
  false
}

## Text for a message: null as None, otherwise single quoted with backslash, newline and quote escaped.
export pure shown(value: Str?) -> Str {
  guard let text = value else { return "None" }
  let escaped = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("'", with: "\\'")
  f"'{escaped}'"
}

## The text without its leading whitespace.
export pure lstrip(text: Str) -> Str {
  rx"^\s+".replace(text, with: "")
}

## The records of a JSON Lines file, blank lines skipped.
export proc records(location: Path) -> Result[List[Any], Error] {
  var found: List[Any] = []
  for line in location.read_text()?.lines() {
    if line.trim() != "" { found = found.push(json.decode(line)?) }
  }
  Ok(found)
}
