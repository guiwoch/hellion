//! An agent's process: lines in, lines out. What they mean is no matter here.
use crate::hub::Event;
use serde_json::{Map, Value};
use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Write};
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

impl Agent {
    pub fn start(session: &str, run: u64, command: &[String], folder: &str, env: Option<&Map<String, Value>>, hub: Sender<Event>) -> Result<Agent, String> {
        let (program, args) = command.split_first().ok_or("no command for this provider")?;
        let mut c = Command::new(program);
        c.args(args).current_dir(folder).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        for (k, v) in env.into_iter().flatten() {
            match v.as_str() { Some(v) => c.env(k, v), None => c.env_remove(k) };
        }
        let mut child = c.spawn().map_err(|e| format!("{program}: {e}"))?;
        let (mut input, output, errors) = (child.stdin.take().unwrap(), child.stdout.take().unwrap(), child.stderr.take().unwrap());
        let child = Arc::new(Mutex::new(child));
        // (an agent that doesn't read holds up nobody but itself)
        let (lines, rest) = channel::<String>();
        std::thread::spawn(move || for l in rest { if writeln!(input, "{l}").and_then(|_| input.flush()).is_err() { break } });
        let last = Arc::new(Mutex::new(VecDeque::new()));
        let keep = last.clone();
        let complaints = std::thread::spawn(move || for l in BufReader::new(errors).lines().map_while(Result::ok) {
            let mut k = keep.lock().unwrap();
            if k.len() == 5 { k.pop_front(); }
            k.push_back(l);
        });
        let (id, its) = (session.to_string(), child.clone());
        std::thread::spawn(move || {
            for l in BufReader::new(output).lines().map_while(Result::ok) {
                if let Ok(v) = serde_json::from_str(&l) { if hub.send(Event::Said(id.clone(), run, v)).is_err() { return } }
            }
            // (its output is closed: give it a moment, then it must go)
            let end = Instant::now() + Duration::from_secs(3);
            let status = loop {
                let now = its.lock().unwrap().try_wait();
                match now {
                    Ok(Some(s)) => break s.to_string(),
                    Err(e) => break e.to_string(),
                    Ok(None) if Instant::now() > end => { let _ = its.lock().unwrap().kill(); }
                    Ok(None) => {}
                }
                std::thread::sleep(Duration::from_millis(20));
            };
            let _ = complaints.join();
            let why = last.lock().unwrap().iter().cloned().collect::<Vec<_>>().join(" · ");
            let _ = hub.send(Event::Ended(id, run, if why.is_empty() { format!("the agent ended ({status})") } else { format!("the agent ended: {why}") }));
        });
        Ok(Agent { run, lines: Some(lines), child })
    }
    pub fn say(&self, v: &Value) {
        if let Some(l) = &self.lines { let _ = l.send(v.to_string()); }
    }
}
/// Its input is closed, which is how an agent is told to end; if it stays, it is made to.
impl Drop for Agent {
    fn drop(&mut self) {
        self.lines = None;
        let child = self.child.clone();
        std::thread::spawn(move || {
            for _ in 0..100 {
                let now = child.lock().unwrap().try_wait();
                if !matches!(now, Ok(None)) { return }
                std::thread::sleep(Duration::from_millis(20));
            }
            let _ = child.lock().unwrap().kill();
        });
    }
}
