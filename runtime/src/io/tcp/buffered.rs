//! One operation per stream. The driver owns the active buffer until the
//! callback returns it. Neither the parser nor the writer holds a suspended loan.
use crate::continuation::{Fd, IoRequest, Step, Transfer};
use std::io;

pub struct BufferedSocket {
    fd: Fd,
    input: Box<[u8]>,
    used: usize,
    output: Box<[u8]>,
}

impl BufferedSocket {
    pub fn new(fd: Fd, input_limit: usize, output_limit: usize) -> Self {
        Self {
            fd,
            input: vec![0; input_limit].into_boxed_slice(),
            used: 0,
            output: vec![0; output_limit].into_boxed_slice(),
        }
    }

    pub fn input(&self) -> &[u8] {
        &self.input[..self.used]
    }

    pub fn output(&mut self) -> &mut [u8] {
        &mut self.output
    }

    /// Retain the next pipelined frame, if any.
    pub fn consume(&mut self, count: usize) {
        assert!(count <= self.used);
        self.input.copy_within(count..self.used, 0);
        self.used -= count;
    }

    /// Append to the initialized prefix. A zero-byte completion means EOF.
    pub fn receive(mut self, done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static) -> Step {
        let end = self.input.len();
        if self.used == end {
            return Step::Ready(Box::new(move || {
                done(self, Err(io::Error::other("input buffer full")))
            }));
        }
        let input = std::mem::take(&mut self.input);
        IoRequest::buffer(
            self.fd.clone(),
            input,
            self.used..end,
            Transfer::Receive,
            move |c| {
                self.input = c.buffer;
                if let Ok(count) = c.result {
                    self.used += count;
                }
                done(self, c.result)
            },
        )
    }

    /// Send only the filled prefix, reusing the full allocation on completion.
    pub fn send(
        self,
        count: usize,
        done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static,
    ) -> Step {
        self.send_impl::<false, false>(count, done)
    }

    /// Continue on the owner's existing completion phase after the final
    /// nonempty write. Use only for a bounded continuation with no observable
    /// queue boundary. Pending writes and empty sends keep their wait points.
    pub fn send_local(
        self,
        count: usize,
        done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static,
    ) -> Step {
        self.send_impl::<true, false>(count, done)
    }

    /// Store the owner and continuation in the transfer frame itself. This
    /// keeps the regular ready boundary, including after a short final write.
    pub fn send_compact(
        self,
        count: usize,
        done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static,
    ) -> Step {
        self.send_impl::<false, true>(count, done)
    }

    /// Store the callback in the transfer frame and apply the same bounded
    /// completion contract as `send_local`. Empty sends retain the FIFO edge.
    pub fn send_local_compact(
        self,
        count: usize,
        done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static,
    ) -> Step {
        self.send_impl::<true, true>(count, done)
    }

    fn send_impl<const LOCAL: bool, const COMPACT: bool>(
        mut self,
        count: usize,
        done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static,
    ) -> Step {
        assert!(count <= self.output.len());
        let output = std::mem::take(&mut self.output);
        let fd = self.fd.clone();
        let finish = move |c: crate::continuation::BufferCompletion| {
            self.output = c.buffer;
            done(self, c.result)
        };
        if COMPACT {
            super::all::<LOCAL>(fd, output, 0, count, Transfer::Send, finish)
        } else {
            let boxed: Box<dyn FnOnce(crate::continuation::BufferCompletion) -> Step> =
                Box::new(finish);
            super::all::<LOCAL>(fd, output, 0, count, Transfer::Send, boxed)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::continuation::BufferCompletion;
    use std::{os::unix::net::UnixStream, sync::Arc};

    fn socket() -> BufferedSocket {
        let (socket, _peer) = UnixStream::pair().unwrap();
        let mut stream = BufferedSocket::new(Arc::new(socket.into()), 4, 4);
        stream.output().copy_from_slice(b"abcd");
        stream
    }

    fn complete(step: Step, expected: std::ops::Range<usize>, result: io::Result<usize>) -> Step {
        let Step::Io(IoRequest::Buffer {
            range,
            buffer,
            done,
            ..
        }) = step
        else {
            panic!("expected an outstanding write");
        };
        assert_eq!(range, expected);
        done(BufferCompletion { buffer, result })
    }

    #[test]
    fn local_send_resumes_once_after_the_last_partial_write() {
        for compact in [false, true] {
            let done = |mut socket: BufferedSocket, result: io::Result<usize>| {
                assert_eq!(result.unwrap(), 4);
                assert_eq!(socket.output(), b"abcd");
                Step::Complete
            };
            let step = if compact {
                socket().send_local_compact(4, done)
            } else {
                socket().send_local(4, done)
            };
            let step = complete(step, 0..4, Ok(1));
            let step = complete(step, 1..4, Err(io::ErrorKind::Interrupted.into()));
            assert!(matches!(complete(step, 1..4, Ok(3)), Step::Complete));
        }
    }

    #[test]
    fn ordinary_and_empty_sends_preserve_queue_boundaries() {
        let ordinary = socket().send(4, |_, _| Step::Complete);
        let empty = socket().send_local(0, |_, _| Step::Complete);
        let compact = socket().send_local_compact(0, |_, _| Step::Complete);
        for step in [empty, compact, complete(ordinary, 0..4, Ok(4))] {
            let Step::Ready(phase) = step else {
                panic!("expected a queued callback");
            };
            assert!(matches!(phase.run(), Step::Complete));
        }
    }

    #[test]
    fn compact_send_returns_the_same_buffer_after_failure_or_cancellation() {
        for cancel in [false, true] {
            let mut socket = socket();
            let original = socket.output().as_ptr();
            let step = socket.send_compact(4, move |mut socket, result| {
                let error = result.unwrap_err();
                if cancel {
                    assert_eq!(
                        error.raw_os_error(),
                        Some(rustix::io::Errno::CANCELED.raw_os_error())
                    );
                } else {
                    assert_eq!(error.kind(), io::ErrorKind::WriteZero);
                }
                assert_eq!(socket.output().as_ptr(), original);
                assert_eq!(socket.output(), b"abcd");
                Step::Complete
            });
            let rest = complete(step, 0..4, Ok(2));
            let rest = complete(rest, 2..4, Err(io::ErrorKind::Interrupted.into()));
            if cancel {
                use crate::continuation::{CancelToken, Driver};
                use crate::io::{Backend, IoDriver};
                let token = CancelToken::default();
                token.cancel();
                let Step::Io(request) = rest.with_cancel(token) else {
                    panic!("missing pending write")
                };
                let mut ready = std::collections::VecDeque::new();
                let mut driver = IoDriver::new(Backend::Poll, 8).unwrap();
                driver.enqueue(request, &mut ready);
                assert!(matches!(ready.pop_front().unwrap().run(), Step::Complete));
                assert!(ready.is_empty() && !driver.pending());
            } else {
                assert!(matches!(complete(rest, 2..4, Ok(0)), Step::Complete));
            }
        }
    }

    #[test]
    fn local_send_keeps_failed_transfer_ownership() {
        let step = socket().send_local(4, |mut socket, result| {
            assert_eq!(result.unwrap_err().kind(), io::ErrorKind::WriteZero);
            assert_eq!(socket.output(), b"abcd");
            Step::Complete
        });
        assert!(matches!(complete(step, 0..4, Ok(0)), Step::Complete));
    }
}
