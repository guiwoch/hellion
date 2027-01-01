//! A message as one wrote it -> as an agent takes it.
use crate::provider;
use serde_json::{Value, json};
use std::collections::HashSet;
use std::path::{Path, PathBuf};

const MOST: u64 = 256 * 1024; // bytes of a file named with @
const MAX_IMAGE: u64 = 20 * 1024 * 1024; // bytes of an attached image

/// all its text
pub fn plain(parts: &Value) -> String {
    parts.as_array().into_iter().flatten().filter_map(|p| {
        p["text"].as_str().or(p["paste"].as_str()).or_else(|| {
            p["image"].as_str().map(|f| Path::new(f).file_name().and_then(|n| n.to_str()).unwrap_or("[image]"))
        })
    }).collect::<Vec<_>>().join("")
}
pub fn pastes(parts: &Value) -> Value {
    let all: Vec<&str> = parts.as_array().into_iter().flatten().filter_map(|p| p["paste"].as_str()).map(str::trim).filter(|s| !s.is_empty()).collect();
    provider::pastes_meta(&all)
}

pub fn build(parts: &Value, folder: &str) -> Value {
    let (mut out, mut text, mut typed) = (vec![], String::new(), String::new());
    for p in parts.as_array().into_iter().flatten() {
        if let Some(file) = p["image"].as_str() {
            if !Path::new(file).metadata().is_ok_and(|m| m.is_file() && m.len() <= MAX_IMAGE) { continue }
            let Ok(bytes) = std::fs::read(file) else { continue };
            if !text.is_empty() { out.push(json!({ "type": "text", "text": std::mem::take(&mut text) })) }
            out.push(json!({ "type": "image", "mimeType": kind(&bytes), "data": base64(&bytes) }));
        } else if let Some(t) = p["paste"].as_str() { text += t }
        else if let Some(t) = p["text"].as_str() { text += t; typed += t; typed += "\n" }
    }
    if !text.is_empty() { out.push(json!({ "type": "text", "text": text })) }
    for file in mentioned(&typed, Path::new(folder)) {
        if let Ok(t) = std::fs::read_to_string(&file) {
            if !t.contains('\0') { out.push(json!({ "type": "resource", "resource": { "uri": uri(&file), "text": t } })) }
        }
    }
    out.into()
}

/// the files named with @, as typed by oneself (confined to the session folder)
fn mentioned(text: &str, folder: &Path) -> Vec<PathBuf> {
    let (mut out, mut seen) = (vec![], HashSet::new());
    let Ok(base) = folder.canonicalize() else { return out };
    for (i, _) in text.match_indices('@') {
        if text[..i].chars().next_back().is_some_and(|c| !c.is_whitespace() && !"([{".contains(c)) { continue }
        let name: &str = text[i + 1..].split(|c: char| c.is_whitespace() || ",;:)]}\"'`".contains(c)).next().unwrap_or("");
        for name in [name, name.trim_end_matches(['.', '?', '!'])] {
            if name.is_empty() || name.starts_with('/') || name.starts_with('~') { continue }
            let Ok(real) = base.join(name).canonicalize() else { continue };
            if real.starts_with(&base) && real.metadata().is_ok_and(|m| m.is_file() && m.len() <= MOST) {
                if seen.insert(real.clone()) { out.push(real) }
                break;
            }
        }
    }
    out
}
fn uri(p: &Path) -> String {
    let mut s = String::from("file://");
    for b in p.to_string_lossy().bytes() {
        if b.is_ascii_alphanumeric() || b"/-_.~".contains(&b) { s.push(b as char) } else { s += &format!("%{b:02X}") }
    }
    s
}
fn kind(b: &[u8]) -> &'static str {
    match b { [0xFF, 0xD8, ..] => "image/jpeg", [b'G', b'I', b'F', ..] => "image/gif", [b'R', b'I', b'F', b'F', _, _, _, _, b'W', ..] => "image/webp", _ => "image/png" }
}
pub fn base64(bytes: &[u8]) -> String {
    const ABC: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for c in bytes.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for i in 0..4 { s.push(if i <= c.len() { ABC[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' }) }
    }
    s
}
