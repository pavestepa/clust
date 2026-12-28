// The binary control has no dependency on the HTTP parser, JSON or store.
use super::*;
#[cfg(trial_r12)]
#[path = "../../../../specializations/index.rs"]
mod index;

#[cfg(any(trial_control, service_records))]
const MARKER: [u8; 4] = [255, 254, 253, 252];

#[cfg(not(any(trial_r8, service_frames, service_records)))]
fn record(mut socket: BufferedSocket, bulk: Rc<std::cell::Cell<bool>>) -> Step {
    let Some(end) = delimiter(socket.input(), MARKER) else {
        return socket.receive(move |socket, result| match result {
            Ok(0) => Step::Complete,
            Ok(_) => record(socket, bulk),
            Err(error) => panic!("record read: {error}"),
        });
    };
    let value = http::checksum(
        &socket.input()[..end],
        socket.input().len() > end + MARKER.len(),
    );
    socket.consume(end + 4);
    socket.output()[..8].copy_from_slice(&value.to_le_bytes());
    let local = bulk.get() && socket.input().is_empty();
    let done = move |socket, result: io::Result<usize>| {
        assert_eq!(result.unwrap(), 8);
        record(socket, bulk)
    };
    if local {
        socket.send_local_compact(8, done)
    } else {
        socket.send_compact(8, done)
    }
}

#[cfg(not(any(trial_r8, service_frames, service_records)))]
pub(super) fn serve() -> bool {
    if env::var_os("TODO_PAIR_RECORDS").is_none() {
        return false;
    }
    let mut driver = IoDriver::from_environment(2048).unwrap();
    driver.reuse_stream_setup();
    #[cfg(trial_r11general)]
    driver.reuse_send_setup();
    let bulk = Rc::new(std::cell::Cell::new(false));
    let initial = crate::pairs::streams().into_iter().map(|fd| {
        let bulk = bulk.clone();
        let socket = BufferedSocket::new(Arc::new(fd), 1024, 8);
        Box::new(move || record(socket, bulk)) as Phase
    });
    run_scheduled_with_budget(initial, &mut driver, Schedule::AdaptiveIo, |b| {
        bulk.set(b.prefer_local)
    })
    .unwrap();
    true
}

#[cfg(any(trial_control, service_records))]
#[test]
fn weighted_record_matches_the_reference() {
    for n in [0, 1, 16, 31, 127, 511] {
        let bytes: Vec<_> = (0..n).map(|i| (i * 13 + 42) as u8).collect();
        assert_eq!(
            http::checksum(&bytes, false),
            bytes
                .iter()
                .enumerate()
                .map(|(i, b)| (i as u64 + 1) * u64::from(*b))
                .sum::<u64>()
        );
    }
}

#[cfg(any(trial_r8, service_frames, service_records))]
mod typed {
    use super::*;
    use clust_runtime::io::{
        readiness::framed::{Action, Config, Owner, Service},
        Backend,
    };

    #[cfg(any(trial_control, service_records))]
    struct Records;

    #[cfg(any(trial_control, service_records))]
    impl Service for Records {
        type State = ();
        fn handle(&mut self, _: &mut (), input: &[u8], output: &mut [u8]) -> Action {
            let Some(end) = delimiter(input, MARKER) else {
                return Action::More;
            };
            output[..8].copy_from_slice(
                &http::checksum(&input[..end], input.len() > end + MARKER.len()).to_le_bytes(),
            );
            Action::Reply {
                consumed: end + 4,
                written: 8,
                close: false,
            }
        }
    }

    struct Todo {
        handler: HandlerSet,
        offset: usize,
        #[cfg(not(any(trial_r12, service_points)))]
        rows: std::collections::HashMap<i32, Row>,
        #[cfg(trial_r12)]
        rows: index::Index<Row>,
        #[cfg(service_points)]
        rows: clust_service::PointTable<Row>,
    }

    impl Todo {
        fn respond(&mut self, status: i32, output: &mut [u8]) -> usize {
            #[cfg(service_buffers)]
            {
                let (offset, written) = self.handler.frame_response(status, None, output);
                self.offset = offset;
                written
            }
            #[cfg(not(service_buffers))]
            self.handler.response(status, None, output)
        }

        #[cfg(not(any(trial_r12, service_points)))]
        fn process(&mut self, head: Head, query: Query, output: &mut [u8]) -> usize {
            let row = apply(&mut self.rows, head.id, &query);
            let status = if row.is_none() {
                404
            } else if head.method == 2 {
                201
            } else {
                200
            };
            let body = if head.method == 4 { None } else { row.as_ref() };
            self.handler.response(status, body, output)
        }

        // The response is fully encoded before the next request can mutate
        // the store. A suspended write retains only the encoded bytes.
        #[cfg(any(trial_r12, service_points))]
        fn process(&mut self, head: Head, query: Query, output: &mut [u8]) -> usize {
            let id = head.id;
            let row = match query {
                Query::Delete => {
                    let found = self.rows.remove(id).is_some();
                    return self.respond(if found { 200 } else { 404 }, output);
                }
                Query::Insert(title) => {
                    assert!(self
                        .rows
                        .insert(
                            id,
                            Row {
                                id,
                                title,
                                done: false
                            }
                        )
                        .is_none());
                    self.rows.get_mut(id)
                }
                Query::Title(title) => {
                    let mut row = self.rows.get_mut(id);
                    // Preserve the ordinary adapter's absent-update fault.
                    #[cfg(service_points)]
                    assert!(row.is_some());
                    if let Some(found) = &mut row {
                        found.title = title;
                    }
                    row
                }
                Query::Done(done) => {
                    let mut row = self.rows.get_mut(id);
                    // Preserve the ordinary adapter's absent-update fault.
                    #[cfg(service_points)]
                    assert!(row.is_some());
                    if let Some(found) = &mut row {
                        found.done = done;
                    }
                    row
                }
                Query::Read => self.rows.get_mut(id),
            };
            let status = if row.is_none() {
                404
            } else if head.method == 2 {
                201
            } else {
                200
            };
            #[cfg(service_buffers)]
            {
                let (offset, written) = self.handler.frame_response(status, row.as_deref(), output);
                self.offset = offset;
                written
            }
            #[cfg(not(service_buffers))]
            self.handler.response(status, row.as_deref(), output)
        }
    }

    #[cfg(any(trial_r12, service_points))]
    #[test]
    fn sparse_and_dense_replies_match_the_original_store() {
        let handler = HandlerSet::framed();
        let mut todo = Todo {
            handler,
            offset: 0,
            rows: Default::default(),
        };
        let mut reference = Default::default();
        for id in [63, 64, 999_999_999] {
            for (method, query) in [
                (2, Query::Insert("test".into())),
                (3, Query::Title("line\\end\n".into())),
                (3, Query::Done(true)),
                (1, Query::Read),
                (4, Query::Delete),
                (4, Query::Delete),
                (1, Query::Read),
            ] {
                let row = apply(&mut reference, id, &query);
                let mut expected = [0; 1024];
                let mut actual = [0; 1024];
                let status = if row.is_none() {
                    404
                } else if method == 2 {
                    201
                } else {
                    200
                };
                let n = handler.response(
                    status,
                    if method == 4 { None } else { row.as_ref() },
                    &mut expected,
                );
                let m = todo.process(
                    Head {
                        id,
                        method,
                        size: 0,
                    },
                    query,
                    &mut actual,
                );
                assert_eq!(&expected[..n], &actual[todo.offset..todo.offset + m]);
            }
        }
        assert!(todo.rows.is_empty());
    }

    impl Service for Todo {
        type State = Decoder;

        fn reply_offset(&self) -> usize {
            self.offset
        }

        fn handle(&mut self, state: &mut Decoder, input: &[u8], output: &mut [u8]) -> Action {
            let (consumed, head, query) = match state.parse(self.handler, input) {
                Ok(Some(request)) => request,
                Ok(None) => return Action::More,
                Err(()) => {
                    return Action::Reply {
                        consumed: 0,
                        written: self.respond(400, output),
                        close: true,
                    }
                }
            };
            let written = self.process(head, query, output);
            Action::Reply {
                consumed,
                written,
                close: false,
            }
        }
    }

    fn drive<const IN: usize, const OUT: usize>(
        backend: Backend,
        fds: Vec<OwnedFd>,
        service: &mut impl Service,
    ) {
        let config = Config {
            backend,
            indexed: cfg!(any(
                trial_r11,
                trial_r11index,
                service_frames,
                service_records
            )),
            prepare_send: cfg!(any(
                trial_r11,
                trial_r11send,
                service_frames,
                service_records
            )),
        };
        #[cfg(trial_r10)]
        let owner = Owner::<_, [u8; IN], [u8; OUT]>::packed(config, fds);
        #[cfg(not(trial_r10))]
        let owner = Owner::new(config, fds, IN, OUT);
        owner
            .unwrap()
            .fuse(cfg!(any(trial_r9, service_frames, service_records)))
            .run(service)
            .unwrap();
    }

    #[cfg(all(feature = "record-probe", record_buffers))]
    mod probe {
        include!("record_probe.rs");
    }

    pub(super) fn run(fds: Vec<OwnedFd>, binary: bool) {
        let backend = IoDriver::from_environment(2048).unwrap().backend();
        assert_ne!(backend, Backend::Auto);
        if binary {
            #[cfg(all(feature = "record-probe", record_buffers))]
            if let Ok(mode) = env::var("TODO_RECORD_PROBE") {
                return probe::run(backend, fds, &mode);
            }
            #[cfg(any(trial_control, service_records))]
            drive::<1024, 8>(backend, fds, &mut Records);
        } else {
            let mut store = Todo {
                handler: HandlerSet::framed(),
                offset: 0,
                rows: Default::default(),
            };
            drive::<{ HEAD_LIMIT + BODY_LIMIT }, 1024>(backend, fds, &mut store);
            assert!(store.rows.is_empty());
        }
    }

    #[test]
    fn typed_pipeline_and_bad_suffix() {
        use std::{
            io::{Read, Write},
            net::Shutdown,
            os::unix::net::UnixStream,
        };
        let (mut client, server) = UnixStream::pair().unwrap();
        let request = b"GET /todos/42 HTTP/1.1\r\nHost: localhost\r\n\r\n";
        for _ in 0..3 {
            client.write_all(request).unwrap();
        }
        client.write_all(b"BAD\r\n\r\n").unwrap();
        client.shutdown(Shutdown::Write).unwrap();
        run(vec![server.into()], false);
        let mut bytes = String::new();
        client.read_to_string(&mut bytes).unwrap();
        assert_eq!(bytes.matches("404 Not Found").count(), 3);
        assert!(bytes.contains("400 Bad Request"));
    }
}

#[cfg(any(trial_r8, service_frames, service_records))]
pub(super) fn serve() -> bool {
    let records = env::var_os("TODO_PAIR_RECORDS").is_some();
    if records && !cfg!(any(trial_r8, service_records)) {
        panic!("binary record service is unavailable");
    }
    if !records && !cfg!(any(trial_r8, service_frames)) {
        return false;
    }
    typed::run(crate::pairs::streams(), records);
    true
}
