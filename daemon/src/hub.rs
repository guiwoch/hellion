//! All sessions and all clients. One thread owns everything; the others only bring it events.
use crate::agent::Agent;
use crate::client::Client;
use crate::disk::{Disk, Found, Job};
use crate::schema::{self, SCHEMA};
use crate::session::{Ask, Session};
use crate::store::{self, Store, now};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};
use std::fs::OpenOptions;
use std::io::{Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

unsafe extern "C" {
    fn kill(pid: i32, sig: i32) -> i32;
}

static STOP_SIGNAL: AtomicBool = AtomicBool::new(false);
pub fn request_stop() { STOP_SIGNAL.store(true, Ordering::SeqCst); }

pub enum Event {
    Came(u64, Client),
    Asked(u64, Value),
    Left(u64),
    Said(String, u64, Value),   // session, run, message
    Ended(String, u64, String), // session, run, why
    Found(String, Found),              // session, what its disk's thread found
    Ran(String, String, bool, String), // session, entry, went well, output: a command one ran oneself
    Usage(String, Value),              // session, limits pools from provider CLI
    Stop,
}

/// What the list of sessions shows of each.
const LISTED: [&str; 11] = ["provider", "folder", "title", "agent_session", "state", "since", "took", "ended", "error", "used", "context"];
/// An agent nobody looks at and that does nothing ends after this long. It can be opened again.
const IDLE: Duration = Duration::from_secs(30 * 60);

struct DiskWorker { tx: Sender<Job>, join: Option<JoinHandle<()>> }
impl DiskWorker {
    fn finish(mut self) {
        drop(self.tx);
        if let Some(j) = self.join.take() { let _ = j.join(); }
    }
}
struct Open {
    s: Session,
    agent: Option<Agent>,
    disk: Option<DiskWorker>,
    shells: Arc<Mutex<HashSet<u32>>>,
    seen: HashSet<u64>,
    quiet: Instant,
    unsaved: bool,
}
impl Open {
    fn kill_shells(&self) {
        let pids: Vec<u32> = self.shells.lock().unwrap_or_else(|e| e.into_inner()).drain().collect();
        for pid in pids { unsafe { kill(-(pid as i32), 9); } }
    }
}

pub struct Hub {
    dir: PathBuf,
    events: Sender<Event>,
    providers: Value,
    clients: HashMap<u64, Client>,
    listing: HashSet<u64>, // the clients that follow the list
    listed: HashMap<String, Map<String, Value>>,
    open: HashMap<String, Open>,
    runs: u64,
    linger: Duration, // without a client or an agent until it ends
    alone: Instant,
    flushed: Instant,
    trace: bool, // HELLION_TRACE=1: log raw ACP JSON-RPC frames to sessions/<id>.trace.jsonl
    answers: Vec<(Ask, Result<Value, String>)>, // told after the news of what was done
}

impl Hub {
    pub fn new(dir: &Path, events: Sender<Event>, providers: Value, linger: u64) -> std::io::Result<Hub> {
        std::fs::create_dir_all(dir.join("sessions"))?;
        let mut listed = HashMap::new();
        for f in std::fs::read_dir(dir.join("sessions"))?.flatten() {
            let path = f.path();
            let Some(fname) = path.file_name().and_then(|n| n.to_str()) else { continue };
            if fname.ends_with(".trace.jsonl") { continue }
            let Some(id) = fname.strip_suffix(".jsonl") else { continue };
            // the facts beside the log are only a copy: without them the log is read
            let facts = std::fs::read_to_string(path.with_extension("json")).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).and_then(|v| v.as_object().cloned());
            let mut facts = match facts {
                Some(f) => f,
                None => match Store::open(&path) {
                    Ok(store) => facts_of(&Session::new(store)),
                    Err(e) => { eprintln!("{}: {e}", path.display()); continue }
                },
            };
            if facts.is_empty() { continue }
            if facts.get("state") != Some(&json!("failed")) { facts.insert("state".into(), "off".into()); }
            facts.remove("since");
            listed.insert(id.to_string(), facts);
        }
        let now_i = Instant::now();
        let flushed = now_i.checked_sub(Duration::from_secs(1)).unwrap_or(now_i);
        let trace = std::env::var("HELLION_TRACE").is_ok_and(|v| !v.is_empty() && v != "0");
        Ok(Hub { dir: dir.into(), events, providers, clients: HashMap::new(), listing: HashSet::new(), listed, open: HashMap::new(), runs: 0, linger: Duration::from_millis(linger), alone: now_i, flushed, trace, answers: vec![] })
    }

    pub fn run(mut self, events: Receiver<Event>) {
        loop {
            if STOP_SIGNAL.load(Ordering::SeqCst) { break }
            let busy = self.open.values().any(|o| o.unsaved || o.s.is_waited_for());
            let wait = if busy { Duration::from_millis(250) } else { self.linger.clamp(Duration::from_millis(50), Duration::from_millis(250)) };
            match events.recv_timeout(wait) {
                Ok(Event::Stop) | Err(RecvTimeoutError::Disconnected) => break,
                Ok(e) => self.take(e),
                Err(RecvTimeoutError::Timeout) => {}
            }
            self.deliver();
            self.tidy();
            if !self.clients.is_empty() || self.open.values().any(|o| o.agent.is_some()) { self.alone = Instant::now() }
            else if self.alone.elapsed() > self.linger { break }
        }
        let sessions_dir = self.dir.join("sessions");
        for (id, mut o) in self.open.drain() {
            o.kill_shells();
            if let Some(a) = o.agent.take() { a.stop_now(); o.s.over(None) }
            o.s.book.store.flush();
            let path = sessions_dir.join(format!("{id}.json"));
            let new = path.with_extension("new");
            let _ = OpenOptions::new().create(true).write(true).truncate(true).mode(0o600).open(&new)
                .and_then(|mut f| f.write_all(Value::from(facts_of(&o.s)).to_string().as_bytes()))
                .and_then(|_| std::fs::rename(&new, &path));
            if let Some(d) = o.disk.take() { d.finish(); }
        }
    }

    fn file(&self, id: &str) -> PathBuf { self.dir.join("sessions").join(format!("{id}.jsonl")) }
    fn trace_acp(&self, id: &str, dir: &str, msg: &Value) {
        if !self.trace { return }
        let path = self.dir.join("sessions").join(format!("{id}.trace.jsonl"));
        if let Ok(mut f) = OpenOptions::new().create(true).append(true).mode(0o600).open(path) {
            let _ = writeln!(f, "{}", json!({ "t": now(), "dir": dir, "msg": msg }));
        }
    }

    fn take(&mut self, e: Event) {
        match e {
            Event::Came(id, c) => { self.clients.insert(id, c); }
            Event::Left(id) => {
                self.clients.remove(&id);
                self.listing.remove(&id);
                for o in self.open.values_mut() { o.seen.remove(&id); }
            }
            Event::Asked(id, msg) => {
                if let Some(answer) = self.asked(id, &msg) { self.answers.push(((id, msg["id"].clone()), answer)) }
            }
            Event::Said(id, run, msg) => if self.open.get(&id).is_some_and(|o| o.agent.as_ref().is_some_and(|a| a.run == run)) {
                self.trace_acp(&id, "in", &msg);
                self.open.get_mut(&id).unwrap().s.heard(&msg);
            },
            Event::Ended(id, run, why) => if let Some(o) = self.open.get_mut(&id).filter(|o| o.agent.as_ref().is_some_and(|a| a.run == run)) { o.agent = None; o.s.over(Some(why)) },
            Event::Found(id, f) => match f {
                Found::Changed { .. } => {
                    if self.load(&id).is_ok() { self.open.get_mut(&id).unwrap().s.found(f); }
                }
                Found::Answer(ask, r) => match self.open.get_mut(&id) {
                    Some(o) => o.s.found(Found::Answer(ask, r)),
                    None => self.answers.push((ask, r)),
                },
                Found::Rewound(ask, r) => match self.open.get_mut(&id) {
                    Some(o) => o.s.found(Found::Rewound(ask, r)),
                    None => if let Some(a) = ask { self.answers.push((a, r)); },
                },
            },
            Event::Ran(id, entry, ok, output) => {
                if let Some(o) = self.open.get_mut(&id) {
                    if o.s.book.store.get(&entry).is_some_and(|e| e["state"] == "running") {
                        o.s.ran(&entry, ok, output);
                    }
                }
            }
            Event::Usage(id, pools) => if let Some(o) = self.open.get_mut(&id) { o.s.set_limits(pools) },
            Event::Stop => {}
        }
    }

    fn answer(&mut self, (client, id): Ask, r: Result<Value, String>) {
        let v = match r { Ok(v) => json!({ "re": id, "ok": v }), Err(e) => json!({ "re": id, "no": e }) };
        self.tell(client, &v);
    }
    fn tell(&mut self, client: u64, v: &Value) {
        // (one that doesn't read is let go: it can join again from its last number)
        if self.clients.get(&client).is_some_and(|c| !c.tell(v)) { self.clients.remove(&client); let _ = self.events.send(Event::Left(client)); }
    }

    // what clients ask ------------------------------------------------------------------

    /// { id, do, … } -> the answer, or nothing when it comes later
    fn asked(&mut self, client: u64, msg: &Value) -> Option<Result<Value, String>> {
        let what = msg["do"].as_str().unwrap_or("");
        let mut x = msg.as_object().cloned().unwrap_or_default();
        x.remove("do");
        x.remove("id");
        let a = match schema::check(what, &x) { Ok(a) => a, Err(e) => return Some(Err(e)) };
        match what {
            "schema" => return Some(Ok(SCHEMA.clone())),
            "join" => return Some(self.join(client, x.get("session").and_then(Value::as_str).unwrap_or(""), x.get("from").and_then(Value::as_u64), x.get("epoch").and_then(Value::as_str))),
            "leave" => {
                match x.get("session").and_then(Value::as_str) { None | Some("") => { self.listing.remove(&client); } Some(s) => if let Some(o) = self.open.get_mut(s) { o.seen.remove(&client); } }
                return Some(Ok(json!({})));
            }
            "daemon.stop" => { let _ = self.events.send(Event::Stop); return Some(Ok(json!({}))) }
            "sessions" => return Some(Ok(self.list())),
            "session.new" => return Some(self.new_session(&x)),
            _ => {}
        }
        let id = x["session"].as_str().unwrap_or("").to_string();
        if let Err(e) = self.load(&id) { return Some(Err(e)) }
        let o = self.open.get_mut(&id).unwrap();
        if let Err(e) = schema::allowed(what, a, o.s.state(), o.s.get("can")) { return Some(Err(e)) }
        match what {
            "session.open" => { let env = x.get("env").and_then(Value::as_object).cloned(); Some(self.start(&id, env.as_ref())) }
            "session.close" => {
                o.kill_shells();
                if o.agent.take().is_some() { o.s.over(None) }
                Some(Ok(json!({})))
            }
            "session.forget" => {
                if let Some(mut o) = self.open.remove(&id) {
                    o.kill_shells();
                    if let Some(d) = o.disk.take() { d.finish(); }
                }
                self.listed.remove(&id);
                for f in [self.file(&id), self.file(&id).with_extension("json"), self.dir.join("sessions").join(format!("{id}.trace.jsonl"))] { let _ = std::fs::remove_file(f); }
                let _ = std::fs::remove_dir_all(self.file(&id).with_extension("files"));
                let news = json!({ "session": id, "list": true, "remove": true });
                for c in self.listing.clone() { self.tell(c, &news) }
                Some(Ok(json!({})))
            }
            _ => o.s.act(what, &x, (client, msg["id"].clone())),
        }
    }

    fn list(&self) -> Value {
        let mut all: Vec<(&String, &Map<String, Value>)> = self.listed.iter().collect();
        all.sort_by_key(|(_, f)| std::cmp::Reverse(f.get("used").and_then(Value::as_u64).unwrap_or(0)));
        json!({ "daemon_version": env!("CARGO_PKG_VERSION"), "sessions": all.into_iter().map(|(id, f)| json!({ "session": id, "set": f })).collect::<Vec<_>>() })
    }

    /// All as it is now and the number of it, then every change; or with `from` and matching `epoch`, what came after that number.
    fn join(&mut self, client: u64, id: &str, from: Option<u64>, epoch: Option<&str>) -> Result<Value, String> {
        if id.is_empty() {
            self.listing.insert(client);
            return Ok(self.list());
        }
        self.load(id)?;
        let path = self.file(id);
        let o = self.open.get_mut(id).unwrap();
        // (what is on its way to others goes to them first, so this one starts where the rest stand)
        o.s.book.store.flush();
        o.seen.insert(client);
        let n = o.s.book.store.n;
        let cur_epoch = o.s.book.store.epoch.clone();
        if let Some(from) = from.filter(|f| *f <= n && epoch == Some(cur_epoch.as_str())) {
            if let Some(news) = store::since(&path, from) { return Ok(json!({ "n": n, "epoch": cur_epoch, "daemon_version": env!("CARGO_PKG_VERSION"), "news": news })) }
        }
        Ok(json!({ "n": n, "epoch": cur_epoch, "daemon_version": env!("CARGO_PKG_VERSION"), "things": o.s.book.store.all() }))
    }

    fn load(&mut self, id: &str) -> Result<(), String> {
        if self.open.contains_key(id) { return Ok(()) }
        if !self.listed.contains_key(id) { return Err(format!("there is no session {id:?}")) }
        let mut s = Session::new(Store::open(&self.file(id)).map_err(|e| e.to_string())?);
        s.book.news.clear(); // (that it is off now: whoever joins gets it all as it is)
        self.open.insert(id.into(), Open { s, agent: None, disk: None, shells: Arc::new(Mutex::new(HashSet::new())), seen: HashSet::new(), quiet: Instant::now(), unsaved: true });
        Ok(())
    }

    fn new_session(&mut self, x: &Map<String, Value>) -> Result<Value, String> {
        let provider = x["provider"].as_str().unwrap();
        if self.providers[provider].is_null() { return Err(format!("there is no provider {provider:?}")) }
        let theirs = x.get("agent_session").and_then(Value::as_str).filter(|t| !t.is_empty());
        if let Some((id, _)) = self.listed.iter().find(|(_, f)| theirs.is_some() && f.get("provider") == Some(&x["provider"]) && f.get("agent_session").and_then(Value::as_str) == theirs) { return Ok(json!({ "session": id })) }
        if let Some((id, _)) = self.open.iter().find(|(_, o)| theirs.is_some() && o.s.get("provider") == &x["provider"] && o.s.get("agent_session").as_str() == theirs) { return Ok(json!({ "session": id })) }
        let folder = Path::new(x["folder"].as_str().unwrap()).canonicalize().map_err(|e| format!("{}: {e}", x["folder"]))?;
        let mut id = format!("{:x}", now());
        while self.listed.contains_key(&id) || self.open.contains_key(&id) { id.push('a') }
        let path = self.file(&id);
        let mut s = Session::new(Store::open(&path).map_err(|e| e.to_string())?);
        s.book.set("session", "session", json!({ "provider": provider, "folder": folder, "state": "off", "used": now() }));
        if let Some(t) = theirs { s.adopt(t, x.get("title").unwrap_or(&Value::Null)) }
        self.open.insert(id.clone(), Open { s, agent: None, disk: None, shells: Arc::new(Mutex::new(HashSet::new())), seen: HashSet::new(), quiet: Instant::now(), unsaved: true });
        if let Err(e) = self.start(&id, x.get("env").and_then(Value::as_object)) {
            self.open.remove(&id);
            self.listed.remove(&id);
            let _ = std::fs::remove_file(&path);
            return Err(e);
        }
        Ok(json!({ "session": id }))
    }

    fn start(&mut self, id: &str, env: Option<&Map<String, Value>>) -> Result<Value, String> {
        if let Some(env) = env {
            for (k, v) in env {
                if !v.is_string() && !v.is_null() {
                    return Err(format!("env.{k} must be a string or null"));
                }
            }
        }
        self.runs += 1;
        let o = self.open.get_mut(id).unwrap();
        if let Some(env) = env { o.s.book.set("session", "session", json!({ "env": env })) }
        let env = o.s.get("env").as_object().cloned();
        let text = |f: &str| o.s.get(f).as_str().unwrap_or("").to_string();
        let command: Vec<String> = self.providers[text("provider")]["command"].as_array().into_iter().flatten().filter_map(Value::as_str).map(String::from).collect();
        match Agent::start(id, self.runs, &command, &text("folder"), env.as_ref(), self.events.clone()) {
            Ok(a) => { o.agent = Some(a); o.s.start(); Ok(json!({ "session": id })) }
            Err(e) => { o.s.over(Some(e.clone())); Err(e) }
        }
    }

    // what comes of it ---------------------------------------------------------------------

    fn deliver(&mut self) {
        for id in self.open.keys().cloned().collect::<Vec<_>>() {
            let o = self.open.get_mut(&id).unwrap();
            if !o.s.alive { o.agent = None }
            let out = std::mem::take(&mut o.s.to_agent);
            if let Some(a) = &o.agent {
                for m in &out { a.say(m) }
                if self.trace && !out.is_empty() {
                    let path = self.dir.join("sessions").join(format!("{id}.trace.jsonl"));
                    if let Ok(mut f) = OpenOptions::new().create(true).append(true).mode(0o600).open(path) {
                        for m in &out { let _ = writeln!(f, "{}", json!({ "t": now(), "dir": "out", "msg": m })); }
                    }
                }
            }
            for j in std::mem::take(&mut o.s.to_disk) {
                let disk = o.disk.get_or_insert_with(|| watch(&id, o.s.get("folder").as_str().unwrap_or("/"), self.dir.join("sessions").join(format!("{id}.files")), self.events.clone()));
                if let Err(std::sync::mpsc::SendError(failed)) = disk.tx.send(j) {
                    o.disk = None;
                    match failed {
                        Job::Plan { ask, .. } => self.answers.push((ask, Err("disk helper stopped".into()))),
                        Job::Back { ask, .. } => o.s.found(Found::Rewound(ask, Err("disk helper stopped".into()))),
                        _ => {}
                    }
                }
            }
            for (entry, command) in std::mem::take(&mut o.s.to_run) { run(&id, entry, command, &o.s, o.shells.clone(), self.events.clone()) }
            if std::mem::take(&mut o.s.to_usage) { fetch_usage(&id, &o.s, self.events.clone()) }
            let (news, replies) = (std::mem::take(&mut o.s.book.news), std::mem::take(&mut o.s.replies));
            if !news.is_empty() || !out.is_empty() { o.quiet = Instant::now(); o.unsaved = true; }
            let seen: Vec<u64> = o.seen.iter().copied().collect();
            let listed = news.iter().any(|n| n["thing"] == "session");
            for mut n in news {
                n["session"] = id.as_str().into();
                for c in &seen { self.tell(*c, &n) }
            }
            if listed { self.relist(&id) }
            self.answers.extend(replies);
        }
        for (ask, r) in std::mem::take(&mut self.answers) { self.answer(ask, r) }
    }
    fn relist(&mut self, id: &str) {
        let facts = facts_of(&self.open[id].s);
        let old = self.listed.insert(id.into(), facts.clone()).unwrap_or_default();
        let mut set: Map<String, Value> = facts.iter().filter(|(k, v)| old.get(*k) != Some(v)).map(|(k, v)| (k.clone(), v.clone())).collect();
        for k in old.keys().filter(|k| !facts.contains_key(*k)) { set.insert(k.clone(), Value::Null); }
        if set.is_empty() { return }
        let news = json!({ "session": id, "list": true, "set": set });
        for c in self.listing.clone() { self.tell(c, &news) }
    }

    /// To disk, at most four times a second; and what nobody needs any more goes out of memory.
    fn tidy(&mut self) {
        if self.flushed.elapsed() < Duration::from_millis(250) { return }
        self.flushed = Instant::now();
        let dir = self.dir.join("sessions");
        let mut relisted = vec![];
        self.open.retain(|id, o| {
            o.s.tick();
            if o.unsaved {
                o.unsaved = false;
                o.s.book.store.flush();
                let path = dir.join(format!("{id}.json"));
                let new = path.with_extension("new");
                let wrote = OpenOptions::new().create(true).write(true).truncate(true).mode(0o600).open(&new)
                    .and_then(|mut f| f.write_all(Value::from(facts_of(&o.s)).to_string().as_bytes()))
                    .and_then(|_| std::fs::rename(&new, &path));
                if let Err(e) = wrote { eprintln!("{}: {e}", path.display()) }
            }
            let still = o.seen.is_empty() && o.s.book.news.is_empty() && o.s.replies.is_empty();
            if still && o.s.state() == "idle" && !o.s.busy_beside() && o.quiet.elapsed() > IDLE {
                o.agent = None;
                o.s.over(None);
                o.s.book.news.clear(); // (nobody is watching; avoids stale news before a future join reply)
                o.unsaved = true;
                relisted.push(id.clone());
                return true;
            }
            !(still && o.agent.is_none() && !o.unsaved)
        });
        for id in relisted { self.relist(&id); }
    }
}

/// The thread that looks after what a session changes on disk; it ends with the sender.
fn watch(id: &str, folder: &str, keep: PathBuf, hub: Sender<Event>) -> DiskWorker {
    let (tx, rx) = std::sync::mpsc::channel();
    let (id, folder) = (id.to_string(), folder.to_string());
    let join = std::thread::spawn(move || {
        let mut d = Disk::new(&folder, keep);
        for j in rx { if let Some(f) = d.work(j) { if hub.send(Event::Found(id.clone(), f)).is_err() { return } } }
    });
    DiskWorker { tx, join: Some(join) }
}
fn read_tail<R: Read>(mut r: R, limit: usize) -> (Vec<u8>, bool) {
    let mut buf = Vec::new();
    let mut chunk = [0u8; 8192];
    let mut truncated = false;
    loop {
        match r.read(&mut chunk) {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                buf.extend_from_slice(&chunk[..n]);
                if buf.len() > limit * 2 {
                    let drop = buf.len() - limit;
                    buf.drain(..drop);
                    truncated = true;
                }
            }
        }
    }
    if buf.len() > limit {
        let drop = buf.len() - limit;
        buf.drain(..drop);
        truncated = true;
    }
    (buf, truncated)
}
/// A command one runs oneself, where the session works.
fn run(id: &str, entry: String, command: String, s: &Session, shells: Arc<Mutex<HashSet<u32>>>, hub: Sender<Event>) {
    const MOST: usize = 256 * 1024; // bytes of what it says: the end of it
    let shell = std::env::var("SHELL").ok().filter(|v| !v.is_empty()).unwrap_or_else(|| "sh".into());
    let mut c = Command::new(shell);
    c.arg("-c").arg(&command).current_dir(s.get("folder").as_str().unwrap_or("/"))
        .stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).process_group(0);
    for (k, v) in s.get("env").as_object().into_iter().flatten() { match v.as_str() { Some(v) => c.env(k, v), None => c.env_remove(k) }; }
    let id = id.to_string();
    std::thread::spawn(move || {
        let (ok, mut text, mut cut) = match c.spawn() {
            Err(e) => (false, e.to_string(), false),
            Ok(mut child) => {
                let pid = child.id();
                shells.lock().unwrap_or_else(|e| e.into_inner()).insert(pid);
                let out_h = child.stdout.take().map(|r| std::thread::spawn(move || read_tail(r, MOST)));
                let err_h = child.stderr.take().map(|r| std::thread::spawn(move || read_tail(r, MOST)));
                let status = child.wait();
                shells.lock().unwrap_or_else(|e| e.into_inner()).remove(&pid);
                let (out_b, out_cut) = out_h.and_then(|h| h.join().ok()).unwrap_or_default();
                let (err_b, err_cut) = err_h.and_then(|h| h.join().ok()).unwrap_or_default();
                let all: Vec<String> = [&out_b, &err_b].iter().map(|b| String::from_utf8_lossy(b).trim_end().to_string()).filter(|t| !t.is_empty()).collect();
                match status {
                    Ok(st) => (st.success(), if all.is_empty() { format!("({st})") } else { all.join("\n") }, out_cut || err_cut),
                    Err(e) => (false, e.to_string(), false),
                }
            }
        };
        if text.len() > MOST {
            let mut at = text.len() - MOST;
            while !text.is_char_boundary(at) { at += 1 }
            text = text[at..].to_string();
            cut = true;
        }
        if cut { text = format!("…\n{text}"); }
        let _ = hub.send(Event::Ran(id, entry, ok, text));
    });
}

fn fetch_usage(id: &str, s: &Session, hub: Sender<Event>) {
    let mut c = Command::new("agy");
    c.args(["usage", "--json"]).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    for (k, v) in s.get("env").as_object().into_iter().flatten() { match v.as_str() { Some(v) => c.env(k, v), None => c.env_remove(k) }; }
    let (id, model) = (id.to_string(), s.model_name());
    std::thread::spawn(move || {
        let Ok(mut child) = c.spawn() else { return };
        let out_h = child.stdout.take().map(|r| std::thread::spawn(move || read_tail(r, 1024 * 1024).0));
        let deadline = Instant::now() + Duration::from_secs(10);
        let status = loop {
            match child.try_wait() {
                Ok(Some(st)) => break Some(st),
                Ok(None) if Instant::now() >= deadline => { let _ = child.kill(); let _ = child.wait(); break None }
                Ok(None) => std::thread::sleep(Duration::from_millis(50)),
                Err(_) => break None,
            }
        };
        let Some(st) = status else { return };
        if !st.success() { return }
        let Some(stdout) = out_h.and_then(|h| h.join().ok()) else { return };
        let Ok(raw) = serde_json::from_slice::<Value>(&stdout) else { return };
        if let Some(pools) = crate::provider::agy_pools(&raw, model.as_deref()) {
            let _ = hub.send(Event::Usage(id, pools));
        }
    });
}

fn facts_of(s: &Session) -> Map<String, Value> {
    LISTED.iter().filter(|f| !s.get(f).is_null()).map(|f| (f.to_string(), s.get(f).clone())).collect()
}
