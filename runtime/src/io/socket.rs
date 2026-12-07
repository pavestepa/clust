//! Bootstrap IPv4 listener setup and owned socket request adapters.
use super::FILE_BLOCK;
use crate::continuation::{CancelToken, Fd, IoRequest, Step, Transfer};
use std::{
    io,
    net::{Ipv4Addr, SocketAddrV4, TcpListener},
    os::fd::{BorrowedFd, IntoRawFd},
    sync::Arc,
};

fn status(error: io::Error) -> i32 {
    -error.raw_os_error().unwrap_or(1).max(1)
}
fn lease(fd: BorrowedFd<'_>) -> io::Result<Fd> {
    rustix::io::fcntl_dupfd_cloexec(fd, 0)
        .map(Arc::new)
        .map_err(Into::into)
}

pub fn listen(address: [u8; 4], port: u16, done: impl FnOnce(i32, u16) -> Step + 'static) -> Step {
    Step::Ready(Box::new(move || {
        match TcpListener::bind(SocketAddrV4::new(Ipv4Addr::from(address), port)).and_then(
            |listener| {
                let port = listener.local_addr()?.port();
                Ok((listener, port))
            },
        ) {
            Ok((listener, port)) => done(listener.into_raw_fd(), port),
            Err(error) => done(status(error), 0),
        }
    }))
}

pub fn accept(
    fd: BorrowedFd<'_>,
    token: CancelToken,
    done: impl FnOnce(i32) -> Step + 'static,
) -> Step {
    let fd = match lease(fd) {
        Ok(fd) => fd,
        Err(error) => return Step::Ready(Box::new(move || done(status(error)))),
    };
    IoRequest::accept(fd, move |result| {
        done(result.map_or_else(status, IntoRawFd::into_raw_fd))
    })
    .with_cancel(token)
}

pub fn connect(
    address: [u8; 4],
    port: u16,
    token: CancelToken,
    done: impl FnOnce(i32) -> Step + 'static,
) -> Step {
    use rustix::net::{self, AddressFamily, SocketType};
    #[cfg(target_os = "linux")]
    let fd = net::socket_with(
        AddressFamily::INET,
        SocketType::STREAM,
        net::SocketFlags::CLOEXEC,
        None,
    );
    #[cfg(target_os = "macos")]
    let fd = net::socket(AddressFamily::INET, SocketType::STREAM, None).and_then(|fd| {
        rustix::io::fcntl_setfd(&fd, rustix::io::FdFlags::CLOEXEC)?;
        Ok(fd)
    });
    let fd = match fd {
        Ok(fd) => Arc::new(fd),
        Err(error) => return Step::Ready(Box::new(move || done(-error.raw_os_error()))),
    };
    IoRequest::connect(
        fd,
        SocketAddrV4::new(Ipv4Addr::from(address), port),
        move |result| {
            let result = result.and_then(|fd| {
                Arc::try_unwrap(fd).map_err(|_| {
                    io::Error::other("connected socket retains an unexpected descriptor lease")
                })
            });
            done(result.map_or_else(status, IntoRawFd::into_raw_fd))
        },
    )
    .with_cancel(token)
}

pub fn receive(
    fd: BorrowedFd<'_>,
    count: usize,
    token: CancelToken,
    done: impl FnOnce(i32, [u8; FILE_BLOCK]) -> Step + 'static,
) -> Step {
    if count > FILE_BLOCK {
        return Step::Ready(Box::new(move || {
            done(-rustix::io::Errno::INVAL.raw_os_error(), [0; FILE_BLOCK])
        }));
    }
    if count == 0 {
        return Step::Ready(Box::new(move || done(0, [0; FILE_BLOCK])));
    }
    let fd = match lease(fd) {
        Ok(fd) => fd,
        Err(error) => return Step::Ready(Box::new(move || done(status(error), [0; FILE_BLOCK]))),
    };
    IoRequest::buffer(
        fd,
        Box::new([0; FILE_BLOCK]),
        0..count,
        Transfer::Receive,
        move |completion| {
            let mut bytes = [0; FILE_BLOCK];
            bytes.copy_from_slice(&completion.buffer);
            done(completion.result.map_or_else(status, |n| n as i32), bytes)
        },
    )
    .with_cancel(token)
}

pub fn send(
    fd: BorrowedFd<'_>,
    bytes: [u8; FILE_BLOCK],
    start: usize,
    count: usize,
    token: CancelToken,
    done: impl FnOnce(i32) -> Step + 'static,
) -> Step {
    if start > FILE_BLOCK || count > FILE_BLOCK - start {
        return Step::Ready(Box::new(move || {
            done(-rustix::io::Errno::INVAL.raw_os_error())
        }));
    }
    if count == 0 {
        return Step::Ready(Box::new(move || done(0)));
    }
    let fd = match lease(fd) {
        Ok(fd) => fd,
        Err(error) => return Step::Ready(Box::new(move || done(status(error)))),
    };
    IoRequest::buffer(
        fd,
        Box::new(bytes),
        start..start + count,
        Transfer::Send,
        move |completion| done(completion.result.map_or_else(status, |n| n as i32)),
    )
    .with_cancel(token)
}
