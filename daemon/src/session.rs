//! One session's life: it starts, takes messages, asks, ends. No processes and no sockets: what goes to the agent waits
//! in `to_agent`, what goes to clients in `book.news` and `replies`, until the hub takes it.
use crate::acp::{Asked, Reader, options};
use crate::disk::{Found, Job};
use crate::prompt;
use crate::provider;
use crate::store::{Book, Change, Store, now};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

/// Who asked, and under which number of theirs.
pub type Ask = (u64, Value);

enum Wait { Init, New, Load, Prompt, Steer(String, Vec<String>), Option(String, Value), Background, StopTask, Limits, Rewind(Back), Anew(Back) }
/// to before this message; with the files or not
struct Back { entry: String, files: bool }
struct Waiting { what: Wait, ask: Option<Ask>, until: Option<Instant> }

const PATIENCE: Duration = Duration::from_secs(15); // how long an agent has to answer what somebody waits for
const STARTUP: Duration = Duration::from_secs(30);  // how long init/new/load may take
const REWIND: Duration = Duration::from_secs(60);   // (it starts anew for that)

#[derive(Default)]
pub struct Session {
    pub book: Book,
    pub to_agent: Vec<Value>,
    pub replies: Vec<(Ask, Result<Value, String>)>,
    reader: Reader,
    theirs: String, // the agent's id of it
    next: u64,
    waiting: HashMap<u64, Waiting>,
    asked: HashMap<String, Asked>,
    prompting: bool,
    steered: HashMap<String, Value>, // messages on their way into the running turn -> the agent's name for them
    turn_tokens: HashMap<String, u64>, // messageId -> output tokens reported this turn (deduped)
    plain: HashSet<&'static str>,    // options the agent has in the old way: model, mode
    replay: Vec<Value>,              // what it told of old times, while that is known here already
    tells_taken: bool,
    rewinding: bool,
    pub to_disk: Vec<Job>,
    pub to_run: Vec<(String, String)>, // entry, command: what one runs oneself
    pub to_usage: bool,                // ask provider CLI for usage (e.g. agy)
    usage_at: Option<Instant>,
    pub alive: bool,
}

fn said(err: &Value) -> Option<String> {
    if err.is_null() { return None }
    let of = |v: &Value| v.as_str().map(str::trim).filter(|s| !s.is_empty() && *s != "Internal error").map(String::from);
    let d = &err["data"];
    Some(of(&err["message"]).or(of(&d["details"])).or(of(&d["message"])).or(of(&d["error"])).or(of(d)).unwrap_or("error".into()).replace('\n', " · "))
}

impl Session {
    pub fn new(store: Store) -> Session {
        let mut s = Session { book: Book { store, news: vec![] }, ..Default::default() };
        s.reader.remember(&s.book);
        s.theirs = s.get("agent_session").as_str().unwrap_or("").into();
        if s.book.store.get("session").is_some() && s.state() != "off" && s.state() != "failed" { s.over(None) }
        s
    }
    /// It is one the agent has already: that is loaded instead of a new one.
    pub fn adopt(&mut self, theirs: &str, title: &Value) {
        self.theirs = theirs.into();
        self.tell(json!({ "agent_session": theirs, "title": title }));
    }
    pub fn get(&self, field: &str) -> &Value { self.book.store.field("session", field) }
    pub fn state(&self) -> &str { self.get("state").as_str().unwrap_or("off") }
    pub fn busy_beside(&self) -> bool {
        self.book.store.each("task").any(|(_, t)| t["state"] == "running")
            || self.book.store.each("entry").any(|(_, e)| e.get("own") == Some(&json!(true)) && e["state"] == "running")
    }
    fn tell(&mut self, fields: Value) { self.book.set("session", "session", fields) }

    fn request(&mut self, method: &str, params: Value, what: Wait, ask: Option<Ask>) {
        self.next += 1;
        self.to_agent.push(json!({ "jsonrpc": "2.0", "id": self.next, "method": method, "params": params }));
        let until = if ask.is_some() {
            Some(Instant::now() + PATIENCE)
        } else if matches!(what, Wait::Init | Wait::New | Wait::Load) {
            Some(Instant::now() + STARTUP)
        } else {
            None
        };
        self.waiting.insert(self.next, Waiting { what, ask, until });
    }

    // beginning and end -------------------------------------------------------------

    pub fn start(&mut self) {
        self.alive = true;
        self.tell(json!({ "state": "starting", "error": null, "ended": null }));
        self.request("initialize", json!({
            "protocolVersion": 1,
            "clientInfo": { "name": "hellion", "version": env!("CARGO_PKG_VERSION") },
            "clientCapabilities": provider::init_capabilities()
        }), Wait::Init, None);
    }

    /// The agent is gone. why: nothing when that was wanted.
    pub fn over(&mut self, why: Option<String>) {
        self.alive = false;
        self.reader = Reader::default();
        self.reader.remember(&self.book);
        for id in self.asked.drain().map(|(id, _)| id).collect::<Vec<_>>() { self.book.set("question", &id, json!({ "state": "dismissed" })) }
        let mut cut: Vec<(&'static str, String, Value)> = vec![];
        for (id, e) in self.book.store.each("entry") {
            if e.contains_key("live") { cut.push(("entry", id.into(), json!({ "live": null }))) }
            else if e.get("state") == Some(&json!("running")) { cut.push(("entry", id.into(), json!({ "state": "failed" }))) }
        }
        for (id, q) in self.book.store.each("question") { if q["state"] == "waiting" { cut.push(("question", id.into(), json!({ "state": "dismissed" }))) } }
        for (id, t) in self.book.store.each("task") { if t["state"] == "running" { cut.push(("task", id.into(), json!({ "state": "stopped", "ended": now() }))) } }
        for (thing, id, f) in cut { self.book.set(thing, &id, f) }
        self.back_to_draft();
        for w in self.waiting.drain().map(|(_, w)| w).collect::<Vec<_>>() {
            if let Some(a) = w.ask { self.replies.push((a, Err("the agent ended".into()))) }
        }
        (self.prompting, self.rewinding, self.to_agent) = (false, false, vec![]);
        self.to_disk.push(Job::Settle);
        self.steered.clear();
        let worked = self.get("since").as_u64();
        self.tell(json!({ "state": if why.is_some() { "failed" } else { "off" }, "error": why, "since": null }));
        if let Some(t) = worked { self.tell(json!({ "took": now().saturating_sub(t), "ended": "failed" })) }
    }

    fn ready(&mut self, res: &Value, loaded: bool) {
        self.reader.settle_all(&mut self.book);
        if loaded { self.catch_up() }
        (self.reader.replaying, self.reader.deaf) = (false, false);
        let opts = self.offered(res);
        self.tell(json!({ "agent_session": self.theirs, "options": opts }));
        self.mood(None);
        if self.get("can")["limits"] == true { self.request("quota/status", json!({}), Wait::Limits, None) }
        else { self.want_usage(); }
        self.go_on();
    }
    pub fn model_name(&self) -> Option<String> {
        let o = self.get("options").as_array()?.iter().find(|o| o["what"] == "model" || o["id"] == "model")?;
        let val = &o["value"];
        o["choices"].as_array().and_then(|cs| cs.iter().find(|c| c["value"] == *val)).and_then(|c| c["name"].as_str()).or_else(|| val.as_str()).map(String::from)
    }
    fn want_usage(&mut self) {
        if self.get("provider").as_str() != Some("agy") { return }
        if self.usage_at.is_some_and(|t| t.elapsed() < Duration::from_secs(30)) { return }
        self.usage_at = Some(Instant::now());
        self.to_usage = true;
    }
    pub fn set_limits(&mut self, pools: Value) { self.tell(json!({ "limits": pools })); }
    /// what a session of the agent's is, and what can be chosen in it
    fn offered(&mut self, res: &Value) -> Value {
        if let Some(id) = res["sessionId"].as_str() { self.theirs = id.into() }
        let mut opts = options(&res["configOptions"]);
        for (what, all, now_at, id) in [("model", "models", "currentModelId", "modelId"), ("mode", "modes", "currentModeId", "id")] {
            let (m, list) = (&res[all], opts.as_array_mut().expect("options"));
            if m.is_null() || list.iter().any(|o| o["id"] == what || o["what"] == what) { continue }
            let choices: Vec<Value> = m[if what == "model" { "availableModels" } else { "availableModes" }].as_array().into_iter().flatten()
                .map(|c| json!({ "value": c[id], "name": c["name"], "about": c["description"] })).collect();
            list.push(json!({ "id": what, "name": what, "what": what, "value": m[now_at], "choices": choices }));
            self.plain.insert(what);
        }
        opts
    }

    /// An old session's own memory of itself: taken over only when it knows more than is known here.
    fn catch_up(&mut self) {
        let told = std::mem::take(&mut self.replay);
        let (mut theirs, mut last): (Vec<(usize, String, Value)>, bool) = (vec![], false);
        for (idx, p) in told.iter().enumerate() {
            let u = &p["update"];
            if p["sessionId"] != self.theirs || provider::parent_tool_use_id(u).is_some() { continue }
            let mine = u["sessionUpdate"] == "user_message_chunk";
            if mine && !last { theirs.push((idx, String::new(), Value::Null)) }
            if let Some(t) = theirs.last_mut() {
                if mine { t.1 += u["content"]["text"].as_str().unwrap_or("") }
                let back = &u["capabilities"]["rewind"];
                if t.2.is_null() && u["cursorId"].as_str().is_some_and(|c| c.starts_with("before:")) && !back.is_null() && back != false { t.2 = u["cursorId"].clone() }
            }
            if u["sessionUpdate"] != "cursor_update" { last = mine }
        }
        let ours: Vec<(String, String, bool)> = self.book.store.each("entry").filter(|(_, e)| e["kind"] == "message" && e.get("task").is_none() && e.get("own").is_none())
            .map(|(id, e)| (id.to_string(), prompt::plain(&e["parts"]), e.get("cursor").is_some())).collect();
        // Match cursors for existing local messages that can't be confused with another.
        for (id, text, known) in &ours {
            let same: Vec<_> = theirs.iter().filter(|t| t.1.trim() == text.trim()).collect();
            if !known && same.len() == 1 && ours.iter().filter(|o| o.1.trim() == text.trim()).count() == 1 && !same[0].2.is_null() {
                self.book.set("entry", id, json!({ "cursor": same[0].2 }));
            }
        }
        if theirs.len() <= ours.len() { return }
        // Preserve local history (timestamps, !command entries, shell diffs, and index.json turn IDs)
        // and append only the missing tail turns from the agent's replay.
        let start = if ours.is_empty() { 0 } else { theirs[ours.len()].0 };
        self.reader.settle_all(&mut self.book);
        self.reader.deaf = false;
        self.reader.replaying = true;
        for p in &told[start..] { self.reader.update(&mut self.book, p, &self.theirs) }
        self.reader.settle_all(&mut self.book);
    }

    // what it is at --------------------------------------------------------------------

    /// Works out the state from what is going on. end: how the last work ended, if it just did.
    fn mood(&mut self, end: Option<(&str, Option<String>)>) {
        let turn = self.book.store.each("task").any(|(_, t)| t["kind"] == "turn" && t["state"] == "running");
        let state = if !self.asked.is_empty() { "waiting" } else if self.prompting || turn { "working" } else { "idle" };
        let since = self.get("since").as_u64();
        if state == "idle" {
            let mut f = json!({ "state": state, "since": null });
            if let Some(t) = since {
                f["took"] = now().saturating_sub(t).into();
                f["ended"] = "done".into();
            }
            if let Some((how, error)) = end { f["ended"] = how.into(); f["error"] = error.into(); }
            self.tell(f);
        } else {
            let mut f = json!({ "state": state, "since": since.unwrap_or_else(now) });
            if let Some((how, error)) = end {
                f["ended"] = how.into();
                f["error"] = error.into();
            } else {
                f["ended"] = Value::Null;
                f["error"] = Value::Null;
            }
            self.tell(f);
        }
    }

    // messages -------------------------------------------------------------------------

    fn send(&mut self, parts: Value) -> Value {
        if self.get("title").is_null() {
            let first: String = prompt::plain(&parts).split_whitespace().collect::<Vec<_>>().join(" ").chars().take(50).collect();
            if !first.is_empty() { self.tell(json!({ "title": first })) }
        }
        self.tell(json!({ "draft": null, "used": now() }));
        let id = self.book.add("entry", 'e', json!({ "kind": "message", "at": now(), "parts": parts, "state": "queued" }));
        if self.prompting && self.get("can")["steer"] == true {
            let (prompt, meta, ran_ids) = self.prompt(&id);
            self.steered.insert(id.clone(), Value::Null);
            self.request("_session/steering", json!({ "sessionId": self.theirs, "prompt": prompt, "_meta": meta }), Wait::Steer(id.clone(), ran_ids), None);
        } else {
            self.go_on();
        }
        json!({ "entry": id })
    }
    /// what is done from here on is done for this message
    fn at(&mut self, id: &str) { self.reader.turn = id.into() }
    fn prompt(&mut self, id: &str) -> (Value, Value, Vec<String>) {
        // (what one ran oneself since the last message goes with this one)
        let ran: Vec<(String, String)> = self.book.store.each("entry").filter(|(_, e)| e.get("untold").is_some() && e["state"] != "running")
            .map(|(id, e)| (id.to_string(), format!("<bash-input>{}</bash-input>\n<bash-stdout>{}</bash-stdout>", e["input"]["command"].as_str().unwrap_or(""), e["output"].as_str().unwrap_or("")))).collect();
        let parts = self.book.store.field(id, "parts");
        let (mut prompt, meta) = self.built(parts);
        let mut ran_ids = Vec::new();
        if !ran.is_empty() {
            let text = ran.iter().map(|(_, t)| t.as_str()).collect::<Vec<_>>().join("\n");
            prompt.as_array_mut().expect("a list").insert(0, json!({ "type": "text", "text": text }));
            for (id, _) in ran {
                self.book.set("entry", &id, json!({ "untold": null }));
                ran_ids.push(id);
            }
        }
        (prompt, meta, ran_ids)
    }
    fn built(&self, parts: &Value) -> (Value, Value) {
        (prompt::build(parts, self.get("folder").as_str().unwrap_or("/")), if self.get("can")["pastes"] == true { prompt::pastes(parts) } else { Value::Null })
    }
    fn queued(&self) -> Vec<String> {
        self.book.store.each("entry").filter(|(id, e)| e["kind"] == "message" && e["state"] == "queued" && !self.steered.contains_key(*id)).map(|(id, _)| id.to_string()).collect()
    }
    /// the first message that waits goes, when nothing else runs
    fn go_on(&mut self) {
        if self.prompting || self.rewinding || !matches!(self.state(), "idle" | "working") || !self.alive { return }
        let Some(id) = self.queued().into_iter().next() else { return };
        self.reader.settle_all(&mut self.book);
        let last = self.book.store.each("entry").next_back().is_some_and(|(x, _)| x == id);
        if last { self.book.set("entry", &id, json!({ "state": "sent" })) } else { self.book.move_last("entry", &id, json!({ "state": "sent" })) }
        let (prompt, meta, _) = self.prompt(&id);
        self.at(&id);
        self.to_disk.push(Job::Look);
        self.prompting = true;
        self.turn_tokens.clear();
        self.tell(json!({ "since": now(), "tokens": null }));
        self.mood(None);
        self.request("session/prompt", json!({ "sessionId": self.theirs, "prompt": prompt, "_meta": meta }), Wait::Prompt, None);
    }
    /// a message sent meanwhile is part of the conversation from here on
    fn landed(&mut self, id: &str) {
        if self.steered.remove(id).is_none() { return }
        self.reader.settle(&mut self.book, "");
        self.at(id);
        self.book.move_last("entry", id, json!({ "state": "sent", "joined": true }));
    }
    /// what couldn't be sent is not lost
    fn back_to_draft(&mut self) {
        let waiting = self.queued();
        if waiting.is_empty() { return }
        let parts: Vec<Value> = waiting.iter().flat_map(|id| self.book.store.field(id, "parts").as_array().cloned().unwrap_or_default()).collect();
        if self.get("draft").is_null() {
            self.tell(json!({ "draft": { "parts": parts } }));
            for id in waiting { self.book.change(Change::Remove("entry", id)) }
        }
    }

    fn turn_ended(&mut self, err: &Value, res: &Value) {
        self.prompting = false;
        self.to_disk.append(&mut self.reader.disk);
        self.to_disk.push(Job::Settle);
        self.reader.settle(&mut self.book, "");
        for id in self.asked.keys().cloned().collect::<Vec<_>>() { self.dismiss(&id); }
        let error = said(err).or_else(|| match res["stopReason"].as_str() {
            Some("refusal") => Some("refused".into()),
            Some("max_tokens") => Some("max tokens reached".into()),
            Some("max_turn_requests") => Some("turn limit reached".into()),
            _ => None,
        });
        let cancelled = res["stopReason"] == "cancelled";
        if error.is_some() || cancelled {
            self.steered.clear(); // unconsumed steers stay queued (and return to draft on error)
        } else {
            for id in self.steered.keys().cloned().collect::<Vec<_>>() { self.landed(&id) }
        }
        let open: Vec<String> = self.book.store.each("entry").filter(|(_, e)| e["kind"] == "tool" && e.get("state") == Some(&json!("running")) && e.get("runs").is_none() && e.get("task").is_none() && e.get("own").is_none()).map(|(id, _)| id.into()).collect();
        let tool_end = if error.is_some() || cancelled { "failed" } else { "done" };
        for id in open { self.book.set("entry", &id, json!({ "state": tool_end })) }
        // (some say the error as if it were an answer)
        let echo = self.book.store.each("entry").next_back().filter(|(_, e)| e["kind"] == "text" && !err.is_null() && e["text"].as_str().map(|t| t.trim().replace('\n', " · ")) == error).map(|(id, _)| id.to_string());
        if let Some(id) = echo { self.book.change(Change::Remove("entry", id)) }
        let how = if error.is_some() { "failed" } else if cancelled { "interrupted" } else { "done" };
        if error.is_some() { self.back_to_draft() }
        self.tell(json!({ "used": now() }));
        self.mood(Some((how, error)));
        if self.get("can")["limits"] != true { self.want_usage(); }
        self.go_on();
    }

    // what the agent says ------------------------------------------------------------------

    pub fn heard(&mut self, msg: &Value) {
        let method = msg["method"].as_str();
        if method.is_none() {
            if let Some(w) = msg["id"].as_u64().and_then(|id| self.waiting.remove(&id)) { self.answered(w, &msg["error"], &msg["result"]) }
            return;
        }
        let p = &msg["params"];
        match method.unwrap() {
            "session/update" => {
                if self.reader.deaf { self.replay.push(p.clone()) }
                self.reader.working = self.prompting;
                self.reader.update(&mut self.book, p, &self.theirs);
                self.to_disk.append(&mut self.reader.disk);
                if self.alive && !self.reader.replaying && self.state() != "starting" { self.mood(None) }
            }
            "quota/status_update" | "_quota/status_update" => self.tell(json!({ "limits": p["pools"] })),
            "_hellion/output_tokens" => {
                if let Some(toks) = p["tokens"].as_u64() {
                    if let Some(mid) = p["messageId"].as_str() {
                        self.turn_tokens.insert(mid.to_string(), toks);
                    } else {
                        let e = self.turn_tokens.entry(String::new()).or_insert(0);
                        *e = e.saturating_add(toks);
                    }
                    let total: u64 = self.turn_tokens.values().copied().fold(0u64, u64::saturating_add);
                    self.tell(json!({ "tokens": total }));
                }
            }
            "_hellion/steer_taken" => {
                if let Some(id) = self.steered.iter().find(|(_, s)| !s.is_null() && **s == p["steerId"]).map(|(id, _)| id.clone()) { self.landed(&id) }
            }
            _ if !msg["id"].is_null() => match self.reader.asked(&mut self.book, msg) {
                Some((id, asked)) => { self.asked.insert(id, asked); self.mood(None) }
                None => self.to_agent.push(json!({ "jsonrpc": "2.0", "id": msg["id"], "error": { "code": -32601, "message": "method not supported" } })),
            },
            _ => {}
        }
    }

    fn answered(&mut self, w: Waiting, err: &Value, res: &Value) {
        let error = said(err);
        let mut answer = error.clone().map_or(Ok(json!({})), Err);
        match w.what {
            Wait::Init => {
                if let Some(e) = error { return self.failed(e) }
                let (can_map, tells_taken, load_session) = provider::capabilities_from_init(res);
                self.tells_taken = tells_taken;
                self.tell(json!({ "can": can_map }));
                let folder = self.get("folder").clone();
                if self.theirs.is_empty() {
                    self.request("session/new", json!({ "cwd": folder, "mcpServers": [] }), Wait::New, None);
                } else if load_session {
                    self.reader.replaying = true;
                    self.reader.deaf = self.book.store.each("entry").next().is_some();
                    self.request("session/load", json!({ "sessionId": self.theirs, "cwd": folder, "mcpServers": [] }), Wait::Load, None);
                } else {
                    self.failed("this agent can't continue an old session".into());
                }
            }
            Wait::New | Wait::Load => match error {
                Some(e) => self.failed(e),
                None => self.ready(res, matches!(w.what, Wait::Load)),
            },
            Wait::Prompt => self.turn_ended(err, res),
            Wait::Steer(id, ran_ids) => {
                if error.is_some() {
                    self.steered.remove(&id); // rejected steer stays queued for normal send
                    for r in ran_ids {
                        if self.book.store.get(&r).is_some() { self.book.set("entry", &r, json!({ "untold": true })); }
                    }
                } else {
                    let steer = provider::steer_id(res);
                    if !self.tells_taken || steer.is_null() { self.landed(&id) }
                    else if let Some(s) = self.steered.get_mut(&id) { *s = steer.clone() }
                }
            }
            Wait::Option(id, value) if error.is_none() => {
                let mut list = if res["configOptions"].is_array() { options(&res["configOptions"]) } else { self.get("options").clone() };
                // (not all say what it is now)
                if res["configOptions"].is_null() { for o in list.as_array_mut().into_iter().flatten().filter(|o| o["id"] == id) { o["value"] = value.clone() } }
                // (another model may come with an effort of its own: what one chose stays, where it can)
                let effort = |l: &Value| l.as_array().into_iter().flatten().find(|o| o["what"] == "thought_level" || o["id"] == "effort").cloned().unwrap_or(Value::Null);
                let (was, is) = (effort(self.get("options")), effort(&list));
                let of_model = list.as_array().into_iter().flatten().any(|o| o["id"] == id && (o["what"] == "model" || id == "model"));
                self.tell(json!({ "options": list }));
                if of_model && !was["value"].is_null() && was["value"] != is["value"] && is["choices"].as_array().into_iter().flatten().any(|c| c["value"] == was["value"]) {
                    let theirs = self.theirs.clone();
                    self.request("session/set_config_option", json!({ "sessionId": theirs, "configId": is["id"], "value": was["value"] }), Wait::Option(is["id"].as_str().unwrap_or("").into(), was["value"].clone()), None);
                }
            }
            Wait::Option(..) => {}
            Wait::Background | Wait::StopTask => {
                if let Some(r) = res["reason"].as_str() { answer = Err(r.into()) }
                else if res["backgrounded"] == false && matches!(w.what, Wait::Background) { answer = Err("nothing running could go on by itself".into()) }
            }
            Wait::Rewind(back) => {
                let why = match res["reason"].as_str() { Some("busy") => "the agent is working", Some("backgroundWork") => "background work is still running", Some("beforeCompaction") => "the message is before a compaction", Some(r) => r, None => "the agent did not go back" };
                if error.is_none() && res["rewound"] == true { return self.cut(back, w.ask) }
                self.rewinding = false;
                if error.is_none() { answer = Err(why.into()) }
                self.go_on();
            }
            Wait::Anew(back) => {
                if error.is_none() && res["sessionId"].is_string() {
                    // (what one chose stays chosen)
                    let was = self.get("options").clone();
                    let mut is = self.offered(res);
                    let mut other = vec![];
                    for o in is.as_array_mut().into_iter().flatten() {
                        let old = was.as_array().into_iter().flatten().find(|w| w["id"] == o["id"]).map_or(Value::Null, |w| w["value"].clone());
                        if !old.is_null() && old != o["value"] && o["choices"].as_array().is_some_and(|c| c.iter().any(|c| c["value"] == old)) { o["value"] = old.clone(); other.push((o["id"].as_str().unwrap_or("").to_string(), old)) }
                    }
                    self.tell(json!({ "agent_session": self.theirs, "options": is, "context": null }));
                    for (id, value) in other { self.option(&id, &value, None); }
                    return self.cut(back, w.ask);
                }
                self.rewinding = false;
                if error.is_none() { answer = Err("the agent did not start a new session".into()) }
                self.go_on();
            }
            Wait::Limits => if res["pools"].is_array() { self.tell(json!({ "limits": res["pools"] })) },
        }
        if let Some(a) = w.ask { self.replies.push((a, answer)) }
    }
    /// It can't go on: the hub ends the agent once it sees this.
    fn failed(&mut self, why: String) { self.over(Some(why)) }

    /// nobody waits for ever
    pub fn tick(&mut self) {
        let now_i = Instant::now();
        let late: Vec<u64> = self.waiting.iter().filter(|(_, w)| w.until.is_some_and(|t| t <= now_i)).map(|(id, _)| *id).collect();
        let mut resumed = false;
        for id in late {
            let Some(w) = self.waiting.remove(&id) else { continue };
            if matches!(w.what, Wait::Init | Wait::New | Wait::Load) {
                self.failed("the agent didn't start in time".into());
                return;
            }
            if matches!(w.what, Wait::Rewind(_) | Wait::Anew(_)) {
                self.rewinding = false;
                resumed = true;
            }
            if let Some(a) = w.ask { self.replies.push((a, Err("the agent didn't answer in time".into()))); }
        }
        if resumed { self.go_on(); }
    }
    pub fn is_waited_for(&self) -> bool { self.waiting.values().any(|w| w.until.is_some()) }

    // what clients want ---------------------------------------------------------------------

    /// Returns the answer, or nothing when it comes later.
    pub fn act(&mut self, action: &str, x: &Map<String, Value>, ask: Ask) -> Option<Result<Value, String>> {
        let text = |k: &str| x.get(k).and_then(Value::as_str).unwrap_or("").to_string();
        let theirs = self.theirs.clone();
        Some(match action {
            "message.send" => {
                if prompt::plain(&x["parts"]).trim().is_empty() { Err("there is nothing in it".into()) } else { Ok(self.send(x["parts"].clone())) }
            }
            "message.take_back" => {
                let id = text("entry");
                if !self.queued().contains(&id) { Err("it is sent already".into()) } else {
                    let parts = self.book.store.field(&id, "parts").clone();
                    self.book.change(Change::Remove("entry", id));
                    Ok(json!({ "parts": parts }))
                }
            }
            "turn.stop" => {
                for id in self.asked.keys().cloned().collect::<Vec<_>>() { self.dismiss(&id); }
                self.to_agent.push(json!({ "jsonrpc": "2.0", "method": "session/cancel", "params": { "sessionId": theirs } }));
                self.mood(None);
                Ok(json!({}))
            }
            "turn.background" => { self.request("_session/async_task/stop", json!({ "sessionId": theirs, "asyncTaskId": provider::BACKGROUND_TASK_ID }), Wait::Background, Some(ask)); return None }
            "task.stop" => match self.reader.their_task(&text("task")) {
                None => Err("there is no such task running".into()),
                Some(t) => { self.request("_session/async_task/stop", json!({ "sessionId": theirs, "asyncTaskId": t }), Wait::StopTask, Some(ask)); return None }
            },
            "question.answer" => {
                let id = text("question");
                match self.asked.get(&id).ok_or("that question no longer waits".to_string()).and_then(|a| a.answer(&x["answers"])) {
                    Err(e) => Err(e),
                    Ok(msg) => {
                        self.to_agent.push(msg);
                        self.asked.remove(&id);
                        self.book.set("question", &id, json!({ "state": "answered", "answers": x["answers"] }));
                        self.mood(None);
                        Ok(json!({}))
                    }
                }
            }
            "question.dismiss" => if self.dismiss(&text("question")) { self.mood(None); Ok(json!({})) } else { Err("that question no longer waits".into()) },
            "session.set" => return self.option(&text("option"), &x["value"], Some(ask)),
            "rewind.plan" => match self.way(&text("entry")) {
                Err(e) => Err(e),
                Ok((how, why)) => {
                    let turns = self.turns(&text("entry"));
                    // (one that came from the agent's memory has no time: what was done for it wasn't seen)
                    let unseen = turns.iter().any(|t| self.book.store.field(t, "at").is_null());
                    self.to_disk.push(Job::Plan { turns, answer: json!({ "how": how, "why": why, "unseen": unseen }), ask });
                    return None;
                }
            },
            "rewind.do" => {
                let (id, files, talk) = (text("entry"), x.get("files") == Some(&json!(true)), x.get("conversation") == Some(&json!(true)));
                let way = match self.way(&id) { Ok((how, _)) => how, Err(e) => return Some(Err(e)) };
                let back = Back { entry: id.clone(), files };
                if self.rewinding { return Some(Err("another rewind is not done yet".into())) }
                if !talk {
                    self.rewinding = true;
                    self.to_disk.push(Job::Back { turns: self.turns(&id), files, forget: false, answer: json!({}), ask: Some(ask) });
                    return None;
                }
                if way == "none" { return Some(Err("the agent can't go back to this message".into())) }
                if self.busy_beside() { return Some(Err("background work is still running".into())) }
                self.rewinding = true;
                if way == "cut" {
                    let cursor = self.book.store.field(&id, "cursor").clone();
                    self.request("_session/rewind", json!({ "sessionId": theirs, "cursorId": cursor }), Wait::Rewind(back), Some(ask));
                } else {
                    let folder = self.get("folder").clone();
                    self.request("session/new", json!({ "cwd": folder, "mcpServers": [] }), Wait::Anew(back), Some(ask));
                }
                if let Some(w) = self.waiting.get_mut(&self.next) { w.until = Some(Instant::now() + REWIND) }
                return None;
            }
            "shell.run" => {
                let command = text("command").trim().to_string();
                if command.is_empty() { return Some(Err("there is no command".into())) }
                self.book.add("entry", 'e', json!({ "kind": "message", "at": now(), "parts": [{ "text": format!("!{command}") }], "state": "sent", "own": true }));
                let id = self.book.add("entry", 'e', json!({ "kind": "tool", "at": now(), "name": "Bash", "what": "execute", "input": { "command": command }, "state": "running", "own": true, "untold": true }));
                self.to_run.push((id.clone(), command));
                Ok(json!({ "entry": id }))
            }
            "session.rename" => { self.tell(json!({ "title": x["title"] })); Ok(json!({})) }
            "draft.save" => { self.tell(json!({ "draft": x["draft"] })); Ok(json!({})) }
            _ => Err(format!("{action} isn't done by a session")),
        })
    }
    fn dismiss(&mut self, id: &str) -> bool {
        let Some(a) = self.asked.remove(id) else { return false };
        self.to_agent.push(a.dismiss());
        self.book.set("question", id, json!({ "state": "dismissed" }));
        true
    }

    // back to before a message -----------------------------------------------------------------

    /// How the agent can go back to before it: "cut" its conversation there, begin "anew" (it is the first), or "none" and why.
    fn way(&self, id: &str) -> Result<(&'static str, Value), String> {
        let e = self.book.store.get(id).filter(|e| e["kind"] == "message" && e.get("task").is_none() && e.get("own").is_none()).ok_or("that is no message to the agent")?;
        if e["state"] != "sent" { return Err("the message is not sent yet".into()) }
        let can = &self.get("can")["rewind"];
        if *can == true && e.get("cursor").is_some() { return Ok(("cut", Value::Null)) }
        let first = self.book.store.each("entry").find(|(_, e)| e["kind"] == "message" && e.get("task").is_none() && e.get("own").is_none()).is_some_and(|(x, _)| x == id);
        if first { return Ok(("anew", Value::Null)) }
        Ok(("none", if *can == true { json!("the agent can't go back to this message") } else { can.clone() }))
    }
    /// the messages from this one on
    fn turns(&self, id: &str) -> Vec<String> {
        self.book.store.from(id).into_iter().filter(|(t, x)| t == "entry" && self.book.store.field(x, "kind") == "message").map(|(_, x)| x).collect()
    }
    /// The agent is back there: so is the book.
    fn cut(&mut self, back: Back, ask: Option<Ask>) {
        let (turns, parts) = (self.turns(&back.entry), self.book.store.field(&back.entry, "parts").clone());
        let waiting = self.queued();
        for (thing, id) in self.book.store.from(&back.entry) {
            let thing = match thing.as_str() { "entry" => "entry", "question" => "question", "task" => "task", _ => continue };
            if !waiting.contains(&id) { self.book.change(Change::Remove(thing, id)) }
        }
        self.reader.forget(&self.book);
        self.reader.turn.clear();
        self.tell(json!({ "draft": { "parts": parts }, "ended": null, "took": null, "error": null, "used": now() }));
        self.rewinding = true;
        self.to_disk.push(Job::Back { turns, files: back.files, forget: true, answer: json!({ "parts": parts }), ask });
    }
    /// What the disk's thread found.
    pub fn found(&mut self, f: Found) {
        match f {
            Found::Changed { entry, files, overlap } => if self.book.store.get(&entry).is_some() {
                self.book.set("entry", &entry, json!({ "changed": files, "overlap": if overlap { json!(true) } else { Value::Null } }));
            },
            Found::Answer(ask, r) => self.replies.push((ask, r)),
            Found::Rewound(ask, r) => {
                self.rewinding = false;
                if let Some(a) = ask { self.replies.push((a, r)); }
                self.go_on();
            }
        }
    }
    /// A command one ran oneself is over.
    pub fn ran(&mut self, entry: &str, ok: bool, output: String) {
        if self.book.store.get(entry).is_some() { self.book.set("entry", entry, json!({ "state": if ok { "done" } else { "failed" }, "output": output })) }
    }
    fn option(&mut self, id: &str, value: &Value, ask: Option<Ask>) -> Option<Result<Value, String>> {
        let o = self.get("options").as_array().and_then(|l| l.iter().find(|o| o["id"] == id));
        let Some(o) = o else { return Some(Err(format!("this agent has no option {id:?}"))) };
        if !o["choices"].as_array().is_some_and(|c| c.is_empty() || c.iter().any(|c| c["value"] == *value)) { return Some(Err(format!("{id} can't be {value}"))) }
        let (theirs, wait) = (self.theirs.clone(), Wait::Option(id.into(), value.clone()));
        match id {
            "model" if self.plain.contains("model") => self.request("session/set_model", json!({ "sessionId": theirs, "modelId": value }), wait, ask),
            "mode" if self.plain.contains("mode") => self.request("session/set_mode", json!({ "sessionId": theirs, "modeId": value }), wait, ask),
            _ => self.request("session/set_config_option", json!({ "sessionId": theirs, "configId": id, "value": value }), wait, ask),
        }
        None
    }
}
