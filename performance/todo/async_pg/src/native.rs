//! Single-owner Clust server. Every suspended operation owns its state.
#[path = "native/http.rs"]
mod http;
#[cfg(all(test, not(feature = "profile")))]
mod pairs;
mod pg;
#[cfg(feature = "profile")]
#[path = "native/profile.rs"]
mod profile;
use clust_runtime::{
    continuation::{Fd, IoRequest, Phase, Readiness, Step},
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
                let row = match &self.query {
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
                };
                drop(rows);
                let reply = Reply {
                    client: self.client,
                    method: self.head.method,
                };
                Step::Ready(Box::new(move || reply.finish(pool, slot, row)))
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
        let bytes = self.socket.input();
        let (end, head) = match parsed {
            Some(part) => part,
            None => {
                let limit = bytes.len().min(HEAD_LIMIT);
                let Some(i) = bytes[scan..limit].windows(4).position(|w| w == b"\r\n\r\n") else {
                    if limit == HEAD_LIMIT {
                        return self.reply(pool, 400, None);
                    }
                    // A header terminator can straddle two receive completions.
                    return self.read(pool, limit.saturating_sub(3), None);
                };
                let end = scan + i + 4;
                let Some(head) = self.handler.head(&bytes[..end]) else {
                    return self.reply(pool, 400, None);
                };
                (end, head)
            }
        };
        let total = end + head.size;
        if bytes.len() < total {
            return self.read(pool, 0, Some((end, head)));
        }
        let Some(query) = self.handler.query(head.method, &bytes[end..total]) else {
            return self.reply(pool, 400, None);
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
        self.socket.send(size, move |socket, result| {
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
        })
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

fn main() -> io::Result<()> {
    let mut args = env::args().skip(1);
    assert_eq!(args.next().as_deref(), Some("serve"));
    let size: usize = args.next().unwrap().parse().unwrap();
    assert!(size > 0);
    let handler = HandlerSet::new(&args.next().unwrap());
    let mut driver = IoDriver::from_environment(2048)?;
    let url = CString::new(env::var("TODO_DATABASE_URL").unwrap())?;
    let mut idle = Vec::with_capacity(size);
    for _ in 0..size {
        let (session, socket) = Session::connect(&url)?;
        idle.push(Slot::Pg(session, Arc::new(socket)));
    }
    let pool = Rc::new(RefCell::new(Pool {
        idle,
        waiting: VecDeque::new(),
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
    #[cfg(feature = "profile")]
    let report = pool.clone();
    driver.run([Box::new(move || accept(listener, pool, handler)) as Phase])?;
    #[cfg(feature = "profile")]
    report
        .borrow()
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
        let store = Rc::new(RefCell::new(std::collections::HashMap::new()));
        let pool = Rc::new(RefCell::new(Pool {
            idle: vec![Slot::Test(store.clone())],
            waiting: VecDeque::new(),
        }));
        let initial: Vec<Phase> = crate::pairs::streams()
            .into_iter()
            .map(|socket| {
                let client = Client::new(Arc::new(socket.into()), handler);
                let owner = pool.clone();
                Box::new(move || client.read(owner, 0, None)) as Phase
            })
            .collect();
        IoDriver::new(Backend::Kqueue, 2048)
            .unwrap()
            .run(initial)
            .unwrap();
        assert!(store.borrow().is_empty());
        assert!(pool.borrow().waiting.is_empty());
        assert_eq!(pool.borrow().idle.len(), 1);
    }

    fn pipelined_crud(connections: usize) {
        for name in ["native-coli", "native-puro"] {
            let handler = HandlerSet::new(name);
            let store = Rc::new(RefCell::new(std::collections::HashMap::new()));
            let pool = Rc::new(RefCell::new(Pool {
                idle: vec![Slot::Test(store.clone())],
                waiting: VecDeque::new(),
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
            IoDriver::new(Backend::Kqueue, 256)
                .unwrap()
                .run(initial)
                .unwrap();
            assert!(store.borrow().is_empty());
            assert!(pool.borrow().waiting.is_empty());
            assert_eq!(pool.borrow().idle.len(), 1);
            #[cfg(feature = "profile")]
            pool.borrow().recorder.verify(connections);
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
            IoDriver::new(Backend::Kqueue, 8)
                .unwrap()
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
