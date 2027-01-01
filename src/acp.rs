//! What an agent says (ACP, and what some add to it) -> changes to the book. No processes, no waiting: a message in,
//! changes out. What a text means, and how anything looks, is not decided here.
use crate::disk::Job;
use crate::provider;
use crate::store::{Book, now};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};

#[derive(Default)]
struct Stream {
    text: Option<(String, bool)>, // the entry being written, and whether it is a thought
}

#[derive(Default)]
pub struct Reader {
    streams: HashMap<String, Stream>, // "" is the conversation, others are tasks
    calls: HashMap<String, String>,   // the agent's id of a call -> the entry
    tasks: HashMap<String, String>,   // the agent's id of a task -> the task
    compactions: HashMap<String, String>,
    replayed: Option<String>, // one's own message coming back, maybe in pieces
    pub replaying: bool,
    /// a turn goes on
    pub working: bool,
    /// nothing said before is taken in: it is known already
    pub deaf: bool,
    /// the message that is worked on: what is changed on disk is changed for it
    pub turn: String,
    pub disk: Vec<Job>,
    shells: HashMap<String, bool>, // calls that are a shell's -> ended
    told: HashSet<String>,         // calls of which the agent itself said how files were before
}

fn text_of(content: &Value) -> String {
    let list = content.as_array().cloned().unwrap_or_default();
    let parts: Vec<&str> = list.iter().filter(|c| c["type"] == "content").filter_map(|c| c["content"]["text"].as_str()).collect();
    parts.join("\n")
}
/// the fields that are there, under our names
fn take(from: &Value, names: &[(&str, &str)]) -> Map<String, Value> {
    names.iter().filter(|(theirs, _)| !from[*theirs].is_null() && from[*theirs] != "").map(|(theirs, ours)| (ours.to_string(), from[*theirs].clone())).collect()
}
/// options to choose from, in one form whatever the agent's
pub fn options(list: &Value) -> Value {
    fn choices(o: &Value, out: &mut Vec<Value>) {
        for c in o.as_array().into_iter().flatten() {
            if c["options"].is_array() { choices(&c["options"], out) } else { out.push(json!({ "value": c["value"], "name": c["name"], "about": c["description"] })) }
        }
    }
    list.as_array().into_iter().flatten().map(|o| {
        let mut all = vec![];
        choices(&o["options"], &mut all);
        json!({ "id": o["id"], "name": o["name"], "what": o["category"], "value": o["currentValue"], "choices": all })
    }).collect()
}

impl Reader {
    /// after a restart: which entry is which call, which task
    pub fn remember(&mut self, book: &Book) {
        for (id, e) in book.store.each("entry") {
            if let Some(c) = e.get("call").and_then(Value::as_str) { self.calls.insert(c.into(), id.into()); }
        }
    }
    pub fn their_task(&self, id: &str) -> Option<String> {
        // (a task may be known by its call too: that isn't its name)
        self.tasks.iter().filter(|(_, ours)| *ours == id).map(|(theirs, _)| theirs).find(|t| !self.calls.contains_key(*t)).cloned()
    }

    /// what is being written is whole now
    pub fn settle(&mut self, book: &mut Book, task: &str) {
        if let Some((id, _)) = self.streams.entry(task.into()).or_default().text.take() {
            book.set("entry", &id, json!({ "live": null }));
        }
    }
    pub fn settle_all(&mut self, book: &mut Book) {
        for t in self.streams.keys().cloned().collect::<Vec<_>>() { self.settle(book, &t) }
        self.replayed = None;
    }

    fn owner(&mut self, params: &Value, session: &str) -> String {
        let other = params["sessionId"].as_str().filter(|s| *s != session);
        let under = provider::parent_tool_use_id(&params["update"]);
        other.or(under).map(|x| self.tasks.get(x).cloned().unwrap_or_else(|| x.to_string())).unwrap_or_default()
    }

    pub fn update(&mut self, book: &mut Book, params: &Value, session: &str) {
        let u = &params["update"];
        let kind = u["sessionUpdate"].as_str().unwrap_or("");
        let about = matches!(kind, "config_option_update" | "session_info_update" | "usage_update" | "available_commands_update" | "cursor_update");
        if self.deaf && !about {
            return;
        }
        let task = self.owner(params, session);
        if kind != "user_message_chunk" && kind != "cursor_update" {
            self.replayed = None;
        }
        let at = if self.replaying { Value::Null } else { now().into() };
        let mut entry = Map::new();
        if !task.is_empty() { entry.insert("task".into(), task.clone().into()); }
        if !at.is_null() { entry.insert("at".into(), at); }
        match kind {
            "agent_message_chunk" | "agent_thought_chunk" => {
                let Some(text) = u["content"]["text"].as_str() else { return };
                let thought = kind == "agent_thought_chunk";
                if self.streams.entry(task.clone()).or_default().text.as_ref().is_some_and(|t| t.1 != thought) { self.settle(book, &task) }
                let s = self.streams.entry(task).or_default();
                match &s.text {
                    Some((id, _)) => book.grow(id, "text", text),
                    None => {
                        entry.extend([("kind".into(), if thought { "thought" } else { "text" }.into()), ("text".into(), text.into()), ("live".into(), true.into())]);
                        s.text = Some((book.add("entry", 'e', entry.into()), thought));
                    }
                }
            }
            "user_message_chunk" => {
                if !self.replaying { return }
                let Some(text) = u["content"]["text"].as_str() else { return };
                self.settle(book, &task);
                match &self.replayed {
                    Some(id) => {
                        let so_far = book.store.field(id, "parts")[0]["text"].as_str().unwrap_or("").to_string();
                        let id = id.clone();
                        book.set("entry", &id, json!({ "parts": [{ "text": so_far + text }] }));
                    }
                    None => {
                        entry.extend([("kind".into(), "message".into()), ("state".into(), "sent".into()), ("parts".into(), json!([{ "text": text }]))]);
                        self.replayed = Some(book.add("entry", 'e', entry.into()));
                    }
                }
            }
            "tool_call" | "tool_call_update" => self.tool(book, u, &task, entry),
            "subagent_spawned" | "subagent_state_update" | "async_task_spawned" | "async_task_progress" | "async_task_state_update" => self.task(book, u, kind),
            "compaction_update" | "compaction_summary_chunk" => self.compaction(book, u, kind, entry),
            "config_option_update" => book.set("session", "session", json!({ "options": options(&u["configOptions"]) })),
            "session_info_update" => {
                if let Some(t) = u["title"].as_str().filter(|t| !t.is_empty()) { book.set("session", "session", json!({ "title": t })) }
            }
            "usage_update" => {
                if u["size"].as_u64() > Some(0) { book.set("session", "session", json!({ "context": { "used": u["used"], "size": u["size"] } })) }
            }
            "cursor_update" => {
                let id = u["cursorId"].as_str().unwrap_or("");
                if task.is_empty() && id.starts_with("before:") && u["capabilities"]["rewind"].as_bool() != Some(false) && !u["capabilities"]["rewind"].is_null() {
                    if self.deaf { return } // (of old times: see Session::catch_up)
                    let last = (!self.turn.is_empty() && book.store.get(&self.turn).is_some_and(|e| e["kind"] == "message" && e.get("own").is_none() && e.get("task").is_none()))
                        .then(|| self.turn.clone())
                        .or_else(|| book.store.each("entry")
                            .filter(|(_, e)| e["kind"] == "message" && e["state"] == "sent" && e.get("own").is_none() && e.get("task").is_none())
                            .next_back().map(|(id, _)| id.to_string()));
                    if let Some(last) = last.filter(|l| book.store.field(l, "cursor").is_null()) { book.set("entry", &last, json!({ "cursor": id })) }
                }
            }
            "available_commands_update" => {
                let list: Value = u["availableCommands"].as_array().into_iter().flatten().filter_map(|c| {
                    let name = c["name"].as_str()?.trim_start_matches('/');
                    (!name.is_empty()).then(|| json!({ "name": name, "about": c["description"], "takes": c["input"]["hint"] }))
                }).collect();
                book.set("session", "session", json!({ "commands": list }));
            }
            _ => {}
        }
    }

    fn tool(&mut self, book: &mut Book, u: &Value, task: &str, mut entry: Map<String, Value>) {
        let Some(call) = u["toolCallId"].as_str() else { return };
        let known = self.calls.get(call).cloned();
        if u["sessionUpdate"] == "tool_call" {
            self.settle(book, task);
        } else if known.is_none() {
            return;
        }
        let mut f = take(u, &[("name", "name"), ("title", "title"), ("kind", "what"), ("rawInput", "input"), ("locations", "where")]);
        if let Some(n) = provider::tool_name_override(u) { f.insert("name".into(), n.into()); }
        let diffs: Vec<Value> = u["content"].as_array().into_iter().flatten().filter(|c| c["type"] == "diff")
            .map(|c| json!({ "path": c["path"], "old": c["oldText"], "new": c["newText"] })).collect();
        if !diffs.is_empty() { f.insert("diffs".into(), diffs.into()); }
        if let Some(state) = match u["status"].as_str() { Some("completed") => Some("done"), Some("failed" | "cancelled" | "error") => Some("failed"), _ => None } {
            f.insert("state".into(), state.into());
            let text = text_of(&u["content"]);
            let out = if !text.is_empty() { text } else if let Some(s) = u["rawOutput"].as_str() { s.into() } else if u["rawOutput"].is_null() { String::new() } else { u["rawOutput"].to_string() };
            f.insert("output".into(), out.into());
        }
        let id = match known {
            Some(id) => { book.set("entry", &id, f.into()); id }
            None => {
                entry.extend([("kind".into(), "tool".into()), ("call".into(), call.into()), ("state".into(), "running".into())]);
                entry.extend(f);
                let id = book.add("entry", 'e', entry.into());
                self.calls.insert(call.into(), id.clone());
                if let Some(n) = book.store.field(task, "tools").as_u64().or((!task.is_empty()).then_some(0)) {
                    if book.store.get(task).is_some() { book.set("task", task, json!({ "tools": n + 1 })) }
                }
                id
            }
        };
        if !self.replaying && !self.turn.is_empty() { self.touched(book, u, call, &id) }
    }

    /// What a call may do to files, for disk.rs.
    fn touched(&mut self, book: &Book, u: &Value, call: &str, entry: &str) {
        let e = |f: &str| book.store.field(entry, f).clone();
        let (name, what, title, input) = (e("name"), e("what"), e("title"), e("input"));
        let is = |v: &Value, all: &[&str]| v.as_str().is_some_and(|v| all.contains(&v));
        let (done, turn, call) = (matches!(u["status"].as_str(), Some("completed" | "failed" | "cancelled" | "error")), self.turn.clone(), call.to_string());
        let shell = self.shells.contains_key(&call) || is(&name, &["Bash"]) || name.is_null() && (is(&what, &["execute"]) || is(&title, &["run_command", "bash", "terminal"]));
        if shell {
            if !done && !self.shells.contains_key(&call) { self.shells.insert(call.clone(), false); self.disk.push(Job::Begin { call: call.clone() }) }
            if let Some(ended) = self.shells.get_mut(&call).filter(|ended| !**ended) {
                let words = |v: &Value| v.as_array().map(|l| l.iter().filter_map(Value::as_str).collect::<Vec<_>>().join(" ")).or(v.as_str().map(String::from));
                if let Some(text) = words(&input["command"]).or(words(&input["CommandLine"])) { self.disk.push(Job::Command { call: call.clone(), text }) }
                if done { *ended = true; self.disk.push(Job::End { call: call.clone(), entry: entry.into(), turn }); }
            }
            if done { self.shells.remove(&call); }
            return;
        }
        let edit = is(&what, &["edit"]) || is(&name, &["Edit", "Write", "MultiEdit", "NotebookEdit"]);
        let named = ["file_path", "Path", "notebook_path"].iter().find_map(|k| input[*k].as_str()).or(u["locations"][0]["path"].as_str()).map(String::from);
        if let Some(path) = named.clone().filter(|_| edit && !done) { self.disk.push(Job::Before { call: call.clone(), path }) }
        if let Some(files) = provider::pre_edit_files(u) {
            self.told.insert(call.clone());
            self.disk.push(Job::Told { turn, call: call.clone(), files });
        } else if u["status"] == "completed" && !self.told.contains(&call) {
            let diffs: Vec<_> = u["content"].as_array().into_iter().flatten().filter(|c| c["type"] == "diff")
                .filter_map(|c| Some((c["path"].as_str()?.to_string(), c["oldText"].as_str().map(String::from), c["newText"].as_str()?.to_string()))).collect();
            if edit || !diffs.is_empty() { self.disk.push(Job::Edited { turn, call: call.clone(), diffs, named: named.filter(|_| edit) }) }
        }
        if done { self.told.remove(&call); }
        // (what it changed is its own, and no shell's)
        if done && !is(&what, &["read", "search", "fetch", "think"]) && !is(&name, &["Read", "Grep", "Glob", "LS", "WebFetch", "WebSearch", "TodoWrite", "AskUserQuestion", "ExitPlanMode", "BashOutput"]) { self.disk.push(Job::Look) }
    }
    /// what is gone from the book is known no more
    pub fn forget(&mut self, book: &Book) {
        self.calls.retain(|_, e| book.store.get(e).is_some());
        self.tasks.retain(|_, t| book.store.get(t).is_some());
        self.compactions.retain(|_, e| book.store.get(e).is_some());
        self.shells.retain(|c, _| self.calls.contains_key(c));
        self.told.retain(|c| self.calls.contains_key(c));
        self.streams.retain(|t, _| t.is_empty() || book.store.get(t).is_some());
    }

    fn task(&mut self, book: &mut Book, u: &Value, kind: &str) {
        let Some(theirs) = u["subagentSessionId"].as_str().or(u["asyncTaskId"].as_str()) else { return };
        let known = self.tasks.get(theirs).cloned();
        let mut f = take(u, &[("outputFilePath", "file"), ("canStop", "can_stop")]);
        if let Some(t) = ["name", "task", "description"].iter().filter_map(|k| u[*k].as_str()).find(|t| !t.is_empty()) { f.insert("title".into(), t.into()); }
        if let Some(t) = u["summary"].as_str().or(u["lastToolName"].as_str()).filter(|t| !t.is_empty()) { f.insert("now".into(), t.into()); }
        for (theirs, ours) in [("toolUses", "tools"), ("totalTokens", "tokens")] {
            if !u["usage"][theirs].is_null() { f.insert(ours.into(), u["usage"][theirs].clone()); }
        }
        if kind.ends_with("_spawned") {
            if known.is_some() { return }
            let agent = kind == "subagent_spawned";
            let turn = u["taskType"] == "turn" || u["showInTranscript"] == false;
            let call = u["toolCallId"].as_str().or_else(|| provider::replay_subagent_call(theirs));
            f.extend([("kind".into(), if agent { "agent" } else if turn { "turn" } else { "shell" }.into()), ("state".into(), "running".into())]);
            if !self.replaying { f.insert("started".into(), now().into()); }
            if let Some(c) = call { f.insert("call".into(), c.into()); }
            f.shift_remove("now");
            let id = book.add("task", 't', f.into());
            self.tasks.insert(theirs.into(), id.clone());
            if let Some(c) = call {
                self.tasks.insert(c.into(), id.clone());
                if let Some(e) = self.calls.get(c).cloned() { book.set("entry", &e, json!({ "runs": id })) }
            } else if agent {
                let title = book.store.field(&id, "title").clone();
                let mut e = json!({ "kind": "tool", "name": "Agent", "title": title, "state": "running", "runs": id, "input": { "prompt": u["prompt"] } });
                if !self.replaying { e["at"] = now().into(); }
                book.add("entry", 'e', e);
            }
            return;
        }
        let Some(id) = known else { return };
        if let Some(s) = u["state"].as_str().filter(|s| *s != "running" && *s != "idle") {
            if book.store.field(&id, "state") == "running" {
                f.extend([("state".into(), match s { "completed" => "done", "failed" => "failed", _ => "stopped" }.into()), ("now".into(), Value::Null)]);
                if !self.replaying { f.insert("ended".into(), now().into()); }
                if let Some(x) = u["summary"].as_str() { f.insert("end".into(), x.into()); }
                f.shift_remove("title");
                self.settle(book, &id);
                self.streams.remove(&id);
                let (shell, made) = (book.store.field(&id, "kind") == "shell", book.store.each("entry").find(|(_, e)| e.get("runs") == Some(&json!(id)) && e.get("call").is_none()).map(|(e, _)| e.to_string()));
                if let Some(e) = made { book.set("entry", &e, json!({ "state": if s == "failed" { "failed" } else { "done" } })) }
                if shell {
                    let mut n = json!({ "kind": "notice", "runs": id, "text": u["summary"].as_str().unwrap_or("") });
                    if !self.replaying { n["at"] = now().into(); }
                    if self.working { n["joined"] = json!(true); }
                    book.add("entry", 'e', n);
                }
            }
        } else if kind == "async_task_state_update" {
            f.shift_remove("now");
        }
        book.set("task", &id, f.into());
    }

    fn compaction(&mut self, book: &mut Book, u: &Value, kind: &str, mut entry: Map<String, Value>) {
        let Some(theirs) = u["compactionId"].as_str() else { return };
        if kind == "compaction_summary_chunk" {
            if let (Some(id), Some(t)) = (self.compactions.get(theirs), u["content"]["text"].as_str()) { book.grow(id, "text", t) }
            return;
        }
        let id = self.compactions.get(theirs).cloned().unwrap_or_else(|| {
            self.settle(book, "");
            entry.extend([("kind".into(), "compaction".into()), ("trigger".into(), "manual".into())]);
            let id = book.add("entry", 'e', entry.into());
            self.compactions.insert(theirs.into(), id.clone());
            id
        });
        if matches!(u["status"].as_str(), Some("cancelled" | "failed")) {
            self.compactions.remove(theirs);
            return book.change(crate::store::Change::Remove("entry", id));
        }
        let m = provider::compaction_meta(u);
        let mut f = take(m, &[("preTokens", "before"), ("postTokens", "after"), ("durationMs", "took")]);
        if let Some(t) = m["trigger"].as_str() { f.insert("trigger".into(), if t == "automatic" { "auto" } else { t }.into()); }
        let running = u["status"] == "in_progress";
        f.insert("state".into(), if running { "running" } else { "done" }.into());
        book.set("entry", &id, f.into());
        if !running { self.compactions.remove(theirs); }
    }
}

// what an agent asks ------------------------------------------------------------------

/// How an answer goes back: what the choices stand for.
pub struct Asked {
    pub id: Value, // of the request
    pub form: Form,
}
pub enum Form {
    Permission(Vec<Value>), // the option ids
    Fields(Vec<Field>),
}
pub struct Field {
    key: String,
    many: bool,
    own: Option<String>, // where one's own words go
    values: Vec<Value>,
}

fn number(k: &str) -> Option<u32> {
    k.strip_prefix("question_").or(k.strip_prefix('q'))?.parse().ok()
}

/// A form's fields as questions. Claude: question_0, question_0_custom …, the title a short header, the question its
/// description. Agy: q1, q1_other …, the question in the title. Others: a question for each field.
fn form(schema: &Value, message: &Value) -> (Vec<Value>, Vec<Field>) {
    let none = Map::new();
    let props = schema["properties"].as_object().unwrap_or(&none);
    let mut keys: Vec<&String> = props.keys().filter(|k| !provider::is_companion_field(props, k)).collect();
    keys.sort_by_key(|k| (number(k).map_or((1u8, 0u32), |n| (0u8, n)), (*k).clone()));
    keys.into_iter().map(|k| {
        let p = &props[k];
        let many = p["type"] == "array";
        let from = if many { &p["items"] } else { p };
        let (mut values, mut choices) = (vec![], vec![]);
        for o in from["oneOf"].as_array().or(from["anyOf"].as_array()).into_iter().flatten() {
            let val = o.get("const").cloned().or_else(|| o["enum"].as_array().and_then(|a| a.first()).cloned()).unwrap_or(Value::Null);
            let label = o["title"].as_str().map(String::from).unwrap_or_else(|| val.as_str().map_or_else(|| val.to_string(), String::from));
            values.push(val);
            choices.push(json!({ "name": label, "about": o["description"] }));
        }
        for v in from["enum"].as_array().into_iter().flatten() {
            values.push(v.clone());
            choices.push(json!({ "name": v.as_str().map_or_else(|| v.to_string(), String::from) }));
        }
        let title = p["title"].as_str().filter(|t| t != k);
        let about = p["description"].as_str();
        let question = about.or(title).or(message.as_str()).unwrap_or("");
        let own = provider::custom_answer_field(props, k);
        (json!({ "header": about.and(title), "question": question, "many": many, "own": own.is_some() || choices.is_empty(), "choices": choices }),
         Field { key: k.clone(), many, own, values })
    }).unzip()
}

impl Reader {
    /// A request of the agent -> the question's id and how to answer it, or None when it isn't one.
    pub fn asked(&mut self, book: &mut Book, msg: &Value) -> Option<(String, Asked)> {
        let p = &msg["params"];
        let mut q = json!({ "at": now(), "state": "waiting" });
        let form = match msg["method"].as_str()? {
            "session/request_permission" => {
                let opts = p["options"].as_array().cloned().unwrap_or_default();
                if let Some(e) = p["toolCall"]["toolCallId"].as_str().and_then(|c| self.calls.get(c)) { q["entry"] = e.clone().into(); }
                q["permission"] = true.into();
                q["title"] = p["toolCall"]["title"].as_str().unwrap_or("Permission required").into();
                let choices: Vec<Value> = opts.iter().map(|o| json!({ "name": o["name"].as_str().or(o["optionId"].as_str()).unwrap_or("Option") })).collect();
                q["questions"] = json!([{ "question": "Do you want to proceed?", "many": false, "own": false, "choices": choices }]);
                Form::Permission(opts.iter().map(|o| o["optionId"].clone()).collect())
            }
            "elicitation/create" | "session/elicitation" => {
                // the call it came with, or the last one, if that is what asks
                let e = p["toolCallId"].as_str().and_then(|c| self.calls.get(c)).cloned().or_else(|| {
                    let (id, e) = book.store.each("entry").next_back()?;
                    provider::is_ask_tool_entry(e).then(|| id.to_string())
                });
                if let Some(e) = e { q["entry"] = e.into(); }
                if p["message"].is_string() { q["title"] = p["message"].clone(); }
                let (questions, fields) = form(&p["requestedSchema"], &p["message"]);
                q["questions"] = questions.into();
                Form::Fields(fields)
            }
            _ => return None,
        };
        self.settle(book, "");
        let id = book.add("question", 'q', q);
        Some((id, Asked { id: msg["id"].clone(), form }))
    }
}

impl Asked {
    /// answers: see schema.json. Err: what is missing.
    pub fn answer(&self, answers: &Value) -> Result<Value, String> {
        let parse_chosen = |i: usize| -> Result<Vec<usize>, String> {
            let Some(arr) = answers[i]["chosen"].as_array() else { return Ok(vec![]) };
            let mut out = Vec::with_capacity(arr.len());
            for v in arr {
                let n = v.as_u64().ok_or_else(|| format!("question {} has invalid choice {v}", i + 1))?;
                out.push(n as usize);
            }
            Ok(out)
        };
        let result = match &self.form {
            Form::Permission(ids) => {
                let picked = parse_chosen(0)?;
                let id = picked.first().and_then(|n| ids.get(*n)).ok_or("choose one")?;
                json!({ "outcome": { "outcome": "selected", "optionId": id } })
            }
            Form::Fields(fields) => {
                let mut content = Map::new();
                for (i, f) in fields.iter().enumerate() {
                    let own = answers[i]["own"].as_str().filter(|s| !s.is_empty());
                    if own.is_some() && !f.values.is_empty() && f.own.is_none() {
                        return Err(format!("question {} does not accept free text", i + 1));
                    }
                    let mut values = Vec::new();
                    for n in parse_chosen(i)? {
                        match f.values.get(n) {
                            Some(v) => values.push(v.clone()),
                            None => return Err(format!("question {} has invalid choice {n}", i + 1)),
                        }
                    }
                    if !f.many && values.len() > 1 { return Err(format!("question {} takes only one choice", i + 1)) }
                    if values.is_empty() && own.is_none() { return Err(format!("question {} has no answer", i + 1)) }
                    if let (Some(own), Some(key)) = (own, &f.own) { content.insert(key.clone(), own.into()); }
                    if f.many {
                        if values.is_empty() {
                            if let (Some(own), None) = (own, &f.own) { values.push(own.into()); }
                        }
                        content.insert(f.key.clone(), values.into());
                    }
                    else if !values.is_empty() { content.insert(f.key.clone(), values.swap_remove(0)); }
                    else if let (Some(own), None) = (own, &f.own) { content.insert(f.key.clone(), own.into()); }
                }
                json!({ "action": "accept", "content": content })
            }
        };
        Ok(json!({ "jsonrpc": "2.0", "id": self.id, "result": result }))
    }
    pub fn dismiss(&self) -> Value {
        let result = match self.form {
            Form::Permission(_) => json!({ "outcome": { "outcome": "cancelled" } }),
            Form::Fields(_) => json!({ "action": "cancel" }),
        };
        json!({ "jsonrpc": "2.0", "id": self.id, "result": result })
    }
}
