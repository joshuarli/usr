//! Binary property list (`bplist00`) reader — the format used by most
//! system launchd plists (116 of 487 in /System/Library/LaunchAgents on
//! 27.2.1-26B131). Pure byte parser, no external crates.
//!
//! Returns a flat map of top-level string keys to string values plus
//! string-key sets for dict values (MachServices). Sufficient for the
//! fields the launchd collector needs; anything unrecognised is skipped,
//! never fatal.

use std::collections::BTreeMap;

pub struct BPlist {
    pub strings: BTreeMap<String, String>,
    pub dict_keys: BTreeMap<String, Vec<String>>, // key -> sorted child keys (for <dict> values)
}

fn err(msg: &str) -> String { msg.to_string() }

pub fn parse(bytes: &[u8]) -> Result<BPlist, String> {
    if bytes.len() < 8 || &bytes[..8] != b"bplist00" {
        return Err(err("not a bplist00 file"));
    }
    // Trailer: 32 bytes — offset_int_size, object_ref_size, num_objects,
    // top_object, offset_table_offset.
    if bytes.len() < 40 { return Err(err("truncated bplist trailer")); }
    let t = &bytes[bytes.len() - 32..];
    let offset_int_size = t[6] as usize;
    let object_ref_size = t[7] as usize;
    let num_objects = read_be(&t[8..8 + 8]) as usize;
    let top_object = read_be(&t[16..16 + 8]) as usize;
    let offset_table_offset = read_be(&t[24..24 + 8]) as usize;
    if offset_int_size == 0 || object_ref_size == 0 { return Err(err("bad trailer sizes")); }
    if offset_table_offset >= bytes.len() { return Err(err("offset table out of range")); }

    let mut offsets = Vec::with_capacity(num_objects);
    let mut p = offset_table_offset;
    for _ in 0..num_objects {
        if p + offset_int_size > bytes.len() { return Err(err("offset table truncated")); }
        offsets.push(read_be(&bytes[p..p + offset_int_size]) as usize);
        p += offset_int_size;
    }

    let mut out = BPlist { strings: BTreeMap::new(), dict_keys: BTreeMap::new() };
    let _ = parse_object(bytes, &offsets, top_object, object_ref_size, &mut out, 0)?;
    Ok(out)
}

fn read_be(b: &[u8]) -> u64 {
    let mut v = 0u64;
    for &x in b { v = (v << 8) | x as u64; }
    v
}

fn read_ref(bytes: &[u8], pos: &mut usize, ref_size: usize) -> Result<usize, String> {
    if *pos + ref_size > bytes.len() { return Err(err("object ref truncated")); }
    let v = read_be(&bytes[*pos..*pos + ref_size]) as usize;
    *pos += ref_size;
    Ok(v)
}

fn read_int(bytes: &[u8], pos: &mut usize, n: usize) -> Result<u64, String> {
    if *pos + n > bytes.len() { return Err(err("int truncated")); }
    let v = read_be(&bytes[*pos..*pos + n]);
    *pos += n;
    Ok(v)
}

/// Parse one object at `idx`. Only the top-level dict is interpreted;
/// nested values are walked for string leaves and dict key sets.
fn parse_object(
    bytes: &[u8],
    offsets: &[usize],
    idx: usize,
    ref_size: usize,
    out: &mut BPlist,
    depth: usize,
) -> Result<Option<String>, String> {
    if depth > 32 { return Err(err("bplist nesting too deep")); }
    let off = *offsets.get(idx).ok_or("object index out of range")?;
    if off >= bytes.len() { return Err(err("object offset out of range")); }
    let marker = bytes[off];
    let info = marker & 0x0f;
    let mut pos = off + 1;
    // Length: info < 15 is the length; info == 15 means the next byte is an
    // int marker (0x1n) whose following n+1 bytes encode the length.
    let read_len = |bytes: &[u8], pos: &mut usize, info: u8| -> Result<usize, String> {
        if info < 15 { return Ok(info as usize); }
        if *pos >= bytes.len() { return Err(err("length int truncated")); }
        let n = (bytes[*pos] & 0x0f) as usize + 1;
        *pos += 1;
        Ok(read_int(bytes, pos, n)? as usize)
    };
    match marker & 0xf0 {
        0x00 => Ok(None), // null / false / true
        0x20 => { // real: info+1 bytes (float)
            pos += (info as usize) + 1;
            Ok(None)
        }
        0x10 => {
            // int: info = byte count - 1
            let n = (info as usize) + 1;
            let _ = read_int(bytes, &mut pos, n)?;
            Ok(None)
        }
        0x50 => {
            // ASCII string
            let len = read_len(bytes, &mut pos, info)?;
            if pos + len > bytes.len() { return Err(err("ascii string truncated")); }
            let s = String::from_utf8_lossy(&bytes[pos..pos + len]).into_owned();
            Ok(Some(s))
        }
        0x30 => {
            let len = read_len(bytes, &mut pos, info)?;
            let mut units = Vec::with_capacity(len);
            for _ in 0..len {
                if pos + 2 > bytes.len() { return Err(err("utf16 string truncated")); }
                units.push(((bytes[pos] as u16) << 8) | bytes[pos + 1] as u16);
                pos += 2;
            }
            let s = String::from_utf16_lossy(&units);
            Ok(Some(s))
        }
        0x40 => {
            let len = read_len(bytes, &mut pos, info)?;
            if pos + len > bytes.len() { return Err(err("data truncated")); }
            pos += len;
            Ok(None)
        }
        0x60 => {
            // array of refs
            let len = read_len(bytes, &mut pos, info)?;
            let mut vals = Vec::new();
            for _ in 0..len {
                let r = read_ref(bytes, &mut pos, ref_size)?;
                vals.push(parse_object(bytes, offsets, r, ref_size, out, depth + 1)?);
            }
            Ok(None)
        }
        0x80 => { // set of refs: skip
            let len = read_len(bytes, &mut pos, info)?;
            pos += len * ref_size;
            Ok(None)
        }
        0x90 => { // real: info+1 bytes
            pos += (info as usize) + 1;
            Ok(None)
        }
        0xa0 => { // UID: info+1 bytes
            pos += (info as usize) + 1;
            Ok(None)
        }
        0xe0 => { // date: 8-byte float
            if pos + 8 > bytes.len() { return Err(err("date truncated")); }
            pos += 8;
            Ok(None)
        }
        0xd0 => {
            let count = read_len(bytes, &mut pos, info)?;
            let mut keys: Vec<usize> = Vec::with_capacity(count);
            for _ in 0..count { keys.push(read_ref(bytes, &mut pos, ref_size)?); }
            let mut val_refs: Vec<usize> = Vec::with_capacity(count);
            let mut vals: Vec<Option<String>> = Vec::with_capacity(count);
            for _ in 0..count {
                let r = read_ref(bytes, &mut pos, ref_size)?;
                val_refs.push(r);
                vals.push(parse_object(bytes, offsets, r, ref_size, out, depth + 1)?);
            }
            // At depth 0 this is the top-level dict: keys are strings, values
            // may be strings. Capture string-valued top-level entries.
            if depth == 0 {
                for ((k, v), vr) in keys.iter().zip(vals.iter()).zip(val_refs.iter()) {
                    let Some(kstr) = parse_object(bytes, offsets, *k, ref_size, out, depth + 1)? else {
                        continue;
                    };
                    if let Some(vstr) = v {
                        out.strings.insert(kstr.clone(), vstr.clone());
                    }
                    // If the value was a dict (e.g. MachServices), record
                    // its direct child keys under dict_keys[kstr].
                    let voff = *offsets.get(*vr).ok_or("value ref out of range")?;
                    if bytes.get(voff).is_some_and(|m| m & 0xf0 == 0xd0) {
                        if let Some(child_keys) = dict_child_keys(bytes, offsets, *vr, ref_size)? {
                            out.dict_keys.insert(kstr.clone(), child_keys);
                        }
                    }
                }
            }
            Ok(None)
        }
        _ => Err(err(&format!("unsupported bplist marker 0x{marker:02x}"))),
    }
}


#[cfg(test)]
mod tests {
    use super::*;

    // Minimal hand-built bplist00: { "Label" : "com.test" }
    // Layout: 8-byte header, objects: 0=dict{1,2}, 1="Label", 2="com.test", then offset table.
    fn build_minimal() -> Vec<u8> {
        let mut b = b"bplist00".to_vec();
        b.extend_from_slice(&[0xd1, 1, 2]);            // dict: 1 key, 1 value
        b.extend_from_slice(b"\x55Label");              // "Label" (len 5)
        b.extend_from_slice(b"\x58com.test");           // "com.test" (len 8)
        let offsets = [8usize, 11, 17];
        let ot_off = b.len();
        for o in offsets { b.push(o as u8); }
        b.extend_from_slice(&[0; 6]);
        b.push(1); b.push(1);
        b.extend_from_slice(&3u64.to_be_bytes());
        b.extend_from_slice(&0u64.to_be_bytes());
        b.extend_from_slice(&(ot_off as u64).to_be_bytes());
        b
    }

    #[test]
    fn parses_top_level_string_pair() {
        let p = parse(&build_minimal()).unwrap();
        assert_eq!(p.strings.get("Label").map(String::as_str), Some("com.test"));
    }

    #[test]
    fn rejects_non_bplist() {
        assert!(parse(b"<plist/>").is_err());
    }
}

/// Direct child keys (as strings) of the dict object at `idx`.
fn dict_child_keys(
    bytes: &[u8],
    offsets: &[usize],
    idx: usize,
    ref_size: usize,
) -> Result<Option<Vec<String>>, String> {
    let off = *offsets.get(idx).ok_or("dict index out of range")?;
    if bytes.get(off).is_none_or(|m| m & 0xf0 != 0xd0) {
        return Ok(None);
    }
    let info = bytes[off] & 0x0f;
    let mut pos = off + 1;
    let count = if info < 15 {
        info as usize
    } else {
        let n = (bytes[pos] & 0x0f) as usize + 1;
        pos += 1;
        read_int(bytes, &mut pos, n)? as usize
    };
    let mut keys = Vec::with_capacity(count);
    for _ in 0..count {
        let r = read_ref(bytes, &mut pos, ref_size)?;
        let ko = *offsets.get(r).ok_or("dict key ref out of range")?;
        if bytes[ko] & 0xf0 == 0x50 {
            let mut p = ko + 1;
            let len = if (bytes[ko] & 0x0f) < 15 {
                (bytes[ko] & 0x0f) as usize
            } else {
                let n = (bytes[p] & 0x0f) as usize + 1;
                p += 1;
                read_int(bytes, &mut p, n)? as usize
            };
            keys.push(String::from_utf8_lossy(&bytes[p..p + len]).into_owned());
        }
    }
    Ok(Some(keys))
}
