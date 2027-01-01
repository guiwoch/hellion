//! An agent's process: lines in, lines out. What they mean is no matter here.
use crate::hub::Event;
use crate::store::{MAX_LINE, read_line_capped};
use serde_json::{Map, Value};
use std::collections::VecDeque;
use std::io::{BufReader, Write};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub struct Agent {
    /// which start of it: what a former one still says is not mixed in
    pub run: u64,
    lines: Option<Sender<String>>,
    child: Arc<Mutex<Child>>,
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

fn terminate(child: &Mutex<Child>, grace: Duration) {
    let end = Instant::now() + grace;
    loop {
        if !matches!(lock(child).try_wait(), Ok(None)) { return }
        if Instant::now() >= end { break }
        std::thread::sleep(Duration::from_millis(20));
    }
    let mut c = lock(child);
    let _ = c.kill();
    let _ = c.wait();
}

impl Agent {
    pub fn start(session: &str, run: u64, command: &[String], folder: &str, env: Option<&Map<String, Value>>, hub: Sender<Event>) -> Result<Agent, String> {
        let (program, args) = command.split_first().ok_or("no command for this provider")?;
        let mut c = Command::new(program);
        c.args(args).current_dir(folder).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        for (k, v) in env.into_iter().flatten() {
            match v {
                Value::String(s) => { c.env(k, s); }
                Value::Null => { c.env_remove(k); }
                _ => return Err(format!("env.{k} must be a string or null")),
            }
        }
        let mut child = c.spawn().map_err(|e| format!("{program}: {e}"))?;
        let (mut input, output, errors) = (child.stdin.take().unwrap(), child.stdout.take().unwrap(), child.stderr.take().unwrap());
        let child = Arc::new(Mutex::new(child));
        // (an agent that doesn't read holds up nobody but itself)
        let (lines, rest) = channel::<String>();
        std::thread::spawn(move || for l in rest { if writeln!(input, "{l}").and_then(|_| input.flush()).is_err() { break } });
        let last = Arc::new(Mutex::new(VecDeque::new()));
        let keep = last.clone();
        std::thread::spawn(move || {
            let mut r = BufReader::new(errors);
            let mut buf = Vec::new();
            while let Ok(Some(l)) = read_line_capped(&mut r, &mut buf, 64 * 1024) {
                if l.is_empty() { continue }
                let mut k = lock(&keep);
                if k.len() == 5 { k.pop_front(); }
                k.push_back(l);
            }
        });
        let (id, its) = (session.to_string(), child.clone());
        std::thread::spawn(move || {
            let mut r = BufReader::new(output);
            let mut buf = Vec::new();
            while let Ok(Some(l)) = read_line_capped(&mut r, &mut buf, MAX_LINE) {
                if let Ok(v) = serde_json::from_str(&l) { if hub.send(Event::Said(id.clone(), run, v)).is_err() { return } }
            }
            // (its output is closed: give it a moment, then kill and reap)
            let end = Instant::now() + Duration::from_secs(3);
            let status = loop {
                match lock(&its).try_wait() {
                    Ok(Some(s)) => break s.to_string(),
                    Err(e) => break e.to_string(),
                    Ok(None) if Instant::now() >= end => {
                        let mut c = lock(&its);
                        let _ = c.kill();
                        break match c.wait() { Ok(s) => s.to_string(), Err(e) => e.to_string() };
                    }
                    Ok(None) => {}
                }
                std::thread::sleep(Duration::from_millis(20));
            };
            // Brief grace for stderr lines to flush without hanging if a grandchild inherited stderr
            std::thread::sleep(Duration::from_millis(20));
            let why = lock(&last).iter().cloned().collect::<Vec<_>>().join(" · ");
            let _ = hub.send(Event::Ended(id, run, if why.is_empty() { format!("the agent ended ({status})") } else { format!("the agent ended: {why}") }));
        });
        Ok(Agent { run, lines: Some(lines), child })
    }
    pub fn say(&self, v: &Value) {
        if let Some(l) = &self.lines { let _ = l.send(v.to_string()); }
    }
    /// Synchronously stop and reap the child (used on daemon shutdown so no agent is orphaned).
    pub fn stop_now(mut self) {
        self.lines = None;
        terminate(&self.child, Duration::from_millis(1500));
    }
}
/// Its input is closed, which is how an agent is told to end; if it stays, it is made to.
impl Drop for Agent {
    fn drop(&mut self) {
        if self.lines.take().is_none() { return }
        let child = self.child.clone();
        std::thread::spawn(move || terminate(&child, Duration::from_secs(2)));
    }
}
