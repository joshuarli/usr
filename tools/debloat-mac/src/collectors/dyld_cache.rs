//! dyld shared cache collector: parses the cache header and image-info
//! table from a cache file supplied by the caller (a mounted system
//! volume or an extracted restore image). No implicit host path: the
//! file path is always explicit, so Linux agents can parse an offline
//! image without a running macOS.
//!
//! Header layout (dyld_cache_header, 32-bit fields, little-endian):
//!   magic (0xfeedfacf family), version, header_size, n_images,
//!   shared_region_size, shared_preload_offset, shared_preload_size,
//!   image_infos_offset, image_infos_size, dylib_infos_offset, ...
//! Image info entry (dyld_cache_image_info): address (u64), mod_time
//! (u32), name offset (u32) into the image-info string table.
//! The string table follows the entries; names are NUL-terminated.

use crate::model::{BuildId, CollectorError, Disposition, Evidence, EvidenceKind, Kind, Record, Necessity, Control, Qualification};
use std::path::Path;

const DYLD_CACHE_MAGIC: u32 = 0xfeedfacf;

pub fn parse_cache_header(bytes: &[u8]) -> Result<(u32, u32, usize, usize), String> {
    if bytes.len() < 32 { return Err("dyld cache too small for header".into()); }
    let magic = u32::from_le_bytes(bytes[0..4].try_into().unwrap());
    if magic != DYLD_CACHE_MAGIC {
        return Err(format!("not a dyld shared cache (magic 0x{magic:08x})"));
    }
    let version = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
    let n_images = u32::from_le_bytes(bytes[12..16].try_into().unwrap()) as usize;
    let image_infos_offset = u32::from_le_bytes(bytes[28..32].try_into().unwrap()) as usize;
    let image_infos_size = u32::from_le_bytes(bytes[32..36].try_into().unwrap()) as usize;
    let _ = version;
    if image_infos_offset == 0 || image_infos_size == 0 || n_images == 0 {
        return Err("dyld cache header has no image info".into());
    }
    Ok((version, n_images as u32, image_infos_offset, image_infos_size))
}

/// Parse image names from a cache file. Each entry is 16 bytes:
/// u64 address, u32 mod_time, u32 name_offset. Names are NUL-terminated
/// strings in the table that follows the entries.
pub fn parse_image_names(bytes: &[u8]) -> Result<Vec<String>, String> {
    let (_, _n, offset, size) = parse_cache_header(bytes)?;
    if offset + size > bytes.len() { return Err("image info table out of range".into()); }
    let table = &bytes[offset..offset + size];
    // Entry count = n_images; the NUL-terminated string table follows the
    // n_images * 16 entry bytes.
    let mut names = Vec::new();
    let n_images = u32::from_le_bytes(bytes[12..16].try_into().unwrap()) as usize;
    if n_images == 0 || n_images * 16 > table.len() {
        return Err("image info table too small for declared images".into());
    }
    let strings_start = n_images * 16;
    for i in 0..n_images {
        let entry = &table[i * 16..i * 16 + 16];
        let name_off = u32::from_le_bytes(entry[12..16].try_into().unwrap()) as usize;
        let abs = strings_start + name_off;
        if abs >= table.len() { return Err(format!("image {i} name offset out of range")); }
        let end = table[abs..].iter().position(|&b| b == 0)
            .ok_or_else(|| format!("image {i} name not NUL-terminated"))?;
        names.push(String::from_utf8_lossy(&table[abs..abs + end]).into_owned());
    }
    Ok(names)
}

pub fn collect_cache_file(path: &Path, build: &BuildId) -> (Vec<Record>, Vec<CollectorError>) {
    let bytes = match std::fs::read(path) {
        Ok(b) => b,
        Err(e) => return (vec![], vec![CollectorError { path: path.display().to_string(), error: e.to_string() }]),
    };
    match parse_image_names(&bytes) {
        Ok(names) => {
            let mut records: Vec<Record> = names.into_iter().map(|name| {
                Record {
                    id: format!("dyld-cache:{name}"),
                    kind: Kind::Framework,
                    build: build.clone(),
                    location: path.display().to_string(),
                    owning_bundle: None,
                    purpose: Some("dyld shared cache image".into()),
                    capabilities: vec!["dyld-shared-cache".into()],
                    edges: vec![],
                    evidence: vec![Evidence {
                        kind: EvidenceKind::Observed,
                        source: "dyld-cache:image-info".into(),
                        detail: name.clone(),
                    }],
                    security: "unknown".into(),
                    disposition: Disposition::Unknown,
                    mechanism: None,
                    qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
                }
            }).collect();
            records.sort_by(|a, b| a.id.cmp(&b.id));
            (records, vec![])
        }
        Err(e) => (vec![], vec![CollectorError { path: path.display().to_string(), error: e }]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Build a minimal synthetic cache: 2 images.
    fn synthetic() -> Vec<u8> {
        // Header: 9 u32 fields (36 bytes). image_infos_offset=36.
        let mut b = Vec::new();
        b.extend_from_slice(&DYLD_CACHE_MAGIC.to_le_bytes()); // magic
        b.extend_from_slice(&0u32.to_le_bytes()); // version
        b.extend_from_slice(&36u32.to_le_bytes()); // header_size
        b.extend_from_slice(&2u32.to_le_bytes());  // n_images
        b.extend_from_slice(&0u32.to_le_bytes()); // shared_region_size
        b.extend_from_slice(&0u32.to_le_bytes()); // shared_preload_offset
        b.extend_from_slice(&0u32.to_le_bytes()); // shared_preload_size
        b.extend_from_slice(&36u32.to_le_bytes()); // image_infos_offset
        b.extend_from_slice(&124u32.to_le_bytes()); // image_infos_size (32 entry + 92 strings)
        // entries: address, mod_time, name_offset
        b.extend_from_slice(&0u64.to_le_bytes());
        b.extend_from_slice(&0u32.to_le_bytes());
        b.extend_from_slice(&0u32.to_le_bytes()); // name_off 0
        b.extend_from_slice(&0u64.to_le_bytes());
        b.extend_from_slice(&0u32.to_le_bytes());
        b.extend_from_slice(&25u32.to_le_bytes()); // name_off 25
        b.extend_from_slice(b"/usr/lib/libSystem.dylib\0");       // 25 bytes
        b.extend_from_slice(b"/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation\0");
        b
    }

    #[test]
    fn parses_synthetic_cache() {
        let bytes = synthetic();
        let names = parse_image_names(&bytes).unwrap();
        assert_eq!(names, vec!["/usr/lib/libSystem.dylib", "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"]);
    }

    #[test]
    fn rejects_non_cache() {
        assert!(parse_image_names(b"not a cache").is_err());
    }

    #[test]
    fn collect_from_file_sorted_and_unknown() {
        let dir = std::env::temp_dir().join(format!("debloat-mac-cache-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("dyld_shared_cache_arm64e");
        std::fs::write(&path, synthetic()).unwrap();
        let (records, errors) = collect_cache_file(&path, &BuildId::new("27.2.1", "26B131"));
        assert!(errors.is_empty());
        assert_eq!(records.len(), 2);
        assert_eq!(records[0].disposition, Disposition::Unknown);
        assert!(records[0].id < records[1].id);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
