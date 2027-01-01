//! What an agent changes on disk, and how it was before: for showing what a shell command did, and for going back.
//! Each session has a thread of its own for it (git and big folders are slow), which does one job after the other.
//!
//! Kept beside the log, in <session>.files/: index.json { turns: { message: { path: { old: file | null, absent, skip, call } } },
//! left: { path: what it was when the agent was last done with it } }, and the old contents. Only exact knowledge is kept:
//! where there is none, that is said (skip) and nothing is guessed.
//!
//! A shell command says nothing about the files it changes. So what git calls changed, what the command names, and the
//! folders it names outside of git are compared before and after it.
use crate::session::Ask;
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};
use std::ffi::OsStr;
use std::fs::{DirBuilder, OpenOptions};
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::SystemTime;

/// turn: the message it was done for. call: the agent's id of the call.
pub enum Job {
    /// what is there now is nobody's doing
    Look,
    /// a file about to be edited
    Before { call: String, path: String },
    /// told by the agent: each file and how it was
    Told { turn: String, call: String, files: Vec<(String, Was)> },
    /// done, with the changes as the agent shows them (path, old, new); named: the file it was to edit
    Edited { turn: String, call: String, diffs: Vec<(String, Option<String>, String)>, named: Option<String> },
    Begin { call: String },
    Command { call: String, text: String },
    End { call: String, entry: String, turn: String },
    /// calls that didn't say they ended never will
    Settle,
    Plan { turns: Vec<String>, answer: Value, ask: Ask },
    Back { turns: Vec<String>, files: bool, forget: bool, answer: Value, ask: Option<Ask> },
}
#[derive(Clone)]
pub enum Was { Absent, Text(Vec<u8>), Unknown(&'static str) }

pub enum Found {
    Changed { entry: String, files: Value, overlap: bool },
    Answer(Ask, Result<Value, String>),
    Rewound(Option<Ask>, Result<Value, String>),
}

const MAX_FILE: u64 = 1024 * 1024; // bytes; bigger files are not compared
const MAX_SHOWN: usize = 200 * 1024; // bytes of a change; more is kept but not shown
const MAX_FILES: usize = 2000; // that git calls changed; with more, only named files count
const MAX_NAMED: usize = 50;
const MAX_LISTED: usize = 200;
const MAX_RECENT: usize = 4; // folders the shell was taken to
const ODD: &str = "too big or not text";

/// A file as it was seen. stamp None: absent. text None: too big or not text.
#[derive(Clone)]
struct Seen { stamp: Option<(u64, SystemTime)>, text: Option<Arc<Vec<u8>>> }
impl Seen {
    fn was(&self) -> Was {
        match (&self.stamp, &self.text) { (None, _) => Was::Absent, (_, Some(t)) => Was::Text(t.to_vec()), _ => Was::Unknown(ODD) }
    }
}
fn look(p: &Path, before: Option<&Seen>) -> Seen {
    let Some(m) = p.symlink_metadata().ok().filter(|m| m.file_type().is_file()) else { return Seen { stamp: None, text: None } };
    let stamp = Some((m.len(), m.modified().unwrap_or(SystemTime::UNIX_EPOCH)));
    if let Some(b) = before.filter(|b| b.stamp == stamp) { return b.clone() }
    let text = if m.len() > MAX_FILE { None } else { std::fs::read(p).ok().filter(|t| !t.contains(&0)).map(Arc::new) };
    Seen { stamp, text }
}
fn read_small_regular(p: &Path) -> Option<Vec<u8>> {
    let m = p.symlink_metadata().ok()?;
    if !m.file_type().is_file() || m.len() > MAX_FILE { return None }
    std::fs::read(p).ok()
}
fn has_symlink_parent(p: &Path) -> bool {
    let mut cur = PathBuf::new();
    for c in p.components() {
        cur.push(c);
        if cur.symlink_metadata().is_ok_and(|m| m.file_type().is_symlink()) { return true }
    }
    false
}

#[derive(Default)]
struct Call { base: HashMap<PathBuf, Seen>, extra: HashMap<PathBuf, Seen>, dirs: Vec<PathBuf>, told: bool, overlap: bool }

pub struct Disk {
    folder: PathBuf,
    home: PathBuf,
    top: Option<PathBuf>, // of the git tree
    known: HashMap<PathBuf, Seen>,
    running: HashMap<String, Call>,
    recent: Vec<PathBuf>, // (an agent's shell stays where a call took it)
    there: HashMap<(String, PathBuf), bool>, // was it there when the edit was announced?
    keep: PathBuf,
    index: Map<String, Value>,
}

/// Deterministic 64-bit FNV-1a hash + length (stable across Rust versions).
fn mark(text: &[u8]) -> Value {
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in text {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    json!(format!("{h:016x}-{}", text.len()))
}
fn write_private(dir: &Path, path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    OpenOptions::new().create(true).write(true).truncate(true).mode(0o600).open(path)?.write_all(bytes)
}
fn cd_targets(cmd: &str) -> Vec<String> {
    let mut out = vec![];
    for (i, _) in cmd.match_indices("cd") {
        if cmd[..i].chars().next_back().is_some_and(|c| c.is_alphanumeric()) { continue }
        let rest = &cmd[i + 2..];
        if !rest.starts_with(char::is_whitespace) { continue }
        let t = rest.trim_start().split(|c: char| c.is_whitespace() || ";&|)".contains(c)).next().unwrap_or("").trim_matches(['\'', '"']);
        if !t.is_empty() && t != "-" && !t.contains('$') { out.push(t.into()) }
    }
    out
}

/// The part of two texts that differs, with some lines round it: from which line, old, new.
fn part(old: &str, new: &str) -> (usize, String, String) {
    if old == new { return (0, String::new(), String::new()) }
    let (a, b): (Vec<&str>, Vec<&str>) = (old.split_inclusive('\n').collect(), new.split_inclusive('\n').collect());
    let same = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    let end = a[same..].iter().rev().zip(b[same..].iter().rev()).take_while(|(x, y)| x == y).count();
    let (from, tail) = (same.saturating_sub(3), end.saturating_sub(3));
    (from, a[from..a.len() - tail].concat(), b[from..b.len() - tail].concat())
}

impl Disk {
    pub fn new(folder: &str, keep: PathBuf) -> Disk {
        let idx_path = keep.join("index.json");
        let index = match std::fs::read(&idx_path) {
            Ok(t) => match serde_json::from_slice::<Value>(&t).ok().and_then(|v| v.as_object().cloned()) {
                Some(obj) => obj,
                None => {
                    let _ = std::fs::rename(&idx_path, keep.join("index.json.corrupt"));
                    Map::new()
                }
            },
            Err(_) => Map::new(),
        };
        let folder_path = PathBuf::from(folder);
        let folder = folder_path.canonicalize().unwrap_or(folder_path);
        let home_raw = std::env::var("HOME").ok().filter(|h| !h.is_empty()).map(PathBuf::from);
        let home = home_raw.map(|h| h.canonicalize().unwrap_or(h)).unwrap_or_default();
        let mut d = Disk { folder, home, top: None, known: HashMap::new(), running: HashMap::new(), recent: vec![], there: HashMap::new(), keep, index };
        d.top = d.git(&d.folder, &["rev-parse", "--show-toplevel"])
            .map(|o| PathBuf::from(OsStr::from_bytes(o.strip_suffix(b"\n").unwrap_or(&o))))
            .map(|p| p.canonicalize().unwrap_or(p));
        d
    }

    pub fn work(&mut self, j: Job) -> Option<Found> {
        match j {
            Job::Look => self.refresh(),
            Job::Before { call, path } => if let Some(p) = self.whole(&path) {
                let is = p.symlink_metadata().is_ok_and(|m| m.file_type().is_file());
                self.there.entry((call, p)).or_insert(is);
            },
            Job::Told { turn, call, files } => for (path, was) in files { if let Some(p) = self.whole(&path) { self.record(&turn, &call, &p, was); self.left(&p) } },
            Job::Edited { turn, call, diffs, named } => self.edited(&turn, &call, diffs, named),
            Job::Begin { call } => {
                let mut c = Call { base: self.known.clone(), overlap: !self.running.is_empty(), ..Call::default() };
                for other in self.running.values_mut() { other.overlap = true; c.overlap = true }
                self.running.insert(call, c);
            }
            Job::Command { call, text } => self.command(&call, &text),
            Job::End { call, entry, turn } => return self.end(&call, entry, &turn),
            Job::Settle => { self.running.clear(); self.there.clear(); }
            Job::Plan { turns, mut answer, ask } => {
                answer["files"] = self.plan(&turns).into_iter().map(|f| f.told).collect();
                return Some(Found::Answer(ask, Ok(answer)));
            }
            Job::Back { turns, files, forget, mut answer, ask } => {
                let failed = if files {
                    let (res, failed) = self.restore_checked(&turns);
                    answer["files"] = res;
                    failed
                } else {
                    HashSet::new()
                };
                if forget { self.forget_except(&turns, &failed) }
                return Some(Found::Rewound(ask, Ok(answer)));
            }
        }
        None
    }

    fn git(&self, at: &Path, args: &[&str]) -> Option<Vec<u8>> {
        let o = Command::new("git").arg("--no-optional-locks").arg("-C").arg(at).args(args).stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
        o.status.success().then_some(o.stdout)
    }
    /// A path as somebody wrote it -> one name for each file, resolving parent dirs without following leaf symlinks.
    fn whole(&self, p: &str) -> Option<PathBuf> { self.under(&self.folder, p) }
    fn normalize_path(&self, raw: &Path) -> Option<PathBuf> {
        let mut out = PathBuf::new();
        for c in raw.components() {
            match c {
                Component::ParentDir => { if !out.pop() { return None } }
                Component::CurDir => {}
                c => out.push(c),
            }
        }
        let leaf = out.file_name().map(|n| n.to_os_string());
        let parent = out.parent().unwrap_or(Path::new(""));
        let mut rest = vec![];
        if let Some(name) = leaf { rest.push(name); }
        let mut at = parent.to_path_buf();
        loop {
            if at.as_os_str().is_empty() { return Some(out) }
            if let Ok(real) = at.canonicalize() {
                return Some(rest.iter().rev().fold(real, |d, n| d.join(n)));
            }
            rest.push(at.file_name()?.to_os_string());
            if !at.pop() { return Some(out) }
        }
    }
    fn under(&self, dir: &Path, p: &str) -> Option<PathBuf> {
        if p.is_empty() { return None }
        let p = match p.strip_prefix("~/") {
            Some(rest) => { if self.home.as_os_str().is_empty() { return None } self.home.join(rest) }
            None if p == "~" => { if self.home.as_os_str().is_empty() { return None } self.home.clone() }
            None => dir.join(p),
        };
        self.normalize_path(&p)
    }
    fn in_workspace(&self, p: &Path) -> bool { p.starts_with(&self.folder) }
    fn in_git(&self, p: &Path) -> bool { self.top.as_ref().is_some_and(|t| p.starts_with(t)) }

    /// what git calls changed, deleted or untracked
    fn dirty(&self) -> Vec<PathBuf> {
        let Some(top) = &self.top else { return vec![] };
        let Some(out) = self.git(top, &["status", "--porcelain", "-z", "--untracked-files=all", "--no-renames"]) else { return vec![] };
        let all: Vec<PathBuf> = out.split(|b| *b == 0)
            .filter(|e| e.len() > 3)
            .filter_map(|e| {
                let rel = Path::new(OsStr::from_bytes(&e[3..]));
                self.normalize_path(&top.join(rel))
            })
            .collect();
        if all.len() > MAX_FILES { vec![] } else { all }
    }
    fn head(&self, p: &Path) -> Option<Was> {
        let top = self.top.as_ref()?;
        let t = self.git(top, &["show", &format!("HEAD:{}", p.strip_prefix(top).ok()?.to_str()?)])?;
        Some(if t.len() as u64 > MAX_FILE || t.contains(&0) { Was::Unknown(ODD) } else { Was::Text(t) })
    }
    fn refresh(&mut self) {
        for p in self.dirty().into_iter().chain(self.known.keys().cloned().collect::<Vec<_>>()) {
            let now = look(&p, self.known.get(&p));
            self.known.insert(p, now);
        }
    }

    // edits ---------------------------------------------------------------------------

    /// What the agent shows is exact only when its new text is the whole file as it is now.
    fn edited(&mut self, turn: &str, call: &str, diffs: Vec<(String, Option<String>, String)>, named: Option<String>) {
        const UNTOLD: &str = "its old contents were not reported";
        let mut seen = HashSet::new();
        for (path, old, new) in diffs {
            let Some(p) = self.whole(&path) else { continue };
            let was = if std::fs::read(&p).ok().as_deref() != Some(new.as_bytes()) { Was::Unknown(UNTOLD) }
                else if let Some(o) = old { Was::Text(o.into()) }
                else if self.there.get(&(call.to_string(), p.clone())) == Some(&false) { Was::Absent }
                else { Was::Unknown("not known whether it existed before") };
            self.record(turn, call, &p, was);
            self.left(&p);
            seen.insert(p);
        }
        if let Some(p) = named.and_then(|n| self.whole(&n)).filter(|p| !seen.contains(p)) { self.record(turn, call, &p, Was::Unknown(UNTOLD)); self.left(&p) }
    }

    // shell commands --------------------------------------------------------------------

    /// Where a command may write: what looks like a path in it, under each folder it names or goes to.
    fn places(&self, cmd: &str) -> (Vec<PathBuf>, Vec<PathBuf>) {
        let mut dirs = vec![self.folder.clone()];
        dirs.extend(self.recent.iter().cloned());
        dirs.extend(cd_targets(cmd).iter().filter_map(|t| self.whole(t)));
        let words: Vec<&str> = cmd.split(|c: char| !(c.is_alphanumeric() || "._-/~+@".contains(c)))
            .filter(|w| !w.starts_with('-') && (w.contains('/') || w.trim_end_matches('.').contains('.'))).take(MAX_NAMED).collect();
        let (own, loose): (Vec<&str>, Vec<&str>) = words.into_iter().partition(|w| w.starts_with(['/', '~']));
        let mut files: Vec<PathBuf> = own.iter().filter_map(|w| self.whole(w)).collect();
        dirs.extend(files.iter().filter(|p| !p.is_file()).cloned()); // (or one the command makes)
        let mut seen = HashSet::new();
        dirs.retain(|d| self.in_workspace(d) && seen.insert(d.clone()));
        for w in loose { files.extend(dirs.iter().filter_map(|d| self.under(d, w))) }
        files.retain(|f| self.in_workspace(f));
        (files, dirs)
    }
    /// The files right in a folder; nothing when git watches it or there are too many.
    fn listing(&self, d: &Path) -> Option<Vec<PathBuf>> {
        if self.in_git(d) || d == Path::new("/") || (!self.home.as_os_str().is_empty() && d == self.home) { return None }
        if !d.exists() { return Some(vec![]) }
        let mut all = vec![];
        for (seen, entry) in std::fs::read_dir(d).ok()?.flatten().enumerate() {
            if seen >= MAX_LISTED * 10 { return None }
            if entry.file_type().is_ok_and(|t| t.is_file()) {
                if let Some(p) = self.normalize_path(&entry.path()) { all.push(p) }
                if all.len() > MAX_LISTED { return None }
            }
        }
        Some(all)
    }
    fn command(&mut self, call: &str, text: &str) {
        let Some(mut c) = self.running.remove(call) else { return };
        if !c.told && !text.is_empty() {
            c.told = true;
            let (files, dirs) = self.places(text);
            let mut all = files;
            for d in dirs { if let Some(l) = self.listing(&d) { all.extend(l); c.dirs.push(d) } }
            for p in all { if !c.base.contains_key(&p) && !self.known.contains_key(&p) && !c.extra.contains_key(&p) { let s = look(&p, None); c.extra.insert(p, s); } }
            for d in cd_targets(text).iter().filter_map(|t| self.whole(t)).collect::<Vec<_>>() {
                if self.in_git(&d) || d == self.folder { continue }
                self.recent.retain(|r| *r != d);
                self.recent.insert(0, d);
                self.recent.truncate(MAX_RECENT);
            }
        }
        self.running.insert(call.into(), c);
    }
    fn end(&mut self, call: &str, entry: String, turn: &str) -> Option<Found> {
        let c = self.running.remove(call)?;
        let mut paths = self.dirty();
        paths.extend(self.known.keys().cloned());
        paths.extend(c.extra.keys().cloned());
        for d in &c.dirs { paths.extend(self.listing(d).into_iter().flatten()) }
        paths.sort();
        paths.dedup();
        let mut shown = vec![];
        for p in paths {
            let (known, base) = (self.known.get(&p), c.base.get(&p));
            // (changed since by another tool: from there on it counts)
            let before = known.filter(|k| base.is_none_or(|b| b.stamp != k.stamp)).or(base).or_else(|| c.extra.get(&p)).cloned();
            let now = look(&p, before.as_ref().or(known));
            let (here, never) = (now.stamp.is_some(), known.is_none());
            let same = match &before { Some(b) => b.stamp == now.stamp, None => !here };
            if !same {
                let was = before.map(|b| b.was()).or_else(|| self.head(&p)).unwrap_or(Was::Absent);
                match (was, now.was()) {
                    (Was::Text(o), Was::Text(n)) if o == n => {}
                    (Was::Absent, Was::Absent) => {}
                    (Was::Unknown(w), _) => self.record(turn, call, &p, Was::Unknown(w)),
                    (was, is) => {
                        self.record(turn, call, &p, was.clone());
                        if !matches!(is, Was::Unknown(_)) {
                            let text = |w: &Was| if let Was::Text(t) = w { String::from_utf8_lossy(t).into_owned() } else { String::new() };
                            let (line, old, new) = part(&text(&was), &text(&is));
                            if !(old.is_empty() && new.is_empty()) && old.len() + new.len() <= MAX_SHOWN { shown.push(json!({ "path": p, "old": old, "new": new, "line": line })) }
                        }
                    }
                }
                self.left(&p);
            }
            if here || !never { self.known.insert(p, now); }
        }
        (!shown.is_empty()).then(|| Found::Changed { entry, files: shown.into(), overlap: c.overlap })
    }

    // kept, and back ---------------------------------------------------------------------

    fn part_of(&mut self, name: &str) -> &mut Map<String, Value> {
        let v = self.index.entry(name).or_insert_with(|| json!({}));
        if !v.is_object() { *v = json!({}) }
        v.as_object_mut().unwrap()
    }
    fn save(&self) {
        let to = self.keep.join("index.json");
        let new = to.with_extension("new");
        let done = write_private(&self.keep, &new, Value::from(self.index.clone()).to_string().as_bytes()).and_then(|_| std::fs::rename(&new, &to));
        if let Err(e) = done { eprintln!("{}: {e}", to.display()) }
    }
    /// What counts is how a file was before the turn: the first time. One that wasn't known may still be told by the same call.
    fn record(&mut self, turn: &str, call: &str, p: &Path, was: Was) {
        if turn.is_empty() || !self.in_workspace(p) { return }
        let path = p.to_string_lossy().into_owned();
        let old = self.part_of("turns").get(turn).and_then(|t| t.get(&path)).cloned();
        if old.is_some_and(|o| !(o["skip"].is_string() && o["call"] == call && !matches!(was, Was::Unknown(_)))) { return }
        let mut r = json!({ "call": call });
        match was {
            Was::Absent => r["absent"] = true.into(),
            Was::Unknown(why) => r["skip"] = why.into(),
            Was::Text(t) => {
                let name = mark(&t).as_str().unwrap().to_string();
                let to = self.keep.join(&name);
                let tmp = self.keep.join(format!("{name}.tmp"));
                let saved = to.exists() || write_private(&self.keep, &tmp, &t).and_then(|_| std::fs::rename(&tmp, &to)).is_ok();
                if saved { r["old"] = name.into() }
                else { let _ = std::fs::remove_file(&tmp); r["skip"] = "its old contents could not be saved".into() }
            }
        }
        let t = self.part_of("turns").entry(turn).or_insert_with(|| json!({}));
        t[&path] = r;
    }
    fn left(&mut self, p: &Path) {
        if !self.in_workspace(p) { return }
        let now = read_small_regular(p).map_or(Value::Null, |t| mark(&t));
        self.part_of("left").insert(p.to_string_lossy().into_owned(), now);
        self.save();
    }

    fn plan(&mut self, turns: &[String]) -> Vec<Step> {
        let mut first: Map<String, Value> = Map::new();
        for t in turns {
            for (p, r) in self.part_of("turns").get(t).and_then(Value::as_object).into_iter().flatten() { if !first.contains_key(p) { first.insert(p.clone(), r.clone()); } }
        }
        let mut out: Vec<Step> = first.into_iter().filter_map(|(path, r)| {
            let p = PathBuf::from(&path);
            let meta = p.symlink_metadata().ok();
            let is_sym = meta.as_ref().is_some_and(|m| m.file_type().is_symlink());
            let now = read_small_regular(&p);
            let name = p.strip_prefix(&self.folder).ok().map(|x| x.display().to_string())
                .or_else(|| (!self.home.as_os_str().is_empty()).then(|| p.strip_prefix(&self.home).ok()).flatten().map(|x| format!("~/{}", x.display())))
                .unwrap_or(path.clone());
            let mut told = json!({ "path": name });
            let old = r["old"].as_str().and_then(|o| std::fs::read(self.keep.join(o)).ok());
            if let Some(why) = r["skip"].as_str() { told["do"] = "skip".into(); told["why"] = why.into() }
            else if !self.in_workspace(&p) { told["do"] = "skip".into(); told["why"] = "outside the workspace".into() }
            else if is_sym || has_symlink_parent(&p) { told["do"] = "skip".into(); told["why"] = "it is a symbolic link".into() }
            else if r["absent"] == true { meta.as_ref()?; told["do"] = "delete".into() }
            else if old.is_none() { told["do"] = "skip".into(); told["why"] = "its old contents are gone".into() }
            else if now == old { return None }
            else { told["do"] = "restore".into() }
            // (changed by somebody else after the agent)
            let left = self.index.get("left").and_then(|l| l.get(&path)).unwrap_or(&Value::Null);
            if told["do"] != "skip" && now.as_ref().is_some_and(|n| !left.is_null() && mark(n) != *left) { told["yours"] = true.into() }
            Some(Step { path: p, old, told })
        }).collect();
        out.sort_by(|a, b| a.path.cmp(&b.path));
        out
    }
    fn restore_checked(&mut self, turns: &[String]) -> (Value, HashSet<String>) {
        let (mut restored, mut removed, mut not, mut failed) = (0, 0, vec![], HashSet::new());
        for s in self.plan(turns) {
            let name = s.told["path"].as_str().unwrap_or("").to_string();
            let done = if !self.in_workspace(&s.path) {
                Err("outside the workspace".to_string())
            } else if has_symlink_parent(&s.path) {
                Err("path traverses a symbolic link".to_string())
            } else {
                match s.told["do"].as_str() {
                    Some("delete") => std::fs::remove_file(&s.path).map(|_| removed += 1).map_err(|e| e.to_string()),
                    Some("restore") => s.path.parent().map_or(Ok(()), std::fs::create_dir_all).and_then(|_| {
                        if s.path.symlink_metadata().is_ok_and(|m| m.file_type().is_symlink()) {
                            return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "refusing to overwrite symbolic link"));
                        }
                        std::fs::write(&s.path, s.old.unwrap_or_default())
                    }).map(|_| restored += 1).map_err(|e| e.to_string()),
                    _ => Err(s.told["why"].as_str().unwrap_or("unknown").to_string()),
                }
            };
            match done {
                Ok(()) => self.left(&s.path),
                Err(e) => {
                    failed.insert(s.path.to_string_lossy().into_owned());
                    not.push(json!(format!("{name} ({e})")));
                }
            }
        }
        self.refresh();
        (json!({ "restored": restored, "removed": removed, "not": not }), failed)
    }
    #[cfg(test)]
    fn restore(&mut self, turns: &[String]) -> Value { self.restore_checked(turns).0 }
    #[cfg(test)]
    fn forget(&mut self, turns: &[String]) { self.forget_except(turns, &HashSet::new()) }
    /// These messages are no more: what was kept for them goes, and contents nothing points to.
    /// Entries whose restore failed are retained so backup blobs are not lost.
    fn forget_except(&mut self, turns: &[String], keep_failed: &HashSet<String>) {
        for t in turns {
            if keep_failed.is_empty() {
                self.part_of("turns").shift_remove(t);
            } else if let Some(obj) = self.part_of("turns").get_mut(t).and_then(Value::as_object_mut) {
                obj.retain(|p, _| keep_failed.contains(p));
                if obj.is_empty() { self.part_of("turns").shift_remove(t); }
            }
        }
        let mut used_blobs = HashSet::new();
        let mut used_paths = HashSet::new();
        for t in self.part_of("turns").values() {
            for (p, r) in t.as_object().into_iter().flatten() {
                used_paths.insert(p.clone());
                if let Some(o) = r["old"].as_str() { used_blobs.insert(o.to_string()); }
            }
        }
        self.part_of("left").retain(|p, _| used_paths.contains(p));
        for f in std::fs::read_dir(&self.keep).into_iter().flatten().flatten() {
            let name = f.file_name().to_string_lossy().into_owned();
            if name != "index.json" && name != "index.json.corrupt" && !used_blobs.contains(&name) { let _ = std::fs::remove_file(f.path()); }
        }
        if self.keep.exists() { self.save() }
    }
}
struct Step { path: PathBuf, old: Option<Vec<u8>>, told: Value }

#[cfg(test)]
mod tests {
    use super::*;
    fn disk(name: &str, git: bool) -> (PathBuf, Disk) {
        let d = std::env::temp_dir().join(format!("hdisk-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("work")).unwrap();
        let d = d.canonicalize().unwrap();
        let w = d.join("work");
        std::fs::write(w.join("a.txt"), "one\ntwo\n").unwrap();
        if git {
            for a in [&["init", "-q"][..], &["add", "-A"], &["-c", "user.name=x", "-c", "user.email=x@x", "commit", "-qm", "x"]] { assert!(Command::new("git").arg("-C").arg(&w).args(a).status().unwrap().success()) }
        }
        (d.clone(), Disk::new(w.to_str().unwrap(), d.join("kept")))
    }
    fn run(d: &mut Disk, turn: &str, cmd: &str) -> Value {
        d.work(Job::Begin { call: "c".into() });
        d.work(Job::Command { call: "c".into(), text: cmd.into() });
        assert!(Command::new("sh").arg("-c").arg(cmd).current_dir(&d.folder).status().unwrap().success());
        match d.work(Job::End { call: "c".into(), entry: "e".into(), turn: turn.into() }) { Some(Found::Changed { files, .. }) => files, _ => Value::Null }
    }
    fn told(d: &mut Disk, turns: &[&str]) -> Vec<String> {
        d.plan(&turns.iter().map(|t| t.to_string()).collect::<Vec<_>>()).iter().map(|s| format!("{} {}{}", s.told["do"].as_str().unwrap(), s.told["path"].as_str().unwrap(), if s.told["yours"] == true { " yours" } else { "" })).collect()
    }
    #[test]
    fn a_shell_command_is_seen_and_undone() {
        for git in [true, false] {
            let (top, mut d) = disk(if git { "git" } else { "plain" }, git);
            d.work(Job::Look);
            let files = run(&mut d, "m1", "printf 'one\\n2\\n' > a.txt; echo new > b.txt");
            assert_eq!(files[0]["new"], "one\n2\n", "{files}");
            assert_eq!((files.as_array().unwrap().len(), &files[1]["old"]), (2, &json!("")));
            assert_eq!(run(&mut d, "m2", "cat a.txt > /dev/null"), Value::Null, "one that only reads");
            run(&mut d, "m2", "echo three >> a.txt; rm b.txt");
            assert_eq!(told(&mut d, &["m2"]), ["restore a.txt", "restore b.txt"]);
            assert_eq!(told(&mut d, &["m1", "m2"]), ["restore a.txt"], "what was made and deleted since is as before");
            std::fs::write(d.folder.join("a.txt"), "by hand").unwrap();
            assert_eq!(told(&mut d, &["m2"]), ["restore a.txt yours", "restore b.txt"]);
            d.restore(&["m2".into()]);
            assert_eq!(std::fs::read_to_string(d.folder.join("a.txt")).unwrap(), "one\n2\n");
            d.forget(&["m2".into()]);
            // (and after a new start all the same)
            let mut d = Disk::new(d.folder.to_str().unwrap(), d.keep.clone());
            assert_eq!(told(&mut d, &["m1"]), ["restore a.txt", "delete b.txt"]);
            let r = d.restore(&["m1".into()]);
            assert_eq!((&r["restored"], &r["removed"]), (&json!(1), &json!(1)));
            assert!(!d.folder.join("b.txt").exists());
            let _ = std::fs::remove_dir_all(top);
        }
    }
    #[test]
    fn nothing_is_guessed() {
        let (top, mut d) = disk("edits", false);
        let f = |n: &str| d.folder.join(n).to_str().unwrap().to_string();
        let (a, new, c) = (f("a.txt"), f("new.txt"), f("c.txt"));
        d.work(Job::Before { call: "1".into(), path: new.clone() });
        std::fs::write(&new, "x").unwrap();
        d.work(Job::Edited { turn: "m".into(), call: "1".into(), diffs: vec![(new, None, "x".into())], named: None });
        d.work(Job::Edited { turn: "m".into(), call: "2".into(), diffs: vec![(a.clone(), Some("two".into()), "2".into())], named: None }); // (only a piece of it)
        assert_eq!(told(&mut d, &["m"]), ["skip a.txt", "delete new.txt"]);
        d.work(Job::Told { turn: "m".into(), call: "2".into(), files: vec![(a.clone(), Was::Text("old\n".into()))] });
        d.work(Job::Edited { turn: "m".into(), call: "3".into(), diffs: vec![], named: Some(c) });
        assert_eq!(told(&mut d, &["m"]), ["restore a.txt", "skip c.txt", "delete new.txt"]);
        d.restore(&["m".into()]);
        assert_eq!(std::fs::read_to_string(a).unwrap(), "old\n");
        let _ = std::fs::remove_dir_all(top);
    }
    #[test]
    fn only_what_differs_is_shown() {
        let old: String = (1..=100).map(|n| format!("{n}\n")).collect();
        assert_eq!(part(&old, &old.replace("\n50\n", "\nfifty\n")), (46, "47\n48\n49\n50\n51\n52\n53\n".into(), "47\n48\n49\nfifty\n51\n52\n53\n".into()));
        assert_eq!(part("", "a\n"), (0, "".into(), "a\n".into()));
        assert_eq!(part(&old, &old), (0, "".into(), "".into()));
    }
    #[test]
    fn symlink_not_followed_and_failed_restore_keeps_backup() {
        let (top, mut d) = disk("sym", false);
        let outside = top.join("outside.txt");
        std::fs::write(&outside, "secret").unwrap();
        d.work(Job::Look);
        run(&mut d, "m1", "echo changed > a.txt");
        // Replace a.txt with a symlink pointing outside the workspace
        std::fs::remove_file(d.folder.join("a.txt")).unwrap();
        std::os::unix::fs::symlink(&outside, d.folder.join("a.txt")).unwrap();
        let (res, failed) = d.restore_checked(&["m1".into()]);
        assert_eq!(res["restored"], 0);
        assert!(!failed.is_empty(), "symlink restore must be refused");
        assert_eq!(std::fs::read_to_string(&outside).unwrap(), "secret", "outside file must never be overwritten");
        // Forgetting with failed paths must retain backup metadata so blobs are not destroyed
        d.forget_except(&["m1".into()], &failed);
        assert!(d.index["turns"].get("m1").is_some(), "failed path backup must be retained");
        // Files outside self.folder are never tracked or restored
        run(&mut d, "m2", &format!("echo touched > {}", outside.display()));
        assert!(told(&mut d, &["m2"]).is_empty(), "outside workspace files must not be tracked");
        let _ = std::fs::remove_dir_all(top);
    }
}
