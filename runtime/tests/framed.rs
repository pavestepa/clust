#![cfg(any(target_os = "linux", target_os = "macos"))]
use clust_runtime::io::{
    readiness::framed::{Action, Config, Owner, Service},
    Backend,
};
use std::{
    io::{Read, Write},
    net::Shutdown,
    os::unix::net::UnixStream,
    time::Duration,
};

fn backends() -> impl Iterator<Item = Config> {
    [
        Backend::Poll,
        #[cfg(target_os = "macos")]
        Backend::Kqueue,
        #[cfg(target_os = "linux")]
        Backend::Epoll,
    ]
    .into_iter()
    .flat_map(|backend| {
        [false, true].map(|indexed| Config {
            backend,
            indexed,
            prepare_send: indexed,
        })
    })
}

struct Lines(usize);

impl Service for Lines {
    type State = usize;
    fn handle(&mut self, seen: &mut usize, input: &[u8], output: &mut [u8]) -> Action {
        let Some(end) = input.iter().position(|&b| b == b'\n') else {
            return Action::More;
        };
        *seen += 1;
        output[..self.0].fill(input[0]);
        output[self.0 - 1] = *seen as u8;
        Action::Reply {
            consumed: end + 1,
            written: self.0,
            close: input[0] == b'!',
        }
    }
}

#[test]
fn split_prefix_pipeline_fairness_and_close() {
    for backend in backends() {
        let (mut a, x) = UnixStream::pair().unwrap();
        let (mut b, y) = UnixStream::pair().unwrap();
        let mut owner = Owner::new(backend, vec![x.into(), y.into()], 64, 2).unwrap();
        let mut lines = Lines(2);
        a.write_all(b"first").unwrap();
        for _ in 0..3 {
            owner.turn(&mut lines, Some(Duration::ZERO)).unwrap();
        }
        a.write_all(b"\nsecond\n!\nextra\n").unwrap();
        b.write_all(b"third\n").unwrap();
        b.shutdown(Shutdown::Write).unwrap();
        owner.run(&mut lines).unwrap();
        let mut result = vec![];
        a.read_to_end(&mut result).unwrap();
        assert_eq!(result, b"f\x01s\x02!\x03");
        result.clear();
        b.read_to_end(&mut result).unwrap();
        assert_eq!(result, b"t\x01");
    }
}

const LARGE_REPLY: usize = 256 * 1024;

#[test]
fn blocked_writer_keeps_its_cursor_and_other_streams_progress() {
    check_blocked_writer(Lines(LARGE_REPLY), 0);
}

#[test]
fn a_blocked_send_keeps_its_range_when_another_reply_changes_the_offset() {
    struct Padded(usize);
    impl Service for Padded {
        type State = usize;
        fn reply_offset(&self) -> usize {
            self.0
        }
        fn handle(&mut self, seen: &mut usize, input: &[u8], output: &mut [u8]) -> Action {
            self.0 = input.first().map_or(0, |byte| usize::from(*byte % 31));
            output.fill(0xcc);
            Lines(LARGE_REPLY).handle(seen, input, &mut output[self.0..])
        }
    }
    check_blocked_writer(Padded(0), 32);
}

fn check_blocked_writer(mut lines: impl Service<State = usize>, padding: usize) {
    for (backend, fuse) in backends().flat_map(|b| [(b, false), (b, true)]) {
        let (mut a, x) = UnixStream::pair().unwrap();
        let (mut b, y) = UnixStream::pair().unwrap();
        rustix::net::sockopt::set_socket_send_buffer_size(&x, 4096).unwrap();
        let n = LARGE_REPLY;
        let mut owner = Owner::new(backend, vec![x.into(), y.into()], 64, n + padding)
            .unwrap()
            .fuse(fuse);
        a.write_all(b"A\nB\n").unwrap();
        b.write_all(b"Z\n").unwrap();
        a.shutdown(Shutdown::Write).unwrap();
        b.shutdown(Shutdown::Write).unwrap();
        for _ in 0..16 {
            owner
                .turn(&mut lines, Some(Duration::from_millis(1)))
                .unwrap();
        }
        b.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        let mut first = [0];
        b.read_exact(&mut first).unwrap();
        assert_eq!(first, *b"Z");
        let drain = std::thread::spawn(move || {
            let mut a_reply = vec![];
            let mut b_reply = vec![first[0]];
            a.read_to_end(&mut a_reply).unwrap();
            b.read_to_end(&mut b_reply).unwrap();
            assert_eq!(a_reply.len(), 2 * n);
            assert_eq!(b_reply.len(), n);
            for (bytes, letter, index) in [
                (&a_reply[..n], b'A', 1),
                (&a_reply[n..], b'B', 2),
                (&b_reply[..], b'Z', 1),
            ] {
                assert!(bytes[..n - 1].iter().all(|&b| b == letter));
                assert_eq!(bytes[n - 1], index);
            }
        });
        owner.run(&mut lines).unwrap();
        drain.join().unwrap();
    }
}

#[test]
fn retire_waiting_and_ready_slots_once() {
    for backend in backends() {
        let (mut a, x) = UnixStream::pair().unwrap();
        let (_b, y) = UnixStream::pair().unwrap();
        let mut owner = Owner::new(backend, vec![x.into(), y.into()], 8, 2).unwrap();
        let mut lines = Lines(2);
        owner.cancel(1).unwrap();
        owner.cancel(1).unwrap();
        a.write_all(b"x\n").unwrap();
        owner
            .turn(&mut lines, Some(Duration::from_millis(5)))
            .unwrap();
        owner.cancel(0).unwrap();
        assert!(!owner.turn(&mut lines, None).unwrap());
    }
}

#[test]
fn fused_turn_stops_after_one_reply_per_stream() {
    for backend in backends() {
        let (mut a, x) = UnixStream::pair().unwrap();
        let (mut b, y) = UnixStream::pair().unwrap();
        let mut owner = Owner::<_, [u8; 64], [u8; 2]>::packed(backend, vec![x.into(), y.into()])
            .unwrap()
            .fuse(true);
        a.write_all(b"a\nb\nc\n").unwrap();
        b.write_all(b"x\n").unwrap();
        let mut lines = Lines(2);
        owner
            .turn(&mut lines, Some(Duration::from_secs(1)))
            .unwrap();
        for (mut stream, expected) in [(a, b'a'), (b, b'x')] {
            stream.set_nonblocking(true).unwrap();
            let mut data = [0; 8];
            assert_eq!(stream.read(&mut data).unwrap(), 2);
            assert_eq!(&data[..2], &[expected, 1]);
        }
        owner.cancel(0).unwrap();
        owner.cancel(1).unwrap();
        assert!(!owner.turn(&mut lines, None).unwrap());
    }
}

#[test]
fn cancel_a_blocked_send_then_finish_the_other_stream() {
    for config in backends() {
        let (mut a, x) = UnixStream::pair().unwrap();
        let (mut b, y) = UnixStream::pair().unwrap();
        rustix::net::sockopt::set_socket_send_buffer_size(&x, 4096).unwrap();
        let mut owner = Owner::new(config, vec![x.into(), y.into()], 64, 256 * 1024)
            .unwrap()
            .fuse(true);
        let mut service = Lines(256 * 1024);
        a.write_all(b"a\n").unwrap();
        for _ in 0..8 {
            assert!(owner
                .turn(&mut service, Some(Duration::from_millis(1)))
                .unwrap());
        }
        owner.cancel(0).unwrap();
        owner.cancel(0).unwrap();
        let mut partial = Vec::new();
        a.read_to_end(&mut partial).unwrap();
        assert!(!partial.is_empty() && partial.len() < service.0);
        service.0 = 2;
        b.write_all(b"!\n").unwrap();
        owner.run(&mut service).unwrap();
        let mut result = Vec::new();
        b.read_to_end(&mut result).unwrap();
        assert_eq!(result, b"!\x01");
    }
}

#[test]
fn reject_invalid_handler_lengths_before_sending() {
    struct Bad(usize, usize);
    impl Service for Bad {
        type State = ();
        fn handle(&mut self, _: &mut (), _: &[u8], _: &mut [u8]) -> Action {
            Action::Reply {
                consumed: self.0,
                written: self.1,
                close: false,
            }
        }
    }
    for config in backends() {
        for (consumed, written) in [(0, 1), (2, 1), (1, 0), (1, 3)] {
            let (mut a, x) = UnixStream::pair().unwrap();
            let owner = Owner::new(config, vec![x.into()], 8, 2).unwrap().fuse(true);
            a.write_all(b"x").unwrap();
            let error = owner.run(&mut Bad(consumed, written)).unwrap_err();
            assert_eq!(error.kind(), std::io::ErrorKind::InvalidData);
            assert_eq!(a.read(&mut [0]).unwrap(), 0);
        }
    }
}

#[test]
fn ready_reply_uses_only_the_committed_range() {
    struct Offset(usize);
    impl Service for Offset {
        type State = ();
        fn reply_offset(&self) -> usize {
            self.0
        }
        fn handle(&mut self, _: &mut (), _: &[u8], output: &mut [u8]) -> Action {
            output.copy_from_slice(b"xxabc!!");
            Action::Reply {
                consumed: 1,
                written: 3,
                close: true,
            }
        }
    }

    for config in backends() {
        for offset in [2, 5, usize::MAX] {
            let (mut client, socket) = UnixStream::pair().unwrap();
            let owner = Owner::new(config, vec![socket.into()], 8, 7)
                .unwrap()
                .fuse(true);
            client.write_all(b"x").unwrap();
            let result = owner.run(&mut Offset(offset));
            let mut answer = Vec::new();
            client.read_to_end(&mut answer).unwrap();
            if offset == 2 {
                result.unwrap();
                assert_eq!(answer, b"abc");
            } else {
                assert_eq!(result.unwrap_err().kind(), std::io::ErrorKind::InvalidData);
                assert!(answer.is_empty());
            }
        }
    }
}
