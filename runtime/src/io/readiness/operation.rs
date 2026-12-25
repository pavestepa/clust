//! Socket readiness operations are nonblocking; callbacks are returned as phases.
use crate::continuation::{BufferCompletion, Fd, IoRequest, Phase, Readiness, Transfer};
use rustix::{
    io::Errno,
    net::{self, RecvFlags, SendFlags},
};
use std::{io, os::fd::OwnedFd};

pub(super) fn fd(request: &IoRequest) -> &Fd {
    match request {
        IoRequest::Buffer { fd, .. }
        | IoRequest::Wait { fd, .. }
        | IoRequest::Accept { fd, .. }
        | IoRequest::Connect { fd, .. } => fd,
    }
}
pub(super) fn writing(request: &IoRequest) -> bool {
    matches!(
        request,
        IoRequest::Connect { .. }
            | IoRequest::Wait {
                interest: Readiness::Write,
                ..
            }
            | IoRequest::Buffer {
                kind: Transfer::Send,
                ..
            }
    )
}
pub(super) fn file(request: &IoRequest) -> bool {
    matches!(
        request,
        IoRequest::Buffer {
            kind: Transfer::ReadAt(_) | Transfer::WriteAt(_),
            ..
        }
    )
}
pub(super) enum Attempt {
    Pending(IoRequest),
    Complete(Phase),
}

fn accept(fd: &Fd) -> rustix::io::Result<OwnedFd> {
    // Admission has already established the listener's nonblocking mode.
    #[cfg(target_os = "linux")]
    return net::accept_with(
        &**fd,
        net::SocketFlags::CLOEXEC | net::SocketFlags::NONBLOCK,
    );
    #[cfg(target_os = "macos")]
    {
        let accepted = net::accept(&**fd)?;
        rustix::io::fcntl_setfd(&accepted, rustix::io::FdFlags::CLOEXEC)?;
        rustix::io::ioctl_fionbio(&accepted, true)?;
        Ok(accepted)
    }
}
pub(super) fn send(fd: &Fd, buf: &[u8]) -> rustix::io::Result<usize> {
    #[cfg(target_os = "linux")]
    return net::send(&**fd, buf, SendFlags::DONTWAIT | SendFlags::NOSIGNAL);
    #[cfg(target_os = "macos")]
    {
        net::sockopt::set_socket_nosigpipe(&**fd, true)?;
        net::send(&**fd, buf, SendFlags::DONTWAIT)
    }
}

pub(super) fn attempt(
    request: IoRequest,
    notified: bool,
    _send_setup: &mut super::StreamSetup,
) -> Attempt {
    match request {
        IoRequest::Wait { .. } if !notified => Attempt::Pending(request),
        IoRequest::Wait { done, .. } => {
            Attempt::Complete(super::socket_phase(move || done(Ok(()))))
        }
        IoRequest::Connect {
            cancel,
            fd,
            address,
            started,
            done,
            #[cfg(target_os = "linux")]
            encoded,
        } => {
            let result = if started {
                net::sockopt::socket_error(&*fd).and_then(|result| result)
            } else {
                net::connect(&*fd, &address)
            };
            match result {
                Err(Errno::INPROGRESS | Errno::ALREADY | Errno::INTR | Errno::AGAIN) => {
                    Attempt::Pending(IoRequest::Connect {
                        cancel,
                        fd,
                        address,
                        started: true,
                        done,
                        #[cfg(target_os = "linux")]
                        encoded,
                    })
                }
                Ok(()) | Err(Errno::ISCONN) => Attempt::Complete(Box::new(move || done(Ok(fd)))),
                Err(error) => Attempt::Complete(Box::new(move || done(Err(error.into())))),
            }
        }
        IoRequest::Accept { cancel, fd, done } => match accept(&fd) {
            Err(Errno::AGAIN | Errno::INTR) => {
                Attempt::Pending(IoRequest::Accept { cancel, fd, done })
            }
            result => Attempt::Complete(Box::new(move || done(result.map_err(io::Error::from)))),
        },
        IoRequest::Buffer {
            cancel,
            fd,
            mut buffer,
            range,
            kind,
            done,
        } => {
            let result = match kind {
                Transfer::Receive => {
                    net::recv(&*fd, &mut buffer[range.clone()], RecvFlags::DONTWAIT)
                        .map(|(_, count)| count)
                }
                #[cfg(target_os = "macos")]
                Transfer::Send if !_send_setup.leases.is_empty() => _send_setup
                    .configure(&fd, || net::sockopt::set_socket_nosigpipe(&*fd, true))
                    .and_then(|_| net::send(&*fd, &buffer[range.clone()], SendFlags::DONTWAIT)),
                Transfer::Send => send(&fd, &buffer[range.clone()]),
                _ => unreachable!("file operation must run in blocking pool"),
            };
            match result {
                Err(Errno::AGAIN | Errno::INTR) => Attempt::Pending(IoRequest::Buffer {
                    cancel,
                    fd,
                    buffer,
                    range,
                    kind,
                    done,
                }),
                result => Attempt::Complete(super::socket_phase(move || {
                    done(BufferCompletion {
                        result: result.map_err(io::Error::from),
                        buffer,
                    })
                })),
            }
        }
    }
}
