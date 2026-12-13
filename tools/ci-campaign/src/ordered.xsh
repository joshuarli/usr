##! JSON documents printed in the order their members were added, as Python's dict prints them.

use pyjson

## One member of an object being built.
export type Member = {key: Str, value: List[pyjson.Token]}

## An object member.
export pure member(key: Str, value: List[pyjson.Token]) -> Member {
  Member(key: key, value: value)
}

## An object whose members keep the order given.
export pure object(members: List[Member]) -> List[pyjson.Token] {
  var found = [pyjson.Token(kind: "{", text: "{")]
  var first = true
  for entry in members {
    if !first {
      found += [pyjson.Token(kind: ",", text: ",")]
    }
    first = false
    found += [pyjson.str_token(entry.key), pyjson.Token(kind: ":", text: ":")]
    found += entry.value
  }
  found += [pyjson.Token(kind: "}", text: "}")]
  found
}

## An array.
export pure array(items: List[List[pyjson.Token]]) -> List[pyjson.Token] {
  var found = [pyjson.Token(kind: "[", text: "[")]
  var first = true
  for item in items {
    if !first {
      found += [pyjson.Token(kind: ",", text: ",")]
    }
    first = false
    found += item
  }
  found += [pyjson.Token(kind: "]", text: "]")]
  found
}

## A string.
export pure text(value: Str) -> List[pyjson.Token] {
  [pyjson.str_token(value)]
}

## A string or null.
export pure maybe_text(value: Str?) -> List[pyjson.Token] {
  if value == null {
    [pyjson.null_token()]
  } else {
    [pyjson.str_token(value)]
  }
}

## An integer.
export pure whole(value: Int) -> List[pyjson.Token] {
  [pyjson.int_token(value)]
}

## A float.
export pure real(value: Float) -> List[pyjson.Token] {
  [pyjson.float_token(value)]
}

## A float or null.
export pure maybe_real(value: Float?) -> List[pyjson.Token] {
  if value == null {
    [pyjson.null_token()]
  } else {
    [pyjson.float_token(value)]
  }
}

## A boolean.
export pure flag(value: Bool) -> List[pyjson.Token] {
  [pyjson.bool_token(value)]
}

## An array of strings.
export pure strings(values: List[Str]) -> List[pyjson.Token] {
  array([text(item) for item in values])
}

## A decoded value whose objects list their keys in sorted order.
export proc decoded(value: Any) -> Result[List[pyjson.Token], Error] {
  pyjson.tokens_of(value)
}

## The document as 'json.dumps(value, indent=2)' prints it.
export proc dumps(found: List[pyjson.Token]) -> Result[Str, Error] {
  pyjson.render_indent(found)
}

## The document as a decoded value.
export proc parsed(found: List[pyjson.Token]) -> Result[Any, Error] {
  pyjson.parse(pyjson.render_default(found)?)
}
