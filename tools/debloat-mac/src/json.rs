use crate::model::{Atlas, BuildId, CollectorError, Disposition, Evidence, EvidenceKind, Kind, Record, Necessity, Control, Qualification};

fn esc(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

fn str_arr(v: &[String], out: &mut String) {
    out.push('[');
    for (i, s) in v.iter().enumerate() {
        if i > 0 { out.push(','); }
        esc(s, out);
    }
    out.push(']');
}

fn opt(v: &Option<String>, out: &mut String) {
    match v {
        Some(s) => esc(s, out),
        None => out.push_str("null"),
    }
}

fn record_json(r: &Record, out: &mut String) {
    out.push_str("{\"id\":");
    esc(&r.id, out);
    out.push_str(",\"kind\":");
    esc(r.kind.as_str(), out);
    out.push_str(",\"build\":");
    esc(&r.build.0, out);
    out.push_str(",\"location\":");
    esc(&r.location, out);
    out.push_str(",\"owning_bundle\":");
    opt(&r.owning_bundle, out);
    out.push_str(",\"purpose\":");
    opt(&r.purpose, out);
    out.push_str(",\"capabilities\":");
    str_arr(&r.capabilities, out);
    out.push_str(",\"edges\":[");
    for (i, e) in r.edges.iter().enumerate() {
        if i > 0 { out.push(','); }
        out.push_str("{\"kind\":");
        esc(e.kind.as_str(), out);
        out.push_str(",\"target\":");
        esc(&e.target, out);
        out.push_str(",\"evidence\":");
        esc(e.evidence.as_str(), out);
        out.push('}');
    }
    out.push_str("],\"evidence\":[");
    for (i, e) in r.evidence.iter().enumerate() {
        if i > 0 { out.push(','); }
        out.push_str("{\"kind\":");
        esc(e.kind.as_str(), out);
        out.push_str(",\"source\":");
        esc(&e.source, out);
        out.push_str(",\"detail\":");
        esc(&e.detail, out);
        out.push('}');
    }
    out.push_str("],\"necessity\":");
    esc(r.necessity.as_str(), out);
    out.push_str(",\"control\":");
    esc(r.control.as_str(), out);
    out.push_str(",\"qualification\":");
    esc(r.qualification.as_str(), out);
    out.push_str(",\"security\":");
    esc(&r.security, out);
    out.push_str(",\"disposition\":");
    esc(r.disposition.as_str(), out);
    out.push_str(",\"mechanism\":");
    opt(&r.mechanism, out);
    out.push_str(",\"qualified\":");
    out.push_str(if r.qualified { "true" } else { "false" });
    out.push('}');
}

pub fn atlas_json(a: &Atlas) -> String {
    let mut out = String::new();
    out.push_str("{\"build\":");
    esc(&a.build.0, &mut out);
    out.push_str(",\"records\":[");
    for (i, r) in a.records.iter().enumerate() {
        if i > 0 { out.push(','); }
        record_json(r, &mut out);
    }
    out.push_str("],\"errors\":[");
    for (i, e) in a.errors.iter().enumerate() {
        if i > 0 { out.push(','); }
        out.push_str("{\"path\":");
        esc(&e.path, &mut out);
        out.push_str(",\"error\":");
        esc(&e.error, &mut out);
        out.push('}');
    }
    out.push_str("]}");
    out
}

pub fn error_json(e: &CollectorError, mut out: &mut String) {
    out.push_str("{\"path\":");
    esc(&e.path, &mut out);
    out.push_str(",\"error\":");
    esc(&e.error, &mut out);
    out.push('}');
}

/// Minimal JSON parser sufficient for atlas roundtrip (objects, arrays,
/// strings, bools, null). Numbers are rejected: atlas format uses none.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Json {
    Null,
    Bool(bool),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>),
}

impl Json {
    pub fn get(&self, key: &str) -> Option<&Json> {
        if let Json::Obj(kv) = self {
            kv.iter().find(|(k, _)| k == key).map(|(_, v)| v)
        } else { None }
    }
    pub fn as_str(&self) -> Option<&str> {
        if let Json::Str(s) = self { Some(s) } else { None }
    }
    pub fn as_bool(&self) -> Option<bool> {
        if let Json::Bool(b) = self { Some(*b) } else { None }
    }
    pub fn as_arr(&self) -> Option<&[Json]> {
        if let Json::Arr(v) = self { Some(v) } else { None }
    }
}

pub fn parse_json(input: &str) -> Result<Json, String> {
    let mut p = Parser { b: input.as_bytes(), pos: 0 };
    p.ws();
    let v = p.value()?;
    p.ws();
    if p.pos != p.b.len() {
        return Err(format!("trailing input at byte {}", p.pos));
    }
    Ok(v)
}

struct Parser<'a> { b: &'a [u8], pos: usize }

impl<'a> Parser<'a> {
    fn ws(&mut self) {
        while self.pos < self.b.len() && matches!(self.b[self.pos], b' ' | b'\t' | b'\n' | b'\r') {
            self.pos += 1;
        }
    }
    fn peek(&self) -> Option<u8> { self.b.get(self.pos).copied() }
    fn expect(&mut self, c: u8) -> Result<(), String> {
        if self.peek() == Some(c) { self.pos += 1; Ok(()) } else { Err(format!("expected '{}' at byte {}", c as char, self.pos)) }
    }
    fn value(&mut self) -> Result<Json, String> {
        match self.peek() {
            Some(b'{') => self.object(),
            Some(b'[') => self.array(),
            Some(b'"') => Ok(Json::Str(self.string()?)),
            Some(b't') => { self.lit("true")?; Ok(Json::Bool(true)) }
            Some(b'f') => { self.lit("false")?; Ok(Json::Bool(false)) }
            Some(b'n') => { self.lit("null")?; Ok(Json::Null) }
            _ => Err(format!("unexpected byte at {}", self.pos)),
        }
    }
    fn lit(&mut self, s: &str) -> Result<(), String> {
        if self.b.len() - self.pos >= s.len() && &self.b[self.pos..self.pos + s.len()] == s.as_bytes() {
            self.pos += s.len(); Ok(())
        } else { Err(format!("bad literal at {}", self.pos)) }
    }
    fn object(&mut self) -> Result<Json, String> {
        self.expect(b'{')?;
        self.ws();
        let mut kv = Vec::new();
        if self.peek() == Some(b'}') { self.pos += 1; return Ok(Json::Obj(kv)); }
        loop {
            self.ws();
            let k = self.string()?;
            self.ws();
            self.expect(b':')?;
            self.ws();
            let v = self.value()?;
            kv.push((k, v));
            self.ws();
            match self.peek() {
                Some(b',') => { self.pos += 1; }
                Some(b'}') => { self.pos += 1; break; }
                _ => return Err(format!("expected ',' or '}}' at {}", self.pos)),
            }
        }
        Ok(Json::Obj(kv))
    }
    fn array(&mut self) -> Result<Json, String> {
        self.expect(b'[')?;
        self.ws();
        let mut v = Vec::new();
        if self.peek() == Some(b']') { self.pos += 1; return Ok(Json::Arr(v)); }
        loop {
            self.ws();
            v.push(self.value()?);
            self.ws();
            match self.peek() {
                Some(b',') => { self.pos += 1; }
                Some(b']') => { self.pos += 1; break; }
                _ => return Err(format!("expected ',' or ']' at {}", self.pos)),
            }
        }
        Ok(Json::Arr(v))
    }
    fn string(&mut self) -> Result<String, String> {
        self.expect(b'"')?;
        let mut out = String::new();
        loop {
            match self.peek() {
                None => return Err("unterminated string".into()),
                Some(b'"') => { self.pos += 1; break; }
                Some(b'\\') => {
                    self.pos += 1;
                    match self.peek() {
                        Some(b'"') => out.push('"'),
                        Some(b'\\') => out.push('\\'),
                        Some(b'n') => out.push('\n'),
                        Some(b'r') => out.push('\r'),
                        Some(b't') => out.push('\t'),
                        Some(b'u') => {
                            self.pos += 1;
                            let hex = &self.b[self.pos..std::cmp::min(self.pos + 4, self.b.len())];
                            if hex.len() != 4 { return Err("bad \\u escape".into()); }
                            let cp = u32::from_str_radix(std::str::from_utf8(hex).map_err(|_| "bad hex".to_string())?, 16)
                                .map_err(|_| "bad hex".to_string())?;
                            out.push(char::from_u32(cp).ok_or("bad codepoint")?);
                            self.pos += 4;
                            continue;
                        }
                        _ => return Err(format!("bad escape at {}", self.pos)),
                    }
                    self.pos += 1;
                }
                Some(c) => {
                    // UTF-8 passthrough: take one full sequence.
                    let start = self.pos;
                    let len = if c < 0x80 { 1 } else if c >= 0xF0 { 4 } else if c >= 0xE0 { 3 } else { 2 };
                    self.pos += len.min(self.b.len() - start);
                    out.push_str(std::str::from_utf8(&self.b[start..self.pos]).map_err(|_| "bad utf8".to_string())?);
                }
            }
        }
        Ok(out)
    }
}

pub fn atlas_from_json(s: &str) -> Result<Atlas, String> {
    let root = parse_json(s)?;
    let build = root.get("build").and_then(Json::as_str).ok_or("missing build")?.to_string();
    let mut records = Vec::new();
    for r in root.get("records").and_then(Json::as_arr).ok_or("missing records")? {
        records.push(record_from_json(r)?);
    }
    let mut errors = Vec::new();
    for e in root.get("errors").and_then(Json::as_arr).unwrap_or(&[]) {
        errors.push(CollectorError {
            path: e.get("path").and_then(Json::as_str).ok_or("error missing path")?.to_string(),
            error: e.get("error").and_then(Json::as_str).ok_or("error missing message")?.to_string(),
        });
    }
    let mut atlas = Atlas { build: BuildId(build), records, errors };
    atlas.sorted_mut();
    Ok(atlas)
}

fn record_from_json(r: &Json) -> Result<Record, String> {
    let id = r.get("id").and_then(Json::as_str).ok_or("record missing id")?.to_string();
    let kind = Kind::parse(r.get("kind").and_then(Json::as_str).ok_or("record missing kind")?).ok_or("bad kind")?;
    let build = BuildId(r.get("build").and_then(Json::as_str).ok_or("record missing build")?.to_string());
    let location = r.get("location").and_then(Json::as_str).unwrap_or("").to_string();
    let mut capabilities = Vec::new();
    if let Some(arr) = r.get("capabilities").and_then(Json::as_arr) {
        for c in arr { capabilities.push(c.as_str().unwrap_or("").to_string()); }
    }
    let mut edges = Vec::new();
    if let Some(arr) = r.get("edges").and_then(Json::as_arr) {
        for e in arr {
            edges.push(crate::model::Edge {
                kind: crate::model::EdgeKind::parse(e.get("kind").and_then(Json::as_str).unwrap_or(""))
                    .unwrap_or(crate::model::EdgeKind::Alias),
                target: e.get("target").and_then(Json::as_str).unwrap_or("").to_string(),
                evidence: EvidenceKind::parse(e.get("evidence").and_then(Json::as_str).unwrap_or("unknown"))
                    .unwrap_or(EvidenceKind::Unknown),
            });
        }
    }
    let mut evidence = Vec::new();
    if let Some(arr) = r.get("evidence").and_then(Json::as_arr) {
        for e in arr {
            evidence.push(Evidence {
                kind: EvidenceKind::parse(e.get("kind").and_then(Json::as_str).unwrap_or("unknown")).unwrap_or(EvidenceKind::Unknown),
                source: e.get("source").and_then(Json::as_str).unwrap_or("").to_string(),
                detail: e.get("detail").and_then(Json::as_str).unwrap_or("").to_string(),
            });
        }
    }
    let disp = Disposition::parse(r.get("disposition").and_then(Json::as_str).ok_or("record missing disposition")?).ok_or("bad disposition")?;
    Ok(Record {
        id, kind, build, location,
        necessity: Necessity::parse(r.get("necessity").and_then(Json::as_str).unwrap_or("unknown")).unwrap_or(Necessity::Unknown),
        control: Control::parse(r.get("control").and_then(Json::as_str).unwrap_or("unknown")).unwrap_or(Control::Unknown),
        qualification: Qualification::parse(r.get("qualification").and_then(Json::as_str).unwrap_or("unverified")).unwrap_or(Qualification::Unverified),
        owning_bundle: r.get("owning_bundle").and_then(Json::as_str).map(str::to_string),
        purpose: r.get("purpose").and_then(Json::as_str).map(str::to_string),
        capabilities,
        edges,
        evidence,
        security: r.get("security").and_then(Json::as_str).unwrap_or("unknown").to_string(),
        disposition: disp,
        mechanism: r.get("mechanism").and_then(Json::as_str).map(str::to_string),
        qualified: r.get("qualified").and_then(Json::as_bool).unwrap_or(false),
    })
}


/// Escape a string as a JSON string literal (quotes included).
pub fn json_escape(s: &str) -> String {
    let mut out = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('\"');
    out
}
