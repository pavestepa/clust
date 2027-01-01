mod analysis;
mod builtins;
mod call_hints;
mod document;
mod editing;
mod io_adapter;
mod json_adapter;
mod language;
mod queries;
mod rename;
mod semantic;
mod symbols;

use analysis::{Analysis, Documents};
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    collections::BTreeSet,
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};

enum Event {
    Message(Value),
    End,
    Ready(i64, Analysis),
}

struct Host {
    tx: mpsc::Sender<Event>,
    rx: mpsc::Receiver<Event>,
    open: Documents,
    current: Analysis,
    dirty: Option<Instant>,
    busy: bool,
    published: BTreeSet<String>,
    values: Vec<Value>,
    encoded: Vec<u8>,
    failed: bool,
}

impl Host {
    fn new() -> Self {
        let (tx, rx) = mpsc::channel();
        let reader = tx.clone();
        thread::spawn(move || {
            while let Some(message) = io_adapter::read() {
                if reader.send(Event::Message(message)).is_err() {
                    return;
                }
            }
            let _ = reader.send(Event::End);
        });
        Self {
            tx,
            rx,
            open: Documents::new(),
            current: Analysis::default(),
            dirty: None,
            busy: false,
            published: BTreeSet::new(),
            values: vec![],
            encoded: vec![],
            failed: false,
        }
    }
    fn save(&mut self, v: Value) -> i32 {
        if v.is_null() {
            return 0;
        }
        self.values.push(v);
        self.values.len() as i32 - 1
    }
    fn value(&self, n: i32) -> &Value {
        self.values.get(n as usize).unwrap_or(&Value::Null)
    }
    fn next(&mut self, revision: i64, delay: i32) -> i32 {
        self.values.clear();
        self.values.push(Value::Null);
        if delay >= 0 {
            self.dirty = Some(Instant::now() + Duration::from_millis(delay as u64));
        }
        while !self.failed {
            let event = if let Some(deadline) = self.dirty.filter(|_| !self.busy) {
                if Instant::now() >= deadline {
                    self.busy = true;
                    self.dirty = None;
                    let snapshot = self.open.clone();
                    let tx = self.tx.clone();
                    thread::spawn(move || {
                        let analysis = Analysis::build(&snapshot);
                        let _ = tx.send(Event::Ready(revision, analysis));
                    });
                    continue;
                }
                let Ok(event) = self
                    .rx
                    .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                else {
                    continue;
                };
                event
            } else {
                self.rx.recv().unwrap_or(Event::End)
            };
            match event {
                Event::End => break,
                Event::Message(m) => return self.save(m),
                Event::Ready(rev, a) => {
                    self.busy = false;
                    if rev != revision {
                        continue;
                    }
                    let next: BTreeSet<_> =
                        self.open.keys().chain(a.errors.keys()).cloned().collect();
                    let batch = next
                        .union(&self.published)
                        .map(|uri| {
                            let version = self.open.get(uri).and_then(|d| d.version);
                            let errors = a.errors.get(uri).map(Vec::as_slice).unwrap_or_default();
                            json!([uri, version, errors])
                        })
                        .collect();
                    self.current = a;
                    self.published = next;
                    return -self.save(Value::Array(batch));
                }
            }
        }
        0
    }
}

// Clust calls the adapter synchronously on the server thread. Handles never
// cross the worker boundary. The reader and checker own their snapshots.
thread_local! { static HOST: RefCell<Host> = RefCell::new(Host::new()); }
fn host<T>(f: impl FnOnce(&mut Host) -> T) -> T {
    HOST.with_borrow_mut(f)
}
#[no_mangle]
extern "C" fn lsp_receive(rev: i64, delay: i32) -> i32 {
    host(|h| h.next(rev, delay))
}
#[no_mangle]
extern "C" fn lsp_update(uri: i32, version: i32, text: i32) -> i32 {
    host(|h| {
        let Some(u) = h.value(uri).as_str().map(str::to_owned) else {
            return 0;
        };
        if text == 0 {
            return i32::from(h.open.remove(&u).is_some());
        }
        let v = h.value(version).as_i64();
        if h.open.get(&u).is_some_and(|d| d.version >= v) {
            return 0;
        }
        let Some(source) = h.value(text).as_str() else {
            return 0;
        };
        h.open.insert(u, document::Document::new(source.into(), v));
        1
    })
}
#[no_mangle]
extern "C" fn lsp_inspect(op: i32, params: i32) -> i32 {
    host(|h| {
        let result = queries::inspect(
            h.value(op).as_str().unwrap_or(""),
            h.value(params),
            &h.open,
            &h.current,
        );
        h.save(result.unwrap_or_else(|e| json!({"failure":e})))
    })
}
unsafe extern "C" {
    fn clust_server() -> i32;
}
fn main() -> std::process::ExitCode {
    // SAFETY: the linked server has no arguments and returns a process status.
    std::process::ExitCode::from(unsafe { clust_server() } as u8)
}
