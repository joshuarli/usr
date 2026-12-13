##! Typed access to decoded JSON values, with the messages the campaign record reports.

use errors
use pyjson

## A failure of the input, which the command reports with exit status 2.
export proc invalid(message: Str) -> Error {
  errors.CampaignError.Invalid(message)
}

## The member of an object, or null when it is absent.
export pure member(owner: Map[Any], key: Str) -> Any {
  let missing: Any = null
  owner.get(key) ?? missing
}

## The value as an object.
export proc as_object(value: Any, what: Str) -> Result[Map[Any], Error] {
  match value.require(Map[Any]) {
    Ok(table) => Ok(table)
    Err(_) => Err(invalid(what + " must be an object"))
  }
}

## The value as an array.
export proc as_list(value: Any, what: Str) -> Result[List[Any], Error] {
  match value.require(List[Any]) {
    Ok(items) => Ok(items)
    Err(_) => Err(invalid(what + " must be an array"))
  }
}

## The value as a string.
export proc as_str(value: Any, what: Str) -> Result[Str, Error] {
  match value.require(Str) {
    Ok(text) => Ok(text)
    Err(_) => Err(invalid(what + " must be a string"))
  }
}

## The value as an integer; a boolean or a float is not one.
export proc as_int(value: Any, what: Str) -> Result[Int, Error] {
  match value.require(Int) {
    Ok(whole) => Ok(whole)
    Err(_) => Err(invalid(what + " must be an integer"))
  }
}

## The value as a boolean.
export proc as_bool(value: Any, what: Str) -> Result[Bool, Error] {
  match value.require(Bool) {
    Ok(flag) => Ok(flag)
    Err(_) => Err(invalid(what + " must be a boolean"))
  }
}

## The value as a list of strings.
export proc as_str_list(value: Any, what: Str) -> Result[List[Str], Error] {
  let items = as_list(value, what)?
  var checked: List[Str] = []
  for position in range(items.len()) {
    match items[position].require(Str) {
      Ok(text) => { checked = checked.push(text) }
      Err(_) => { return Err(invalid(what + " entry " + f"{position}" + " must be a string")) }
    }
  }
  Ok(checked)
}

## Whether a failure is invalid input, the failure the commands report as exit status 2.
export proc is_invalid(failure: Error) -> Bool {
  match failure {
    errors.CampaignError.Invalid {..} => true
    else => false
  }
}

## The string at a key, or null when the member is absent or not a string.
export proc opt_str_field(owner: Map[Any], key: Str) -> Str? {
  match member(owner, key).require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

## The integer at a key, or null when the member is absent or not an integer.
export proc strict_int(value: Any) -> Int? {
  match value.require(Int) {
    Ok(whole) => whole
    Err(_) => null
  }
}

## The number at a key as a float, or null when it is not an integer or float (booleans are not numbers).
export proc number_of(value: Any) -> Float? {
  match value.require(Float) {
    Ok(real) => real
    Err(_) => match value.require(Int) {
      Ok(whole) => whole.float()
      Err(_) => null
    }
  }
}

## Whether the value is null.
export pure is_null(value: Any) -> Bool {
  value == null
}

## The value is a finite number when it is a float that is not NaN or infinite.
export pure finite(value: Float) -> Bool {
  value == value and value - value == 0.0
}
