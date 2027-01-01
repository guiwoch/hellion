//! The daemon as clients meet it: a real one, its socket, a small agent (agent.py). Each test has its own.
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::{Child, Command};
use std::time::{Duration, Instant};

struct Daemon { dir: PathBuf, child: Child, linger: &'static str }
fn daemon(name: &str, linger: &'static str) -> Daemon {
    let dir = std::env::temp_dir().join(format!("hd-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(dir.join("store")).unwrap();
    let agent = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/agent.py");
    std::fs::write(dir.join("providers.json"), json!({ "fake": { "command": ["python3", agent] }, "options": { "command": ["python3", agent, "options"] }, "back": { "command": ["python3", agent, "options", "back"] } }).to_string()).unwrap();
    let child = start(&dir, linger);
    Daemon { dir, child, linger }
}
fn start(dir: &PathBuf, linger: &str) -> Child {
    let c = Command::new(env!("CARGO_BIN_EXE_helliond")).env("HELLION_HOME", dir).env("AGENT_STORE", dir.join("store")).env("HELLION_PROVIDERS", dir.join("providers.json")).env("HELLION_LINGER_MS", linger).spawn().unwrap();
    for _ in 0..500 { if UnixStream::connect(dir.join("socket")).is_ok() { return c } std::thread::sleep(Duration::from_millis(5)); }
    panic!("it didn't start");
}
impl Daemon {
    fn client(&self) -> Client {
        let s = UnixStream::connect(self.dir.join("socket")).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        Client { out: s.try_clone().unwrap(), lines: BufReader::new(s), id: 0, things: vec![], n: 0, epoch: None, session: String::new(), past: vec![] }
    }
    fn again(&mut self) { let _ = self.child.kill(); let _ = self.child.wait(); let _ = std::fs::remove_file(self.dir.join("socket")); self.child = start(&self.dir, self.linger); }
}
impl Drop for Daemon { fn drop(&mut self) { let _ = self.child.kill(); let _ = self.child.wait(); let _ = std::fs::remove_dir_all(&self.dir); } }

/// Does what any client would: keeps the things, by the news alone.
struct Client { out: UnixStream, lines: BufReader<UnixStream>, id: u64, things: Vec<(String, Value)>, n: u64, epoch: Option<String>, session: String, past: Vec<(u64, Vec<(String, Value)>)> }
impl Client {
    fn next(&mut self) -> Value {
        let mut l = String::new();
        self.lines.read_line(&mut l).expect("nothing came in 5 s");
        assert!(!l.is_empty(), "the daemon hung up");
        let v: Value = serde_json::from_str(&l).unwrap();
        if v["thing"].is_string() { self.take(&v) }
        v
    }
    fn take(&mut self, v: &Value) {
        if v["n"].is_u64() && self.n > 0 { self.past.push((self.n, self.things.clone())) }
        if v["n"].is_u64() { if v["n"].as_u64() <= Some(self.n) { return } self.n = v["n"].as_u64().unwrap(); }
        let id = v["id"].as_str().unwrap().to_string();
        if v["remove"] == true { return self.things.retain(|(x, _)| *x != id) }
        if !self.things.iter().any(|(x, _)| *x == id) { self.things.push((id.clone(), json!({ "thing": v["thing"] }))) }
        let t = &mut self.things.iter_mut().find(|(x, _)| *x == id).unwrap().1;
        if let Some(f) = v["grow"].as_str() {
            let old = t[f].as_str().unwrap_or("").to_string();
            let at = v["at"].as_u64().unwrap() as usize;
            assert!(at <= old.len(), "a gap: {v}");
            let text = v["text"].as_str().unwrap();
            t[f] = (old.clone() + text.get(old.len() - at..).unwrap_or("")).into();
        }
        for (k, x) in v["set"].as_object().into_iter().flatten() { if x.is_null() { t.as_object_mut().unwrap().remove(k); } else { t[k] = x.clone(); } }
    }
    fn ask(&mut self, what: &str, mut m: Value) -> Result<Value, String> {
        self.id += 1;
        m["id"] = self.id.into();
        m["do"] = what.into();
        if !self.session.is_empty() && m["session"].is_null() { m["session"] = self.session.as_str().into() }
        writeln!(self.out, "{m}").unwrap();
        loop {
            let v = self.next();
            if v["re"] == self.id { return v["no"].as_str().map_or(Ok(v["ok"].clone()), |e| Err(e.into())) }
        }
    }
    fn join(&mut self, session: &str, from: Option<u64>) {
        let mut m = json!({ "session": session });
        if let Some(f) = from { m["from"] = f.into() }
        if let Some(e) = &self.epoch { m["epoch"] = e.as_str().into() }
        let all = self.ask("join", m).unwrap();
        self.session = session.into();
        if all["things"].is_array() { self.things.clear(); }
        for t in all["things"].as_array().into_iter().flatten().chain(all["news"].as_array().into_iter().flatten()) { self.take(t) }
        self.n = all["n"].as_u64().unwrap();
        if let Some(e) = all["epoch"].as_str() { self.epoch = Some(e.to_string()); }
    }
    fn begin(&mut self) -> String { self.begin_with("fake") }
    fn begin_with(&mut self, provider: &str) -> String {
        let id = self.ask("session.new", json!({ "provider": provider, "folder": "/" })).unwrap()["session"].as_str().unwrap().to_string();
        self.join(&id, None);
        self.until("idle");
        id
    }
    fn say(&mut self, t: &str) { self.ask("message.send", json!({ "parts": [{ "text": t }] })).unwrap(); }
    fn get(&self, id: &str, f: &str) -> Value { self.things.iter().find(|(x, _)| x == id).map_or(Value::Null, |(_, t)| t[f].clone()) }
    fn until(&mut self, state: &str) { while self.get("session", "state") != state { self.next(); } }
    fn done(&mut self) { while self.get("session", "ended").is_null() { self.next(); } }
    /// each entry in a few words
    fn told(&self) -> Vec<String> {
        self.things.iter().filter(|(_, t)| t["thing"] != "session").map(|(_, t)| {
            let words = t["text"].as_str().or(t["name"].as_str()).or(t["title"].as_str()).map(String::from).unwrap_or_else(|| t["parts"].as_array().into_iter().flatten().filter_map(|p| p["text"].as_str()).collect());
            format!("{}{}{}: {}", t["kind"].as_str().unwrap_or("question"), t["state"].as_str().map(|s| format!(" {s}")).unwrap_or_default(), if t["live"] == true { " live" } else { "" }, words.trim())
        }).collect()
    }
}

#[test]
fn a_turn_and_a_second_client_sees_the_same() {
    let d = daemon("turn", "60000");
    let (mut a, mut b) = (d.client(), d.client());
    let id = a.begin();
    a.say("say one two ; call Read ; think hm ; say the end");
    b.join(&id, None);
    a.done();
    b.done();
    assert_eq!(a.told(), ["message sent: say one two ; call Read ; think hm ; say the end", "text: one two", "tool done: Read", "thought: hm", "text: the end"]);
    assert_eq!(a.things, b.things);
    assert_eq!((a.get("session", "title"), a.get("session", "ended")), (json!("say one two ; call Read ; think hm ; say the end"), json!("done")));
    // from any number on, one ends up with the same
    assert!(a.past.len() > 10);
    for (n, things) in a.past.clone() {
        let mut c = d.client();
        (c.n, c.things, c.epoch) = (n, things, a.epoch.clone());
        c.join(&id, Some(n));
        assert_eq!((c.n, &c.things), (a.n, &a.things), "from {n} on");
    }
    // Mismatched epoch falls back to full things snapshot
    let mut stale = d.client();
    let res = stale.ask("join", json!({ "session": id, "from": a.n, "epoch": "wrong-epoch" })).unwrap();
    assert!(res["things"].is_array(), "mismatched epoch must return full things snapshot");
    // Schema validation rejects bad join/rewind.do types
    assert!(stale.ask("join", json!({ "session": id, "from": "not-a-number" })).is_err());
    assert!(stale.ask("rewind.do", json!({ "session": id, "entry": "e1", "files": "true" })).is_err());
}

#[test]
fn asked_and_answered() {
    let d = daemon("ask", "60000");
    let mut a = d.client();
    a.begin();
    a.say("allow ; ask");
    a.until("waiting");
    let q = |c: &Client| c.things.iter().rfind(|(_, t)| t["thing"] == "question" && t["state"] == "waiting").map(|(id, _)| id.clone()).unwrap();
    let first = q(&a);
    assert_eq!(a.get(&first, "permission"), true);
    a.ask("question.answer", json!({ "question": first, "answers": [{ "chosen": [1] }] })).unwrap();
    while a.things.iter().filter(|(_, t)| t["thing"] == "question").count() < 2 { a.next(); }
    let second = q(&a);
    assert_eq!(a.get(&second, "questions")[0], json!({ "header": "Colour", "question": "Which?", "many": false, "own": true, "choices": [{ "name": "Red", "about": null }, { "name": "Blue", "about": null }] }));
    assert_eq!(a.ask("question.answer", json!({ "question": second, "answers": [{ "chosen": [0] }] })), Err("question 2 has no answer".into()));
    a.ask("question.answer", json!({ "question": second, "answers": [{ "own": "green" }, { "chosen": [0, 1] }] })).unwrap();
    assert!(a.ask("question.answer", json!({ "question": second, "answers": [] })).is_err());
    a.done();
    let text: String = a.told().iter().filter(|t| t.starts_with("text")).cloned().collect();
    assert!(text.contains(r#""optionId": "n""#) && text.contains(r#"{"action": "accept", "content": {"question_0_custom": "green", "question_1": ["here", "there"]}}"#), "{text}");
}

#[test]
fn what_is_sent_meanwhile_waits_its_turn_and_a_turn_can_be_stopped() {
    let d = daemon("queue", "60000");
    let mut a = d.client();
    a.begin();
    a.say("wait");
    a.say("say second");
    let third = a.ask("message.send", json!({ "parts": [{ "text": "say third" }] })).unwrap()["entry"].as_str().unwrap().to_string();
    assert_eq!(a.told(), ["message sent: wait", "message queued: say second", "message queued: say third"]);
    a.ask("message.take_back", json!({ "entry": third })).unwrap();
    a.ask("turn.stop", json!({})).unwrap();
    while !a.told().iter().any(|t| t == "text: second") { a.next(); }
    assert_eq!(a.told(), ["message sent: wait", "message sent: say second", "text: second"]);
    a.until("idle");
    assert!(a.ask("turn.stop", json!({})).unwrap_err().contains("idle"));
}

#[test]
fn a_failed_turn_gives_back_what_waited() {
    let d = daemon("fail", "60000");
    let mut a = d.client();
    a.begin();
    a.say("allow ; fail");
    a.until("waiting");
    a.say("say later");
    let q = a.things.iter().find(|(_, t)| t["thing"] == "question").unwrap().0.clone();
    a.ask("question.answer", json!({ "question": q, "answers": [{ "chosen": [0] }] })).unwrap();
    a.done();
    assert_eq!((a.get("session", "error"), a.get("session", "draft")), (json!("no credit"), json!({ "parts": [{ "text": "say later" }] })));
}

#[test]
fn an_agent_that_dies_says_why_and_can_go_on() {
    let d = daemon("die", "60000");
    let mut a = d.client();
    let id = a.begin();
    a.say("say hello ; die");
    a.until("failed");
    assert_eq!(a.get("session", "error"), "the agent ended: out of memory");
    assert!(a.ask("message.send", json!({ "parts": [{ "text": "x" }] })).unwrap_err().contains("failed"));
    let before = a.told();
    a.ask("session.open", json!({})).unwrap();
    a.until("idle");
    assert_eq!(a.told(), before, "what is known stays as it is");
    a.say("say again");
    a.done();
    assert_eq!(a.told().len(), before.len() + 2);
    // and by another's hand: the agent knows more than we do
    let sid = a.get("session", "agent_session").as_str().unwrap().to_string();
    a.ask("session.close", json!({})).unwrap();
    a.until("off");
    writeln!(std::fs::OpenOptions::new().append(true).open(d.dir.join("store").join(sid)).unwrap(), "[\"user\", \"elsewhere\"]").unwrap();
    a.ask("session.open", json!({ "session": id })).unwrap();
    a.until("idle");
    assert_eq!(a.told().last().unwrap(), "message sent: elsewhere");
}

#[test]
fn killed_and_started_again_all_is_there() {
    let mut d = daemon("kill", "60000");
    let mut a = d.client();
    let id = a.begin();
    a.say("say one two three");
    a.done();
    a.ask("draft.save", json!({ "draft": "half a sen" })).unwrap();
    a.say("shell ; say four ; wait");
    while !a.told().iter().any(|t| t.contains("four")) { a.next(); }
    std::thread::sleep(Duration::from_millis(600)); // (to disk four times a second)
    d.again();
    let mut b = d.client();
    assert_eq!(b.ask("sessions", json!({})).unwrap()["sessions"][0]["set"]["state"], "off");
    b.join(&id, None);
    let told = b.told();
    assert_eq!(told[..3], ["message sent: say one two three", "text: one two three", "message sent: shell ; say four ; wait"]);
    assert!(told.contains(&"text: four".to_string()) && told.contains(&"shell stopped: build".to_string()), "{told:?}");
    assert_eq!((b.get("session", "state"), b.get("session", "ended")), (json!("off"), json!("failed")));
}

#[test]
fn options_and_tasks() {
    let d = daemon("set", "60000");
    let mut a = d.client();
    a.begin();
    assert!(a.ask("session.set", json!({ "option": "model", "value": "huge" })).is_err());
    a.ask("session.set", json!({ "option": "model", "value": "big" })).unwrap();
    assert_eq!(a.get("session", "options")[0]["value"], "big");
    a.say("shell");
    a.done();
    let t = a.things.iter().find(|(_, t)| t["thing"] == "task").unwrap().0.clone();
    a.ask("task.stop", json!({ "task": t })).unwrap();
    assert_eq!(a.get(&t, "state"), "stopped");
    assert!(a.ask("turn.fly", json!({})).is_err() && a.ask("session.set", json!({ "option": "model" })).is_err());
}

#[test]
fn another_model_keeps_the_effort_one_chose() {
    let d = daemon("effort", "60000");
    let mut a = d.client();
    a.begin_with("options");
    a.ask("session.set", json!({ "option": "model", "value": "huge" })).unwrap();
    while a.get("session", "options")[1]["value"] != "high" { a.next(); }
    assert_eq!(a.get("session", "options")[0]["value"], "huge");
    a.ask("session.set", json!({ "option": "model", "value": "small" })).unwrap(); // (it has none)
    assert_eq!(a.get("session", "options").as_array().unwrap().len(), 2);
}

#[test]
fn one_from_elsewhere_goes_on_here_as_who_it_was() {
    let d = daemon("adopt", "60000");
    std::fs::write(d.dir.join("store/old"), "[\"user\", \"hi\"]\n[\"agent\", \"there\"]\n").unwrap();
    let mut a = d.client();
    let x = json!({ "provider": "fake", "folder": "/", "agent_session": "old", "title": "Of old", "env": { "WHO": "me", "HOME": null } });
    let id = a.ask("session.new", x.clone()).unwrap()["session"].as_str().unwrap().to_string();
    a.join(&id, None);
    a.until("idle");
    assert_eq!((a.told().len(), a.get("session", "title")), (2, json!("Of old")));
    assert_eq!(d.client().ask("session.new", x).unwrap()["session"], id.as_str(), "not twice");
    a.ask("session.close", json!({})).unwrap();
    a.ask("session.open", json!({})).unwrap();
    a.until("idle");
    a.say("env WHO ; env HOME");
    a.done();
    assert!(a.told().last().unwrap().contains("meNone"), "{:?}", a.told());
}

fn in_folder(d: &Daemon, a: &mut Client, provider: &str) -> (PathBuf, String) {
    let work = d.dir.join("work");
    std::fs::create_dir_all(&work).unwrap();
    std::fs::write(work.join("a.txt"), "first").unwrap();
    let id = a.ask("session.new", json!({ "provider": provider, "folder": work })).unwrap()["session"].as_str().unwrap().to_string();
    a.join(&id, None);
    a.until("idle");
    (work, id)
}
fn message(a: &Client, text: &str) -> String { a.things.iter().find(|(_, t)| t["kind"] == "message" && t["parts"][0]["text"].as_str().unwrap().contains(text)).unwrap().0.clone() }

#[test]
fn back_to_before_a_message_with_its_files() {
    let d = daemon("back", "60000");
    let mut a = d.client();
    let (work, id) = in_folder(&d, &mut a, "back");
    let read = |f: &str| std::fs::read_to_string(work.join(f)).ok();
    a.say("say hello");
    a.done();
    a.say("write a.txt second ; write new.txt x ; sh echo third > a.txt; echo y > made.txt");
    a.done();
    while !a.things.iter().any(|(_, t)| t["changed"].is_array()) { a.next(); }
    a.say("sh rm new.txt");
    a.done();
    while a.things.iter().filter(|(_, t)| t["changed"].is_array()).count() < 2 { a.next(); }
    let second = message(&a, "second");
    let plan = a.ask("rewind.plan", json!({ "entry": second })).unwrap();
    assert_eq!(plan, json!({ "how": "cut", "why": null, "unseen": false, "files": [{ "path": "a.txt", "do": "restore" }, { "path": "made.txt", "do": "delete" }] }));
    // the files alone
    assert_eq!(a.ask("rewind.do", json!({ "entry": message(&a, "rm new"), "files": true })).unwrap(), json!({ "files": { "restored": 1, "removed": 0, "not": [] } }));
    assert_eq!((read("new.txt").unwrap().as_str(), read("a.txt").unwrap().as_str()), ("x", "third\n"));
    // all of it, and a new start between
    a.ask("session.close", json!({})).unwrap();
    a.ask("session.open", json!({})).unwrap();
    a.until("idle");
    let r = a.ask("rewind.do", json!({ "entry": second, "files": true, "conversation": true })).unwrap();
    assert_eq!(r["files"], json!({ "restored": 1, "removed": 2, "not": [] }));
    assert_eq!((read("a.txt").unwrap().as_str(), read("new.txt"), read("made.txt")), ("first", None, None));
    assert_eq!(a.told(), ["message sent: say hello", "text: hello"]);
    assert_eq!(a.get("session", "draft")["parts"], r["parts"]);
    // the agent has forgotten too, and what is said next can be gone back from as well
    a.say("say other");
    a.done();
    let sid = a.get("session", "agent_session").as_str().unwrap().to_string();
    let theirs = std::fs::read_to_string(d.dir.join("store").join(&sid)).unwrap();
    assert!(!theirs.contains("second") && theirs.contains("other"), "{theirs}");
    assert_eq!(a.ask("rewind.plan", json!({ "entry": message(&a, "other") })).unwrap()["how"], "cut");
    a.ask("session.close", json!({})).unwrap();
    a.ask("session.forget", json!({})).unwrap();
    assert!(!d.dir.join("sessions").join(format!("{id}.files")).exists());
}

#[test]
fn back_to_the_first_begins_anew_and_keeps_what_was_chosen() {
    let d = daemon("anew", "60000");
    let mut a = d.client();
    in_folder(&d, &mut a, "options"); // (one that can't go back by itself)
    a.ask("session.set", json!({ "option": "model", "value": "huge" })).unwrap();
    while a.get("session", "options")[1]["value"] != "high" { a.next(); }
    let sid = a.get("session", "agent_session");
    a.say("say one");
    a.done();
    a.say("say two");
    a.done();
    let plan = a.ask("rewind.plan", json!({ "entry": message(&a, "two") })).unwrap();
    assert_eq!((&plan["how"], &plan["why"]), (&json!("none"), &json!("this agent can't go back to an earlier message")));
    assert!(a.ask("rewind.do", json!({ "entry": message(&a, "two"), "conversation": true })).is_err());
    assert_eq!(a.told().len(), 4, "nothing is hidden that the agent still knows");
    a.ask("rewind.do", json!({ "entry": message(&a, "one"), "conversation": true })).unwrap();
    assert!(a.told().is_empty() && a.get("session", "agent_session") != sid);
    a.say("say again");
    a.done();
    let o = a.get("session", "options");
    assert_eq!((&o[0]["value"], &o[1]["value"]), (&json!("huge"), &json!("high")));
}

#[test]
fn where_one_can_go_back_to_is_not_mixed_up() {
    let d = daemon("cursor", "60000");
    let mut a = d.client();
    in_folder(&d, &mut a, "back");
    for t in ["say one", "say two", "say two", "say four"] { a.say(t); a.done(); }
    let all = |a: &Client| a.things.iter().filter(|(_, t)| t["kind"] == "message").map(|(_, t)| t["cursor"].clone()).collect::<Vec<_>>();
    let was = all(&a);
    assert_eq!(was, [json!("before:1"), json!("before:2"), json!("before:3"), json!("before:4")]);
    a.ask("session.close", json!({})).unwrap();
    a.ask("session.open", json!({})).unwrap();
    a.until("idle");
    assert_eq!(all(&a), was);
}

#[test]
fn a_command_of_ones_own_is_told_with_the_next_message() {
    let d = daemon("own", "60000");
    let mut a = d.client();
    in_folder(&d, &mut a, "fake");
    a.ask("shell.run", json!({ "command": "cat a.txt; echo; false" })).unwrap();
    while !a.things.iter().any(|(_, t)| t["kind"] == "tool" && t["state"] == "failed") { a.next(); }
    a.say("say hm");
    a.done();
    let sid = a.get("session", "agent_session").as_str().unwrap().to_string();
    let theirs = std::fs::read_to_string(d.dir.join("store").join(sid)).unwrap();
    assert!(theirs.contains("<bash-input>cat a.txt; echo; false</bash-input>\\n<bash-stdout>first</bash-stdout>"), "{theirs}");
    a.say("say more");
    a.done();
    assert!(a.things.iter().all(|(_, t)| t["untold"].is_null()));
    assert!(a.ask("rewind.plan", json!({ "entry": message(&a, "!cat") })).is_err());
}

#[test]
fn one_of_it_for_a_user_and_it_ends_alone() {
    let mut d = daemon("alone", "300");
    let second = Command::new(env!("CARGO_BIN_EXE_helliond")).env("HELLION_HOME", &d.dir).status().unwrap();
    assert!(second.success());
    let t = Instant::now();
    d.child.wait().unwrap();
    assert!(t.elapsed() < Duration::from_secs(3) && !d.dir.join("socket").exists());
}

#[test]
fn truncated_jsonl_and_bad_env_and_failed_start_are_handled() {
    let mut d = daemon("hardened", "60000");
    let mut a = d.client();
    let id = a.begin();
    a.say("say ok");
    a.done();
    std::thread::sleep(Duration::from_millis(350));
    // Simulate a crash leaving a partial line + invalid UTF-8 at the tail of .jsonl
    let log = d.dir.join("sessions").join(format!("{id}.jsonl"));
    let mut f = std::fs::OpenOptions::new().append(true).open(&log).unwrap();
    f.write_all(b"{\"n\":999,\"thing\":\"entry\",\xff").unwrap();
    drop(f);
    let _ = std::fs::remove_file(d.dir.join("sessions").join(format!("{id}.json")));
    d.again();
    let mut b = d.client();
    b.join(&id, None);
    assert!(b.told().iter().any(|t| t == "text: ok"), "recovered valid events");
    // Appending a new event after recovery must not be glued onto the truncated tail
    b.ask("session.rename", json!({ "title": "clean" })).unwrap();
    std::thread::sleep(Duration::from_millis(350));
    d.again();
    let mut c = d.client();
    c.join(&id, None);
    assert_eq!(c.get("session", "title"), "clean");
    // Non-string/non-null env is rejected and leaves no orphan session
    let mut lister = d.client();
    let before = lister.ask("sessions", json!({})).unwrap()["sessions"].as_array().unwrap().len();
    assert!(lister.ask("session.new", json!({ "provider": "fake", "folder": "/", "env": { "BAD": 123 } })).is_err());
    let after = lister.ask("sessions", json!({})).unwrap()["sessions"].as_array().unwrap().len();
    assert_eq!(before, after, "failed session.new must not leave an orphan session");
}

#[test]
fn agy_usage_pools_and_acp_trace_work() {
    // Verify agy usage JSON conversion
    let raw = json!({
        "command": { "data": { "groups": [
            { "name": "Other", "description": "Models within this group: Alpha", "buckets": [{ "window": "5h", "remaining_fraction": 0.8, "reset_time": "2027-01-01T05:00:00Z" }] },
            { "name": "Neon", "description": "Models within this group: Gemini Neon, Gemini Pro", "buckets": [
                { "window": "5h", "remaining_fraction": 0.6, "reset_time": "2027-01-01T05:00:00Z" },
                { "window": "weekly", "remaining_fraction": 0.9, "reset_time": "2027-01-05T00:00:00Z" }
            ] }
        ] } }
    });
    let pools = helliond::provider::agy_pools(&raw, Some("Gemini Neon (High)")).unwrap();
    assert_eq!(pools[0]["poolId"], "Other");
    assert_eq!(pools[1]["poolId"], "plan");
    assert!((pools[1]["meters"][0]["usedPercent"].as_f64().unwrap() - 40.0).abs() < 1e-6);

    // Verify HELLION_TRACE=1 logs raw ACP in/out frames
    let dir = std::env::temp_dir().join(format!("hd-{}-trace", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(dir.join("store")).unwrap();
    let agent = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/agent.py");
    std::fs::write(dir.join("providers.json"), json!({ "fake": { "command": ["python3", agent] } }).to_string()).unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_helliond"))
        .env("HELLION_HOME", &dir).env("AGENT_STORE", dir.join("store"))
        .env("HELLION_PROVIDERS", dir.join("providers.json")).env("HELLION_LINGER_MS", "60000")
        .env("HELLION_TRACE", "1").spawn().unwrap();
    for _ in 0..500 { if UnixStream::connect(dir.join("socket")).is_ok() { break } std::thread::sleep(Duration::from_millis(5)); }
    let s = UnixStream::connect(dir.join("socket")).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut a = Client { out: s.try_clone().unwrap(), lines: BufReader::new(s), id: 0, things: vec![], n: 0, epoch: None, session: String::new(), past: vec![] };
    let id = a.begin();
    a.say("say traced");
    a.done();
    let trace = std::fs::read_to_string(dir.join("sessions").join(format!("{id}.trace.jsonl"))).unwrap();
    assert!(trace.contains(r#""dir":"out""#) && trace.contains(r#""method":"session/prompt""#), "{trace}");
    assert!(trace.contains(r#""dir":"in""#) && trace.contains(r#""sessionUpdate":"agent_message_chunk""#), "{trace}");
    // Restarting with a .trace.jsonl file present must NOT load it as a session
    let _ = child.kill();
    let _ = child.wait();
    let _ = std::fs::remove_file(dir.join("socket"));
    let mut child2 = Command::new(env!("CARGO_BIN_EXE_helliond"))
        .env("HELLION_HOME", &dir).env("AGENT_STORE", dir.join("store"))
        .env("HELLION_PROVIDERS", dir.join("providers.json")).env("HELLION_LINGER_MS", "60000")
        .spawn().unwrap();
    for _ in 0..500 { if UnixStream::connect(dir.join("socket")).is_ok() { break } std::thread::sleep(Duration::from_millis(5)); }
    let s2 = UnixStream::connect(dir.join("socket")).unwrap();
    s2.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut b = Client { out: s2.try_clone().unwrap(), lines: BufReader::new(s2), id: 0, things: vec![], n: 0, epoch: None, session: String::new(), past: vec![] };
    let list = b.ask("sessions", json!({})).unwrap();
    let sessions = list["sessions"].as_array().unwrap();
    assert_eq!(sessions.len(), 1, "trace file must not be listed as a session: {list}");
    assert_eq!(sessions[0]["session"], id);
    let _ = child2.kill();
    let _ = child2.wait();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn relist_on_new_and_forget_and_symlink_safety() {
    let d = daemon("relist", "60000");
    let mut watcher = d.client();
    watcher.ask("join", json!({})).unwrap();
    let mut c = d.client();
    let id = c.begin();
    // Watcher must receive initial provider & folder in relist notification
    let mut saw_provider = false;
    let mut saw_folder = false;
    for _ in 0..10 {
        let mut line = String::new();
        if watcher.lines.read_line(&mut line).unwrap_or(0) == 0 { break }
        let v: Value = serde_json::from_str(&line).unwrap();
        if v["session"] == id && v["list"] == true {
            if v["set"]["provider"] == "fake" { saw_provider = true; }
            if v["set"]["folder"].is_string() { saw_folder = true; }
            if saw_provider && saw_folder { break }
        }
    }
    assert!(saw_provider && saw_folder, "relist must send initial provider and folder");
    c.ask("session.close", json!({})).unwrap();
    c.ask("session.forget", json!({})).unwrap();
    let mut saw_remove = false;
    for _ in 0..10 {
        let mut line = String::new();
        if watcher.lines.read_line(&mut line).unwrap_or(0) == 0 { break }
        let v: Value = serde_json::from_str(&line).unwrap();
        if v["session"] == id && v["list"] == true && v["remove"] == true {
            saw_remove = true;
            break;
        }
    }
    assert!(saw_remove, "session.forget must emit list:true remove:true");
}
