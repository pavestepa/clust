//! Backend-independent TCP combinators. Partial completions advance the range exactly
//! once, without exposing the buffer while it is in a kernel request.
mod buffered;
use crate::continuation::{BufferCompletion, Fd, IoRequest, Step, Transfer};
pub use buffered::BufferedSocket;
use std::io;

type Done = Box<dyn FnOnce(BufferCompletion) -> Step>;

pub fn receive_exact(
    fd: Fd,
    buffer: Box<[u8]>,
    done: impl FnOnce(BufferCompletion) -> Step + 'static,
) -> Step {
    let len = buffer.len();
    all(fd, buffer, 0, len, Transfer::Receive, Box::new(done))
}
pub fn send_all(
    fd: Fd,
    buffer: Box<[u8]>,
    done: impl FnOnce(BufferCompletion) -> Step + 'static,
) -> Step {
    let len = buffer.len();
    all(fd, buffer, 0, len, Transfer::Send, Box::new(done))
}
fn all(fd: Fd, buffer: Box<[u8]>, position: usize, len: usize, kind: Transfer, done: Done) -> Step {
    if position == len {
        let finish = move || {
            done(BufferCompletion {
                result: Ok(len),
                buffer,
            })
        };
        #[cfg(feature = "readiness-timing")]
        if len != 0 {
            // Preserve the last transfer timestamp across this extra ready phase.
            let at = super::readiness::socket_completed_at();
            return Step::Ready(super::readiness::socket_phase_at(at, finish));
        }
        return Step::Ready(Box::new(finish));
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
            Ok(count) => all(fd, buffer, position + count, len, kind, done),
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {
                all(fd, buffer, position, len, kind, done)
            }
            Err(e) => done(BufferCompletion {
                result: Err(e),
                buffer,
            }),
        }
    })
}
