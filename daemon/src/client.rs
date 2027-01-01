//! Clients over the socket: one JSON message a line, each way.
use crate::hub::Event;
use crate::store::{MAX_LINE, read_line_capped};
use serde_json::{Value, json};
use std::io::{BufReader, BufWriter, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::mpsc::{Sender, SyncSender, sync_channel};

pub struct Client { lines: SyncSender<String>, socket: UnixStream }

impl Client {
    /// false: it is far behind, or gone
    pub fn tell(&self, v: &Value) -> bool { self.lines.try_send(v.to_string()).is_ok() }
}
impl Drop for Client {
    fn drop(&mut self) { let _ = self.socket.shutdown(std::net::Shutdown::Read); }
}

fn serve(id: u64, socket: UnixStream, hub: &Sender<Event>) -> std::io::Result<()> {
    let (lines, rest) = sync_channel::<String>(20_000);
    let mut out = BufWriter::new(socket.try_clone()?);
    std::thread::spawn(move || {
        while let Ok(l) = rest.recv() {
            // (all that is there, then out with it)
            let mut next = Some(l);
            while let Some(l) = next {
                if writeln!(out, "{l}").is_err() { return }
                next = rest.try_recv().ok();
            }
            if out.flush().is_err() { return }
        }
    });
    let complain = lines.clone();
    let mut reader = BufReader::new(socket.try_clone()?);
    let _ = hub.send(Event::Came(id, Client { lines, socket }));
    let mut buf = Vec::new();
    while let Ok(Some(l)) = read_line_capped(&mut reader, &mut buf, MAX_LINE) {
        if l.trim().is_empty() { continue }
        match serde_json::from_str::<Value>(&l) {
            Ok(v) if v.is_object() => { let _ = hub.send(Event::Asked(id, v)); }
            _ => { let _ = complain.try_send(json!({ "no": "that is no JSON message" }).to_string()); }
        }
    }
    Ok(())
}

pub fn listen(socket: UnixListener, hub: Sender<Event>) {
    std::thread::spawn(move || {
        for (id, s) in socket.incoming().flatten().enumerate() {
            let hub = hub.clone();
            std::thread::spawn(move || {
                let _ = serve(id as u64, s, &hub);
                let _ = hub.send(Event::Left(id as u64));
            });
        }
    });
}
