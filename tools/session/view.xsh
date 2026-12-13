##! Typed reads of untrusted decoded JSON, shared by the session readers.

## The text of a decoded string, or null for any other value.
export proc string(value: Any) -> Str? {
  if value is Str {
    match value.require(Str) {
      Ok(text) => text
      Err(_) => null
    }
  } else { null }
}

## The members of a decoded object, or null for any other value.
export proc fields(value: Any) -> Map[Any]? {
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => null
    }
  } else { null }
}

## The elements of a decoded array, or no elements for any other value.
export proc elements(value: Any) -> List[Any] {
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(found) => found
      Err(_) => []
    }
  } else { [] }
}

## An integer value, or null for any other value.
export proc integer(value: Any) -> Int? {
  if value is Int {
    match value.require(Int) {
      Ok(number) => number
      Err(_) => null
    }
  } else { null }
}

## The member of a decoded object, or null when the value is not an object or lacks the key.
export proc member(value: Any, key: Str) -> Any {
  if let record = fields(value) { record.get(key) ?? null } else { null }
}

## The string member of a decoded object, or null.
export proc text_member(value: Any, key: Str) -> Str? {
  string(member(value, key))
}

## Whether a decoded value is the Boolean true.
export proc is_true(value: Any) -> Bool {
  if value is Bool { value == true } else { false }
}

## A name for a decoded value: its string, or the number's digits.
export proc name_of(value: Any) -> Str? {
  if let text = string(value) { return text }
  if let number = integer(value) { return f"{number}" }
  null
}

## Python truthiness of a decoded value.
export proc truthy(value: Any) -> Bool {
  if value == null { return false }
  if value is Bool { return value == true }
  if let text = string(value) { return text != "" }
  if let number = integer(value) { return number != 0 }
  if value is List[Any] { return !elements(value).is_empty() }
  if let record = fields(value) { return !record.is_empty() }
  true
}

## The first entry of a decoded array of objects whose member has a string value.
export proc first_text(records: List[Map[Any]], key: Str) -> Str? {
  for record in records {
    if let found = string(record.get(key) ?? null) { return found }
  }
  null
}

## The text Python's reader extracts from a content value: a string, the joined parts of a list, or the first text-like member.
export proc text_of(content: Any) -> Str {
  if let text = string(content) { return text }
  if content is List[Any] {
    let parts = [text_of(part) for part in elements(content)]
    return [part for part in parts if part != ""].join(separator: "\n")
  }
  if let record = fields(content) {
    for key in ["text", "content", "message"] {
      if let found = string(record.get(key) ?? null) { return found }
    }
  }
  ""
}
