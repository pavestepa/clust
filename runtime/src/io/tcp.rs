//! Backend-independent TCP combinators. Partial completions advance the range exactly
//! once, without exposing the buffer while it is in a kernel request.
use crate::continuation::{BufferCompletion, Fd, IoRequest, Step, Transfer};
use std::io;

type Done = Box<dyn FnOnce(BufferCompletion) -> Step>;

pub fn receive_exact(
    fd: Fd,
    buffer: Box<[u8]>,
    done: impl FnOnce(BufferCompletion) -> Step + 'static,
) -> Step {
    all(fd, buffer, 0, Transfer::Receive, Box::new(done))
}
pub fn send_all(
    fd: Fd,
    buffer: Box<[u8]>,
    done: impl FnOnce(BufferCompletion) -> Step + 'static,
) -> Step {
    all(fd, buffer, 0, Transfer::Send, Box::new(done))
}
fn all(fd: Fd, buffer: Box<[u8]>, position: usize, kind: Transfer, done: Done) -> Step {
    let len = buffer.len();
    if position == len {
        return Step::Ready(Box::new(move || {
            done(BufferCompletion {
                result: Ok(len),
                buffer,
            })
        }));
    }
    IoRequest::buffer(fd.clone(), buffer, position..len, kind, move |completion| {
        let BufferCompletion { result, buffer } = completion;
        match result {
            Ok(0) => {
                let error = if matches!(kind, Transfer::Receive) {
                    io::ErrorKind::UnexpectedEof
                } else {
                    io::ErrorKind::WriteZero
                };
                done(BufferCompletion {
                    result: Err(error.into()),
                    buffer,
                })
            }
            Ok(count) => all(fd, buffer, position + count, kind, done),
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {
                all(fd, buffer, position, kind, done)
            }
            Err(e) => done(BufferCompletion {
                result: Err(e),
                buffer,
            }),
        }
    })
}
