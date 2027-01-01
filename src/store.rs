//! The things of one session: what they are now, the news of every change, and the log they come back from.
//!
//! News, each with a number one higher than the last:
//!   { n, t, thing, id, set: { field: value } }        null takes a field away; a new id comes after all others
//!   { n, t, thing, id, grow: field, at: bytes, text }  `at`: how much was there before, so nothing is ever added twice
//!   { n, t, thing, id, remove: true }
use crate::schema;
use serde_json::{Map, Value, json};
use std::collections::HashMap;
use std::fs::{File, OpenOptions};
use std::io::{BufRead, BufReader, BufWriter, Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};

static EPOCH_SEQ: AtomicU64 = AtomicU64::new(1);
fn fresh_epoch() -> String {
    format!("{:x}-{:x}-{:x}", std::process::id(), now(), EPOCH_SEQ.fetch_add(1, Ordering::Relaxed))
}

pub const MAX_LINE: usize = 32 * 1024 * 1024;

/// Read a `\n`-delimited line capped at `max` bytes so malformed/unbounded input cannot OOM.
/// Returns `Ok(None)` on EOF, or skips overlong lines safely.
pub fn read_line_capped<R: BufRead>(r: &mut R, buf: &mut Vec<u8>, max: usize) -> std::io::Result<Option<String>> {
    buf.clear();
    let mut limited = r.take((max + 1) as u64);
    let n = limited.read_until(b'\n', buf)?;
    if n == 0 { return Ok(None) }
    if buf.len() > max {
        // drain remainder of overlong line
        let mut sink = Vec::new();
        loop {
            sink.clear();
            let got = r.read_until(b'\n', &mut sink)?;
            if got == 0 || sink.ends_with(b"\n") { break }
        }
        return Ok(Some(String::new()));
    }
    if buf.ends_with(b"\n") { buf.pop(); }
    if buf.ends_with(b"\r") { buf.pop(); }
    Ok(Some(String::from_utf8_lossy(buf).into_owned()))
}

pub enum Change {
    Set(&'static str, String, Value),
    Grow(&'static str, String, &'static str, String),
    Remove(&'static str, String),
}

#[derive(Default)]
pub struct Store {
    pub n: u64,
    pub epoch: String,
    order: Vec<(String, String)>, // (thing, id)
    things: HashMap<String, Map<String, Value>>,
    log: Option<BufWriter<File>>,
    grown: Option<Value>, // what grew last, not in the log yet: a word at a time is too small a line
    highest: u64,
}

pub fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

impl Store {
    /// From its log, if there is one. What was cut off in the middle of a write is truncated cleanly before appending.
    pub fn open(path: &Path) -> std::io::Result<Store> {
        let mut s = Store::default();
        s.epoch = fresh_epoch();
        let mut valid_len: u64 = 0;
        let mut file_len: u64 = 0;
        let mut need_newline = false;
        match File::open(path) {
            Ok(f) => {
                file_len = f.metadata().map(|m| m.len()).unwrap_or(0);
                let mut r = BufReader::new(f);
                let mut buf = Vec::new();
                let mut pos: u64 = 0;
                loop {
                    buf.clear();
                    let n = r.read_until(b'\n', &mut buf)?;
                    if n == 0 { break }
                    let ends_nl = buf.ends_with(b"\n");
                    let text = std::str::from_utf8(&buf).ok();
                    if let Some(v) = text.and_then(|t| serde_json::from_str::<Value>(t.trim_end()).ok()) {
                        s.replay(&v);
                        pos += n as u64;
                        valid_len = pos;
                        need_newline = !ends_nl;
                    } else {
                        pos += n as u64;
                        if ends_nl { valid_len = pos; need_newline = false; }
                    }
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
        if valid_len < file_len {
            if let Ok(f) = OpenOptions::new().write(true).open(path) {
                let _ = f.set_len(valid_len);
            }
        }
        let mut file = OpenOptions::new().create(true).append(true).mode(0o600).open(path)?;
        if need_newline && valid_len > 0 { let _ = file.write_all(b"\n"); }
        s.log = Some(BufWriter::new(file));
        Ok(s)
    }

    fn replay(&mut self, v: &Value) {
        let (Some(thing), Some(id)) = (v["thing"].as_str(), v["id"].as_str()) else { return };
        self.n = v["n"].as_u64().unwrap_or(self.n);
        if v["remove"] == true {
            self.forget(id);
        } else if let Some(field) = v["grow"].as_str() {
            let text = v["text"].as_str().unwrap_or("");
            self.grow(id, field, text);
        } else if let Some(set) = v["set"].as_object() {
            self.set(thing, id, set.clone());
        }
    }

    pub fn get(&self, id: &str) -> Option<&Map<String, Value>> {
        self.things.get(id)
    }
    pub fn field(&self, id: &str, field: &str) -> &Value {
        self.things.get(id).and_then(|t| t.get(field)).unwrap_or(&Value::Null)
    }
    /// all of one kind, in order
    pub fn each<'a>(&'a self, thing: &'a str) -> impl DoubleEndedIterator<Item = (&'a str, &'a Map<String, Value>)> + 'a {
        self.order.iter().filter(move |(t, _)| t == thing).map(|(_, id)| (id.as_str(), &self.things[id]))
    }
    pub fn all(&self) -> Vec<Value> {
        self.order.iter().map(|(t, id)| json!({ "thing": t, "id": id, "set": self.things[id] })).collect()
    }
    /// (thing, id) of this one and all after it
    pub fn from(&self, id: &str) -> Vec<(String, String)> {
        self.order.iter().skip_while(|(_, x)| x != id).cloned().collect()
    }
    /// a name nothing here ever had
    pub fn fresh(&mut self, letter: char) -> String {
        self.highest += 1;
        format!("{letter}{}", self.highest)
    }

    fn set(&mut self, thing: &str, id: &str, set: Map<String, Value>) {
        if !self.things.contains_key(id) {
            self.order.push((thing.into(), id.into()));
            self.highest = self.highest.max(id.get(1..).and_then(|x| x.parse().ok()).unwrap_or(0));
        }
        let t = self.things.entry(id.into()).or_default();
        for (k, v) in set {
            if v.is_null() { t.shift_remove(&k); } else { t.insert(k, v); }
        }
    }
    fn grow(&mut self, id: &str, field: &str, text: &str) -> usize {
        let Some(t) = self.things.get_mut(id) else { return 0 };
        if let Some(Value::String(s)) = t.get_mut(field) {
            let at = s.len();
            s.push_str(text);
            return at;
        }
        t.insert(field.into(), text.into());
        0
    }
    fn forget(&mut self, id: &str) {
        self.things.remove(id);
        self.order.retain(|(_, x)| x != id);
    }

    /// Makes it so, and returns the news of it: nothing when it was so already.
    pub fn apply(&mut self, c: Change) -> Option<Value> {
        let mut news = match c {
            Change::Set(thing, id, Value::Object(mut set)) => {
                debug_assert_eq!(schema::known(thing, &set), Ok(()));
                let old = self.things.get(&id);
                set.retain(|k, v| old.and_then(|t| t.get(k)).unwrap_or(&Value::Null) != v);
                if set.is_empty() && old.is_some() {
                    return None;
                }
                self.set(thing, &id, set.clone());
                json!({ "thing": thing, "id": id, "set": set })
            }
            Change::Grow(thing, id, field, text) => {
                if text.is_empty() || !self.things.contains_key(&id) {
                    return None;
                }
                let at = self.grow(&id, field, &text);
                json!({ "thing": thing, "id": id, "grow": field, "at": at, "text": text })
            }
            Change::Remove(thing, id) => {
                self.things.get(&id)?;
                self.forget(&id);
                json!({ "thing": thing, "id": id, "remove": true })
            }
            Change::Set(..) => return None,
        };
        self.n += 1;
        news["n"] = self.n.into();
        news["t"] = now().into();
        self.write(&news);
        Some(news)
    }

    fn write(&mut self, news: &Value) {
        if let Some(g) = &mut self.grown {
            if news["grow"].is_string() && news["id"] == g["id"] && news["grow"] == g["grow"] {
                let cur = g["text"].as_str().unwrap_or("");
                let add = news["text"].as_str().unwrap_or("");
                if cur.len() + add.len() <= MAX_LINE / 2 {
                    let joined = format!("{cur}{add}");
                    g["text"] = joined.into();
                    g["n"] = news["n"].clone();
                    return;
                }
            }
        }
        self.settle();
        if news["grow"].is_string() { self.grown = Some(news.clone()) } else { self.put(news) }
    }
    fn put(&mut self, v: &Value) {
        if let Some(log) = &mut self.log {
            if let Err(e) = writeln!(log, "{v}") {
                eprintln!("log: {e}");
            }
        }
    }
    fn settle(&mut self) {
        if let Some(g) = self.grown.take() {
            self.put(&g);
        }
    }
    /// what is known is in the file now
    pub fn flush(&mut self) {
        self.settle();
        if let Some(log) = &mut self.log {
            let _ = log.flush();
        }
    }
}
impl Drop for Store {
    fn drop(&mut self) { self.flush(); }
}

/// The news after number `from` in a log, or nothing when it doesn't go that far back. (Text that grew may come with
/// what the asker has already: `at` tells.)
pub fn since(path: &Path, from: u64) -> Option<Vec<Value>> {
    let f = File::open(path).ok()?;
    let mut r = BufReader::new(f);
    let mut buf = Vec::new();
    let mut out = vec![];
    while let Ok(Some(line)) = read_line_capped(&mut r, &mut buf, MAX_LINE) {
        let Ok(v) = serde_json::from_str::<Value>(&line) else { continue };
        if v["n"].as_u64() > Some(from) {
            out.push(v);
        }
    }
    Some(out)
}

/// A store, and the news nobody was told yet.
#[derive(Default)]
pub struct Book {
    pub store: Store,
    pub news: Vec<Value>,
}
impl Book {
    pub fn change(&mut self, c: Change) {
        if let Some(n) = self.store.apply(c) {
            self.news.push(n);
        }
    }
    pub fn set(&mut self, thing: &'static str, id: &str, fields: Value) {
        self.change(Change::Set(thing, id.into(), fields));
    }
    pub fn add(&mut self, thing: &'static str, letter: char, fields: Value) -> String {
        let id = self.store.fresh(letter);
        self.set(thing, &id, fields);
        id
    }
    pub fn grow(&mut self, id: &str, field: &'static str, text: &str) {
        self.change(Change::Grow("entry", id.into(), field, text.into()));
    }
    /// to the end, as what it is now and `fields`
    pub fn move_last(&mut self, thing: &'static str, id: &str, fields: Value) {
        let Some(mut now) = self.store.get(id).cloned() else { return };
        now.extend(fields.as_object().cloned().unwrap_or_default());
        self.change(Change::Remove(thing, id.into()));
        self.change(Change::Set(thing, id.into(), now.into()));
    }
}
