//! The only kernel pointer construction and accepted descriptor conversion.
use crate::continuation::{BufferCompletion, IoRequest, Phase, Readiness, Transfer};
use io_uring::{opcode, squeue, types};
use std::{
    io,
    os::fd::{AsRawFd, FromRawFd, OwnedFd},
    ptr,
};

pub(super) fn entry(request: &mut IoRequest) -> squeue::Entry {
    match request {
        IoRequest::Wait { fd, interest, .. } => {
            use rustix::event::PollFlags;
            let flags = match interest {
                Readiness::Read => PollFlags::IN,
                Readiness::Write => PollFlags::OUT,
            };
            opcode::PollAdd::new(types::Fd(fd.as_raw_fd()), flags.bits() as u32).build()
        }
        IoRequest::Connect { fd, encoded, .. } => opcode::Connect::new(
            types::Fd(fd.as_raw_fd()),
            encoded.as_ptr().cast(),
            encoded.addr_len(),
        )
        .build(),
        IoRequest::Accept { fd, .. } => {
            opcode::Accept::new(types::Fd(fd.as_raw_fd()), ptr::null_mut(), ptr::null_mut())
                .flags(rustix::net::SocketFlags::CLOEXEC.bits() as i32)
                .build()
        }
        IoRequest::Buffer {
            fd,
            buffer,
            range,
            kind,
            ..
        } => {
            let fd = types::Fd(fd.as_raw_fd());
            let len = range.len() as u32;
            // Range has been validated. Using wrapping_add avoids forming any
            // reference into a buffer while it may later be accessed by Linux.
            let data = buffer.as_mut_ptr().wrapping_add(range.start);
            match kind {
                Transfer::Receive => opcode::Recv::new(fd, data, len).build(),
                Transfer::Send => opcode::Send::new(fd, data, len)
                    .flags(rustix::net::SendFlags::NOSIGNAL.bits() as _)
                    .build(),
                Transfer::ReadAt(offset) => {
                    opcode::Read::new(fd, data, len).offset(*offset).build()
                }
                Transfer::WriteAt(offset) => {
                    opcode::Write::new(fd, data, len).offset(*offset).build()
                }
            }
        }
    }
}

pub(super) fn complete(request: IoRequest, result: i32) -> Phase {
    if request.cancelled() {
        if result >= 0 && matches!(&request, IoRequest::Accept { .. }) {
            // SAFETY: a successful accept transfers the new descriptor, even
            // if cancellation raced with its completion.
            drop(unsafe { OwnedFd::from_raw_fd(result) });
        }
        return request.fail(io::Error::from_raw_os_error(
            rustix::io::Errno::CANCELED.raw_os_error(),
        ));
    }
    if result < 0 {
        return request.fail(io::Error::from_raw_os_error(
            result
                .checked_neg()
                .unwrap_or_else(|| std::process::abort()),
        ));
    }
    match request {
        IoRequest::Wait { done, .. } => Box::new(move || done(Ok(()))),
        IoRequest::Connect { fd, done, .. } => {
            if result != 0 {
                std::process::abort();
            }
            Box::new(move || done(Ok(fd)))
        }
        IoRequest::Accept { done, .. } => {
            // SAFETY: a successful single-shot accept CQE transfers exactly
            // one new CLOEXEC descriptor to the operation owner.
            let fd = unsafe { OwnedFd::from_raw_fd(result) };
            Box::new(move || done(Ok(fd)))
        }
        IoRequest::Buffer {
            buffer,
            range,
            done,
            ..
        } => {
            let result = result as usize;
            if result > range.len() {
                std::process::abort();
            }
            Box::new(move || {
                done(BufferCompletion {
                    result: Ok(result),
                    buffer,
                })
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::continuation::{self, Step};
    use std::{cell::Cell, rc::Rc, sync::Arc};

    #[test]
    fn failed_and_short_completion_preserve_owned_buffer() {
        for result in [-rustix::io::Errno::CANCELED.raw_os_error(), 2] {
            let (reader, _writer) = std::os::unix::net::UnixStream::pair().unwrap();
            let fd = Arc::new(OwnedFd::from(reader));
            let observed = Rc::new(Cell::new(false));
            let done = observed.clone();
            let Step::Io(request) = IoRequest::buffer(
                fd,
                vec![1; 4].into_boxed_slice(),
                1..4,
                Transfer::Receive,
                move |completion| {
                    if result < 0 {
                        assert_eq!(completion.result.unwrap_err().raw_os_error(), Some(-result));
                    } else {
                        assert_eq!(completion.result.unwrap(), result as usize);
                    }
                    assert_eq!(&*completion.buffer, &[1; 4]);
                    done.set(true);
                    Step::Complete
                },
            ) else {
                unreachable!()
            };
            crate::io::validate(&request).unwrap();
            let phase = complete(request, result);
            assert!(!observed.get());
            continuation::run([phase]);
            assert!(observed.get());
        }
    }
}
