//! Single-owner Clust server. Every suspended operation owns its state.
#[path = "native/http.rs"]
mod http;
#[cfg(all(test, not(feature = "profile")))]
mod pairs;
mod pg;
#[cfg(feature = "profile")]
#[path = "native/profile.rs"]
mod profile;
#[cfg(all(
    test,
    any(trial_control, service_frames, service_records),
    not(feature = "profile")
))]
#[path = "native/streams.rs"]
mod streams;
use clust_runtime::{
    continuation::{
        run_scheduled_with_budget, Driver, Fd, IoRequest, Phase, Readiness, Schedule, Step,
    },
    io::{tcp::BufferedSocket, IoDriver},
};
use http::{HandlerSet, Head};
use pg::{Pending, Progress, Query, Row, Session};
#[cfg(feature = "profile")]
use profile::{Recorder, Stage, Trace};
use std::{
    cell::RefCell,
    collections::VecDeque,
    env,
    ffi::CString,
    io::{self, Write},
    net::{TcpListener, TcpStream},
    os::fd::OwnedFd,
    rc::Rc,
    sync::Arc,
};

const HEAD_LIMIT: usize = 4096;
const BODY_LIMIT: usize = 1024;

// This server owns its stream flags until close. Protocol-library waits
// observe separate descriptors and never opt into stream configuration.
fn planned_driver(mut driver: IoDriver, handler: HandlerSet) -> IoDriver {
    if handler.puro && !cfg!(runtime_r0) {
        driver.reuse_stream_setup();
        #[cfg(trial_r11general)]
        driver.reuse_send_setup();
    }
    driver
}

fn schedule(handler: HandlerSet) -> Schedule {
    if handler.puro && cfg!(runtime_r345c) {
        Schedule::AdaptiveIo
    } else if handler.puro && cfg!(runtime_r5adaptive) {
        Schedule::Adaptive
    } else if handler.puro && cfg!(runtime_r5) {
        Schedule::ShortBatch
    } else if handler.puro && cfg!(runtime_r5wake) {
        Schedule::WorkerWake
    } else {
        Schedule::Standard
    }
}

struct Client {
    socket: BufferedSocket,
    handler: HandlerSet,
    #[cfg(feature = "profile")]
    trace: Trace,
}

struct Job {
    client: Client,
    head: Head,
    query: Query,
}

enum Slot {
    Pg(Session, Fd),
    #[cfg(test)]
    Test(Rc<RefCell<std::collections::HashMap<i32, Row>>>),
}

struct Pool {
    bulk: bool,
    idle: Vec<Slot>,
    waiting: VecDeque<Job>,
    #[cfg(feature = "profile")]
    recorder: Recorder,
}
type Shared = Rc<RefCell<Pool>>;

impl Pool {
    fn submit(pool: Shared, job: Job) -> Step {
        let slot = pool.borrow_mut().idle.pop();
        match slot {
            Some(slot) => job.start(pool, slot),
            None => {
                // A waiting client cannot issue another request until its reply.
                pool.borrow_mut().waiting.push_back(job);
                Step::Complete
            }
        }
    }

    fn release(pool: Shared, slot: Slot, reply: impl FnOnce(bool) -> Step + 'static) -> Step {
        let next = pool.borrow_mut().waiting.pop_front();
        if let Some(job) = next {
            #[cfg(feature = "profile")]
            let mut job = job;
            #[cfg(feature = "profile")]
            job.client.trace.mark(Stage::Pool);
            Step::Fork(
                Box::new(move || {
                    #[cfg(feature = "profile")]
                    job.client.trace.mark(Stage::HandoffQueue);
                    job.start(pool, slot)
                }),
                Box::new(move || reply(true)),
            )
        } else {
            pool.borrow_mut().idle.push(slot);
            reply(false)
        }
    }
}

#[cfg(test)]
fn apply(rows: &mut std::collections::HashMap<i32, Row>, id: i32, query: &Query) -> Option<Row> {
    match query {
        Query::Insert(title) => {
            assert!(rows
                .insert(
                    id,
                    Row {
                        id,
                        title: title.clone(),
                        done: false
                    }
                )
                .is_none());
            rows.get(&id).cloned()
        }
        Query::Read => rows.get(&id).cloned(),
        Query::Title(title) => {
            rows.get_mut(&id).unwrap().title = title.clone();
            rows.get(&id).cloned()
        }
        Query::Done(done) => {
            rows.get_mut(&id).unwrap().done = *done;
            rows.get(&id).cloned()
        }
        Query::Delete => rows.remove(&id),
    }
}

impl Job {
    fn start(self, pool: Shared, slot: Slot) -> Step {
        match slot {
            Slot::Pg(mut session, fd) => {
                session
                    .send(self.head.id, &self.query)
                    .expect("PostgreSQL send");
                // libpq copied the parameters during send. The task only
                // retains the method and the client across database waits.
                let reply = Reply {
                    client: self.client,
                    method: self.head.method,
                };
                reply.advance(pool, session, fd, Pending::default(), false)
            }
            #[cfg(test)]
            Slot::Test(ref store) => {
                let id = self.head.id;
                let mut rows = store.borrow_mut();
                let row = apply(&mut rows, id, &self.query);
                drop(rows);
                let reply = Reply {
                    client: self.client,
                    method: self.head.method,
                };
                // The map and its borrow are finished. This private handoff
                // has no user yield or outstanding I/O. Exactly one reply
                // follows before the driver regains control at socket.send.
                if cfg!(all(puro_local_handlers, not(any(runtime_r0, runtime_r1))))
                    && reply.client.handler.puro
                {
                    reply.finish(pool, slot, row)
                } else {
                    Step::Ready(Box::new(move || reply.finish(pool, slot, row)))
                }
            }
        }
    }
}

struct Reply {
    client: Client,
    method: i32,
}

impl Reply {
    fn advance(
        self,
        pool: Shared,
        mut session: Session,
        fd: Fd,
        mut pending: Pending,
        readable: bool,
    ) -> Step {
        let interest = match pending
            .advance(&mut session, readable)
            .expect("PostgreSQL query")
        {
            Progress::Done(row) => return self.finish(pool, Slot::Pg(session, fd), row),
            Progress::Read => Readiness::Read,
            Progress::Write => Readiness::Write,
        };
        #[cfg(feature = "profile")]
        let mut reply = self;
        #[cfg(not(feature = "profile"))]
        let reply = self;
        #[cfg(feature = "profile")]
        reply.client.trace.mark(Stage::PgActive);
        IoRequest::wait(fd.clone(), interest, move |result| {
            result.expect("PostgreSQL readiness");
            #[cfg(feature = "profile")]
            reply.client.trace.resumed(match interest {
                Readiness::Read => Stage::PgRead,
                Readiness::Write => Stage::PgWrite,
            });
            reply.advance(pool, session, fd, pending, interest == Readiness::Read)
        })
    }

    fn finish(self, pool: Shared, slot: Slot, row: Option<Row>) -> Step {
        let status = if row.is_none() {
            404
        } else if self.method == 2 {
            201
        } else {
            200
        };
        let row = if self.method == 4 { None } else { row };
        let client = self.client;
        #[cfg(feature = "profile")]
        let mut client = client;
        #[cfg(feature = "profile")]
        client.trace.mark(Stage::PgActive);
        Pool::release(pool.clone(), slot, move |_forked| {
            #[cfg(feature = "profile")]
            if _forked {
                client.trace.mark(Stage::ReplyQueue);
            }
            client.reply(pool, status, row)
        })
    }
}

fn delimiter(input: &[u8], marker: [u8; 4]) -> Option<usize> {
    #[cfg(trial_r13)]
    return clust_runtime::io::readiness::framed::find_marker(input, marker);
    #[cfg(not(trial_r13))]
    input.windows(4).position(|w| w == marker)
}

#[derive(Default)]
struct Decoder {
    scan: usize,
    parsed: Option<(usize, Head)>,
}

impl Decoder {
    fn parse(
        &mut self,
        handler: HandlerSet,
        bytes: &[u8],
    ) -> Result<Option<(usize, Head, Query)>, ()> {
        let (end, head) = match self.parsed.take() {
            Some(part) => part,
            None => {
                let limit = bytes.len().min(HEAD_LIMIT);
                let Some(i) = delimiter(&bytes[self.scan..limit], *b"\r\n\r\n") else {
                    if limit == HEAD_LIMIT {
                        return Err(());
                    }
                    // A header terminator can straddle two receive completions.
                    self.scan = limit.saturating_sub(3);
                    return Ok(None);
                };
                let end = self.scan + i + 4;
                let Some(head) = handler.head(&bytes[..end]) else {
                    return Err(());
                };
                (end, head)
            }
        };
        let total = end + head.size;
        if bytes.len() < total {
            self.parsed = Some((end, head));
            return Ok(None);
        }
        let Some(query) = handler.query(head.method, &bytes[end..total]) else {
            return Err(());
        };

        self.scan = 0;
        Ok(Some((total, head, query)))
    }
}

impl Client {
    fn new(fd: Fd, handler: HandlerSet) -> Self {
        Self {
            socket: BufferedSocket::new(fd, HEAD_LIMIT + BODY_LIMIT, 1024),
            handler,
            #[cfg(feature = "profile")]
            trace: Trace::default(),
        }
    }

    fn read(self, pool: Shared, scan: usize, parsed: Option<(usize, Head)>) -> Step {
        let handler = self.handler;
        #[cfg(feature = "profile")]
        let mut trace = self.trace;
        self.socket.receive(move |socket, result| match result {
            Ok(0) | Err(_) => Step::Complete,
            Ok(_) => {
                #[cfg(feature = "profile")]
                trace.received();
                Self {
                    socket,
                    handler,
                    #[cfg(feature = "profile")]
                    trace,
                }
                .frame(pool, scan, parsed)
            }
        })
    }

    fn frame(mut self, pool: Shared, scan: usize, parsed: Option<(usize, Head)>) -> Step {
        let mut decoder = Decoder { scan, parsed };
        let (total, head, query) = match decoder.parse(self.handler, self.socket.input()) {
            Ok(Some(request)) => request,
            Ok(None) => return self.read(pool, decoder.scan, decoder.parsed),
            Err(()) => return self.reply(pool, 400, None),
        };
        self.socket.consume(total);
        #[cfg(feature = "profile")]
        self.trace.submit(head.id);
        Pool::submit(
            pool,
            Job {
                client: self,
                head,
                query,
            },
        )
    }

    fn reply(mut self, pool: Shared, status: i32, row: Option<Row>) -> Step {
        let handler = self.handler;
        let size = handler.response(status, row.as_ref(), self.socket.output());
        #[cfg(feature = "profile")]
        let mut trace = self.trace;
        #[cfg(feature = "profile")]
        trace.mark(Stage::Http);
        // The load hint may decline the optimization, never grant it.
        let allow_local = !cfg!(runtime_r345b) || pool.borrow().bulk;
        let complete = move |socket, result: io::Result<usize>| {
            if result.is_err() || status == 400 {
                return Step::Complete;
            }
            #[cfg(feature = "profile")]
            trace.sent(&mut pool.borrow_mut().recorder);
            Self {
                socket,
                handler,
                #[cfg(feature = "profile")]
                trace,
            }
            .frame(pool, 0, None)
        };
        // The socket cannot gain buffered bytes during the exclusive send.
        // A successful fast completion spends its single credit on receive.
        let local = (cfg!(all(runtime_r2b, puro_local_handlers)) && handler.puro)
            || (cfg!(runtime_r3)
                && allow_local
                && handler.resume(self.socket.input().len(), status));
        let compact = cfg!(all(runtime_r4, puro_resume)) && handler.puro;
        match (local, compact) {
            (true, true) => self.socket.send_local_compact(size, complete),
            (true, false) => self.socket.send_local(size, complete),
            (false, true) => self.socket.send_compact(size, complete),
            (false, false) => self.socket.send(size, complete),
        }
    }
}

fn accept(listener: Fd, pool: Shared, handler: HandlerSet) -> Step {
    // A profile run drains the known clients and publishes after the last EOF.
    #[cfg(feature = "profile")]
    {
        let mut state = pool.borrow_mut();
        if state.recorder.remaining == 0 {
            return Step::Complete;
        }
        state.recorder.remaining -= 1;
    }
    IoRequest::accept(listener.clone(), move |result| {
        let socket = TcpStream::from(result.expect("native TCP accept"));
        socket.set_nodelay(true).expect("TCP_NODELAY");
        let client = Client::new(Arc::new(socket.into()), handler);
        let next = pool.clone();
        Step::Fork(
            Box::new(move || client.read(pool, 0, None)),
            Box::new(move || accept(listener, next, handler)),
        )
    })
}

fn run_server(
    initial: impl IntoIterator<Item = Phase>,
    driver: &mut IoDriver,
    handler: HandlerSet,
    pool: &Shared,
) -> io::Result<()> {
    run_scheduled_with_budget(initial, driver, schedule(handler), |budget| {
        if cfg!(runtime_r345b) {
            pool.borrow_mut().bulk = budget.prefer_local;
        }
    })
}

fn main() -> io::Result<()> {
    let mut args = env::args().skip(1);
    assert_eq!(args.next().as_deref(), Some("serve"));
    let size: usize = args.next().unwrap().parse().unwrap();
    assert!(size > 0);
    let handler = HandlerSet::new(&args.next().unwrap());
    let mut driver = planned_driver(IoDriver::from_environment(2048)?, handler);
    let url = CString::new(env::var("TODO_DATABASE_URL").unwrap())?;
    let mut idle = Vec::with_capacity(size);
    for _ in 0..size {
        let (session, socket) = Session::connect(&url)?;
        idle.push(Slot::Pg(session, Arc::new(socket)));
    }
    let pool = Rc::new(RefCell::new(Pool {
        idle,
        waiting: VecDeque::new(),
        bulk: false,
        #[cfg(feature = "profile")]
        recorder: Recorder::new(
            args.next().unwrap().parse().unwrap(),
            args.next().unwrap().parse().unwrap(),
        ),
    }));
    let listener = TcpListener::bind(("127.0.0.1", 0))?;
    println!("{}", listener.local_addr()?.port());
    io::stdout().flush()?;
    let listener = Arc::new(OwnedFd::from(listener));
    let owner = pool.clone();
    run_server(
        [Box::new(move || accept(listener, owner, handler)) as Phase],
        &mut driver,
        handler,
        &pool,
    )?;
    #[cfg(feature = "profile")]
    pool.borrow()
        .recorder
        .write(io::BufWriter::new(io::stdout().lock()))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use clust_runtime::io::Backend;
    use std::{io::Read, net::Shutdown, os::unix::net::UnixStream};

    fn frame(method: &str, id: usize, body: &str) -> String {
        format!(
            "{method} /todos/{id} HTTP/1.1\r\nHost: localhost\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        )
    }
    fn reply(status: &str, body: &str) -> String {
        format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",body.len())
    }

    #[test]
    fn default_and_reference_runtime_policies() {
        assert!(schedule(HandlerSet::new("native-coli")) == Schedule::Standard);
        let policy = schedule(HandlerSet::new("native-puro"));
        let combined = match option_env!("TODO_RUNTIME_STAGE") {
            None | Some("r345c") => true,
            Some("r2") => false,
            _ => return,
        };
        assert!(
            policy
                == if combined {
                    Schedule::AdaptiveIo
                } else {
                    Schedule::Standard
                }
        );
        assert_eq!(cfg!(runtime_r3), combined);
        assert_eq!(cfg!(runtime_r4), combined);
        assert_eq!(cfg!(runtime_r345b), combined);
    }

    #[cfg(any(runtime_r3, runtime_r4))]
    #[test]
    fn verify_resume_contract() {
        let handler = HandlerSet::new("native-puro");
        assert!(handler.resume(0, 200), "rebuild with the PURO resume pass");
        assert!(!handler.resume(1, 200));
        assert!(!handler.resume(0, 400));
        assert!(!HandlerSet::new("native-coli").resume(0, 200));
    }

    #[cfg(not(feature = "profile"))]
    #[test]
    fn send_completion_checks_the_proof_and_releases_the_lease_once() {
        use clust_runtime::continuation::{BufferCompletion, Transfer};
        for name in ["native-coli", "native-puro"] {
            for (status, success, bulk) in [
                (404, true, true),
                (404, true, false),
                (400, true, true),
                (404, false, true),
            ] {
                let handler = HandlerSet::new(name);
                let (_peer, socket) = UnixStream::pair().unwrap();
                let fd: Fd = Arc::new(socket.into());
                let lease = Arc::downgrade(&fd);
                let pool = Rc::new(RefCell::new(Pool {
                    idle: vec![],
                    waiting: VecDeque::new(),
                    bulk,
                }));
                let step = Client::new(fd, handler).reply(pool, status, None);
                let Step::Io(IoRequest::Buffer {
                    fd,
                    buffer,
                    range,
                    kind: Transfer::Send,
                    done,
                    ..
                }) = step
                else {
                    panic!("expected an owned send")
                };
                drop(fd);
                let result = if success {
                    Ok(range.len())
                } else {
                    Err(io::ErrorKind::BrokenPipe.into())
                };
                let step = done(BufferCompletion { buffer, result });
                let local = handler.puro
                    && (cfg!(all(runtime_r2b, puro_local_handlers))
                        || (cfg!(all(runtime_r3, puro_resume))
                            && (!cfg!(runtime_r345b) || bulk)
                            && status != 400));
                let next = match step {
                    Step::Ready(phase) if success && !local => phase.run(),
                    Step::Ready(_) => panic!("unexpected ready phase"),
                    step if local || !success => step,
                    _ => panic!("missing ready phase"),
                };
                if success && status != 400 {
                    assert!(matches!(
                        next,
                        Step::Io(IoRequest::Buffer {
                            kind: Transfer::Receive,
                            ..
                        })
                    ));
                } else {
                    assert!(matches!(next, Step::Complete));
                }
                drop(next);
                assert!(lease.upgrade().is_none());
            }
        }
    }

    #[cfg(not(feature = "profile"))]
    #[test]
    fn only_a_planned_local_reply_releases_the_slot_before_send() {
        for name in ["native-coli", "native-puro"] {
            let handler = HandlerSet::new(name);
            let store = Rc::new(RefCell::new(std::collections::HashMap::new()));
            let pool = Rc::new(RefCell::new(Pool {
                idle: vec![Slot::Test(store)],
                waiting: VecDeque::new(),
                bulk: false,
            }));
            let (_peer, socket) = UnixStream::pair().unwrap();
            let client = Client::new(Arc::new(socket.into()), handler);
            let job = Job {
                client,
                head: Head {
                    method: 1,
                    id: 1,
                    size: 0,
                },
                query: Query::Read,
            };
            let step = Pool::submit(pool.clone(), job);
            let immediate = name == "native-puro" && !cfg!(any(runtime_r0, runtime_r1));
            assert_eq!(pool.borrow().idle.len(), usize::from(immediate));
            let send = match step {
                Step::Ready(next) if !immediate => next.run(),
                step if immediate => step,
                _ => panic!("unexpected local reply boundary"),
            };
            assert!(matches!(send, Step::Io(IoRequest::Buffer { .. })));
            assert_eq!(pool.borrow().idle.len(), 1);
            assert!(pool.borrow().waiting.is_empty());
        }
    }

    #[test]
    fn native_pipelined_crud_drains_fifo_and_reuses_buffers() {
        pipelined_crud(64);
    }

    #[test]
    #[ignore = "requires over 2,048 open descriptors"]
    fn native_1024_socket_pairs() {
        pipelined_crud(1024);
    }

    #[cfg(not(feature = "profile"))]
    #[test]
    #[ignore = "requires inherited sockets from socket_bench.py"]
    fn socket_server() {
        let handler = HandlerSet::new(&env::var("TODO_PAIR_VARIANT").unwrap());
        #[cfg(any(trial_control, service_frames, service_records))]
        if handler.puro && crate::pairs::database().is_none() && streams::serve() {
            return;
        }
        let store = Rc::new(RefCell::new(std::collections::HashMap::new()));
        let idle = match crate::pairs::database() {
            Some((dsn, size)) => {
                let url = CString::new(dsn).unwrap();
                (0..size)
                    .map(|_| {
                        let (session, socket) = Session::connect(&url).unwrap();
                        Slot::Pg(session, Arc::new(socket))
                    })
                    .collect()
            }
            None => vec![Slot::Test(store.clone())],
        };
        let slots = idle.len();
        let pool = Rc::new(RefCell::new(Pool {
            idle,
            waiting: VecDeque::new(),
            bulk: false,
        }));
        let initial: Vec<Phase> = crate::pairs::streams()
            .into_iter()
            .map(|socket| {
                let client = Client::new(Arc::new(socket), handler);
                let owner = pool.clone();
                Box::new(move || client.read(owner, 0, None)) as Phase
            })
            .collect();
        let mut driver = planned_driver(IoDriver::from_environment(2048).unwrap(), handler);
        run_server(initial, &mut driver, handler, &pool).unwrap();
        assert!(store.borrow().is_empty());
        assert!(pool.borrow().waiting.is_empty());
        assert_eq!(pool.borrow().idle.len(), slots);
    }

    fn pipelined_crud(connections: usize) {
        for name in ["native-coli", "native-puro"] {
            let handler = HandlerSet::new(name);
            let store = Rc::new(RefCell::new(std::collections::HashMap::new()));
            let pool = Rc::new(RefCell::new(Pool {
                idle: vec![Slot::Test(store.clone())],
                waiting: VecDeque::new(),
                bulk: false,
                #[cfg(feature = "profile")]
                recorder: Recorder::default(),
            }));
            let mut initial: Vec<Phase> = vec![];
            let mut peers = vec![];
            for id in 1..=connections {
                let (mut client, server) = UnixStream::pair().unwrap();
                let req = frame("POST", id, r#"{"title":"Test \"A\" 🌍"}"#)
                    + &frame("GET", id, "")
                    + &frame("PATCH", id, r#"{"done":true}"#)
                    + &frame("PATCH", id, r#"{"title":"Updated\\\n"}"#)
                    + &frame("GET", id, "")
                    + &frame("DELETE", id, "")
                    + &frame("GET", id, "");
                let row = format!(r#"{{"id":{id},"title":"Test \"A\" 🌍","done":false}}"#);
                let changed = row.replace("false", "true");
                let updated = format!(r#"{{"id":{id},"title":"Updated\\\n","done":true}}"#);
                let expected = reply("201 Created", &row)
                    + &reply("200 OK", &row)
                    + &reply("200 OK", &changed)
                    + &reply("200 OK", &updated)
                    + &reply("200 OK", &updated)
                    + &reply("200 OK", "null")
                    + &reply("404 Not Found", r#"{"error":true}"#);
                client.write_all(req.as_bytes()).unwrap();
                client.shutdown(Shutdown::Write).unwrap();
                peers.push((client, expected));
                let connection = Client::new(Arc::new(server.into()), handler);
                let owner = pool.clone();
                initial.push(Box::new(move || connection.read(owner, 0, None)));
            }
            let mut driver = planned_driver(IoDriver::new(Backend::Auto, 256).unwrap(), handler);
            run_server(initial, &mut driver, handler, &pool).unwrap();
            assert!(store.borrow().is_empty());
            assert!(pool.borrow().waiting.is_empty());
            assert_eq!(pool.borrow().idle.len(), 1);
            #[cfg(feature = "profile")]
            pool.borrow().recorder.verify(
                connections,
                handler.puro && cfg!(all(puro_local_handlers, not(any(runtime_r0, runtime_r1)))),
            );
            for (mut peer, expected) in peers {
                let mut got = String::new();
                peer.read_to_string(&mut got).unwrap();
                assert_eq!(got, expected);
            }
        }
    }

    #[test]
    fn split_header_delimiter_and_body_resume_without_reparsing() {
        for name in ["native-coli", "native-puro"] {
            let handler = HandlerSet::new(name);
            let store = Rc::new(RefCell::new(std::collections::HashMap::new()));
            let pool = Rc::new(RefCell::new(Pool {
                idle: vec![Slot::Test(store.clone())],
                waiting: VecDeque::new(),
                bulk: false,
                #[cfg(feature = "profile")]
                recorder: Recorder::default(),
            }));
            let (mut client, server) = UnixStream::pair().unwrap();
            let req = frame("POST", 17, r#"{"title":"fragment"}"#);
            let end = req.find("\r\n\r\n").unwrap() + 4;
            let connection = Client::new(Arc::new(server.into()), handler);
            let mut step = connection.read(pool, 0, None);
            // Complete each receive with an exact fragment before submitting
            // the next read. This makes splitting independent of packet timing.
            let mut front = 0;
            for back in [end - 3, end - 2, end - 1, end + 1, req.len()] {
                let Step::Io(IoRequest::Buffer {
                    mut buffer,
                    range,
                    kind: clust_runtime::continuation::Transfer::Receive,
                    done,
                    ..
                }) = step
                else {
                    panic!("expected receive");
                };
                assert_eq!(front, range.start);
                buffer[front..back].copy_from_slice(&req.as_bytes()[front..back]);
                step = done(clust_runtime::continuation::BufferCompletion {
                    result: Ok(back - front),
                    buffer,
                });
                front = back;
            }
            client.shutdown(Shutdown::Write).unwrap();
            planned_driver(IoDriver::new(Backend::Auto, 8).unwrap(), handler)
                .run([Box::new(move || step) as Phase])
                .unwrap();
            let mut got = String::new();
            client.read_to_string(&mut got).unwrap();
            assert_eq!(
                got,
                reply(
                    "201 Created",
                    r#"{"id":17,"title":"fragment","done":false}"#
                )
            );
            assert_eq!(store.borrow().len(), 1);
        }
    }

    #[test]
    fn native_rejects_ambiguous_frames_and_invalid_data() {
        for name in ["native-coli", "native-puro"] {
            let handler = HandlerSet::new(name);
            for field in [
                "Content-Length: 1025",
                "Content-Length: 0\r\nContent-Length: 0",
                "Transfer-Encoding: chunked",
            ] {
                let raw = format!("GET /todos/1 HTTP/1.1\r\nHost: localhost\r\n{field}\r\n\r\n");
                assert!(handler.head(raw.as_bytes()).is_none());
            }
            assert!(handler.head(frame("GET", 0, "").as_bytes()).is_none());
            assert!(handler.query(2, br#"{"done":true}"#).is_none());
            assert!(handler.query(3, br#"{"title":"\q"}"#).is_none());
        }
    }
}
