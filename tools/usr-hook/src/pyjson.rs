//! Byte-exact encoders for what the Python references print with `json.dumps`.

/// A JSON string as `json.dumps` writes it with the default `ensure_ascii=True`.
pub fn string(out: &mut String, value: &str) {
    out.push('"');
    for unit in value.encode_utf16() {
        match unit {
            0x22 => out.push_str("\\\""),
            0x5c => out.push_str("\\\\"),
            0x0a => out.push_str("\\n"),
            0x0d => out.push_str("\\r"),
            0x09 => out.push_str("\\t"),
            0x08 => out.push_str("\\b"),
            0x0c => out.push_str("\\f"),
            0x20..=0x7e => out.push(unit as u8 as char),
            _ => out.push_str(&format!("\\u{unit:04x}")),
        }
    }
    out.push('"');
}

/// `print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}))`.
pub fn additional_context(event: &str, text: &str) -> Vec<u8> {
    let mut out = String::from("{\"hookSpecificOutput\": {\"hookEventName\": ");
    string(&mut out, event);
    out.push_str(", \"additionalContext\": ");
    string(&mut out, text);
    out.push_str("}}\n");
    out.into_bytes()
}

/// Python's `repr(float)` for the finite, non-negative timestamps the hooks store.
pub fn float(value: f64) -> String {
    let text = format!("{value}");
    if text.contains('.') || text.contains('e') || text.contains("inf") || text.contains("NaN") {
        text
    } else {
        text + ".0"
    }
}

/// Python truthiness of a decoded JSON value.
pub fn truthy(value: &serde_json::Value) -> bool {
    match value {
        serde_json::Value::Null => false,
        serde_json::Value::Bool(flag) => *flag,
        serde_json::Value::Number(number) => number.as_f64() != Some(0.0),
        serde_json::Value::String(text) => !text.is_empty(),
        serde_json::Value::Array(items) => !items.is_empty(),
        serde_json::Value::Object(fields) => !fields.is_empty(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strings_match_python_ensure_ascii() {
        let mut out = String::new();
        string(&mut out, "a\"\\\n\u{7f}\u{e9}\u{1f600}\u{1}");
        assert_eq!(out, r#""a\"\\\n\u007f\u00e9\ud83d\ude00\u0001""#);
    }

    #[test]
    fn floats_match_python_repr() {
        assert_eq!(float(1764812345.0), "1764812345.0");
        assert_eq!(float(1764812345.25), "1764812345.25");
    }
}
