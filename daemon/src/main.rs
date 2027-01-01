//! helliond: see README.md
use helliond::{client, hub::{self, Hub}};
use serde_json::{Map, Value, json};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};

unsafe extern "C" {
    fn signal(sig: i32, handler: extern "C" fn(i32)) -> usize;
}
extern "C" fn on_signal(_sig: i32) {
    hub::request_stop();
}

const HELP: &str = "helliond                       run it (once per user; a second one just ends)
helliond do ACTION [name=value …]   ask it for something, e.g.  do session.new provider=claude folder=.
helliond watch [SESSION]       all that happens, as it does; without a session: the list
helliond schema                what exists and what can be asked
helliond where                 its socket
helliond --version             print daemon version

A value that is JSON is taken as such. Kept in $HELLION_HOME, or ~/.local/state/hellion.";

fn home() -> PathBuf {
    let var = |k: &str| std::env::var(k).ok().filter(|v| !v.is_empty()).map(PathBuf::from);
    var("HELLION_HOME").or_else(|| var("XDG_STATE_HOME").map(|d| d.join("hellion"))).unwrap_or_else(|| var("HOME").unwrap_or_default().join(".local/state/hellion"))
}

fn providers() -> Result<Value, String> {
    let mut all = json!({ "claude": { "command": ["claude-agent-acp"] }, "agy": { "command": ["agy", "acp"] }, "codex": { "command": ["codex-acp"] } });
    if let Ok(path) = std::env::var("HELLION_PROVIDERS") {
        let own: Value = serde_json::from_str(&std::fs::read_to_string(&path).map_err(|e| format!("{path}: {e}"))?).map_err(|e| format!("{path}: {e}"))?;
        for (k, v) in own.as_object().ok_or(format!("{path}: not an object"))? { all[k] = v.clone(); }
    }
    Ok(all)
}

fn run(dir: &Path) -> Result<(), String> {
    let say = |e: std::io::Error| e.to_string();
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(dir).map_err(say)?;
    if !dir.is_symlink() {
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)).map_err(say)?; // (only the user gets to the socket)
    }
    let lock = std::fs::File::create(dir.join("lock")).map_err(say)?;
    if lock.try_lock().is_err() { return Ok(()) } // (there is one already)
    unsafe {
        signal(2, on_signal);  // SIGINT
        signal(15, on_signal); // SIGTERM
    }
    let socket = dir.join("socket");
    let _ = std::fs::remove_file(&socket);
    let linger = std::env::var("HELLION_LINGER_MS").ok().and_then(|v| v.parse().ok()).unwrap_or(10 * 60_000);
    let (tx, rx) = std::sync::mpsc::channel();
    let hub = Hub::new(dir, tx.clone(), providers()?, linger).map_err(say)?;
    client::listen(UnixListener::bind(&socket).map_err(say)?, tx);
    hub.run(rx);
    let _ = std::fs::remove_file(&socket);
    Ok(())
}

fn ask(dir: &Path, msg: &Value, follow: bool) -> Result<(), String> {
    let mut s = UnixStream::connect(dir.join("socket")).map_err(|e| format!("no daemon at {}: {e}", dir.display()))?;
    writeln!(s, "{msg}").map_err(|e| e.to_string())?;
    for l in BufReader::new(s).lines().map_while(Result::ok) {
        let v: Value = serde_json::from_str(&l).map_err(|e| e.to_string())?;
        if let Some(no) = v["no"].as_str() { return Err(no.into()) }
        if v["re"] == msg["id"] { if follow { println!("{}", v["ok"]) } else { println!("{:#}", v["ok"]); return Ok(()) } }
        else if follow { println!("{v}") }
    }
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let dir = home();
    let done = match args[..] {
        [] => run(&dir),
        ["do", action, ref rest @ ..] => {
            let mut m: Map<String, Value> = rest.iter().filter_map(|a| a.split_once('=')).map(|(k, v)| (k.into(), serde_json::from_str(v).ok().filter(|x: &Value| !x.is_number()).unwrap_or(v.into()))).collect();
            if let Some(Value::String(f)) = m.get("folder") { if let Ok(p) = Path::new(f).canonicalize() { m["folder"] = json!(p); } }
            m.insert("do".into(), action.into());
            m.insert("id".into(), 1.into());
            ask(&dir, &m.into(), false)
        }
        ["watch"] => ask(&dir, &json!({ "id": 1, "do": "join" }), true),
        ["watch", s] => ask(&dir, &json!({ "id": 1, "do": "join", "session": s }), true),
        ["schema"] => { println!("{:#}", *helliond::schema::SCHEMA); Ok(()) }
        ["where"] => { println!("{}", dir.join("socket").display()); Ok(()) }
        ["-V"] | ["--version"] | ["version"] => { println!("helliond {}", env!("CARGO_PKG_VERSION")); Ok(()) }
        _ => { println!("{HELP}"); Ok(()) }
    };
    if let Err(e) = done { eprintln!("{e}"); std::process::exit(1) }
}
