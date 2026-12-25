//! Platform I/O selection for the completion scheduler. Fallback is restricted
//! to unavailable preferred-backend initialization, never a live driver failure.
use crate::continuation::{self, Driver, IoRequest, Phase, Transfer};
use std::{collections::VecDeque, io, time::Duration};
pub mod readiness;
pub mod socket;
pub mod tcp;
use readiness::ReadinessDriver;

pub const FILE_BLOCK: usize = 4096;

/// Duplicate the caller's live descriptor before submitting an owned buffer.
/// The request retains its own lease through completion or cancellation.
pub fn read_file_block(
    fd: std::os::fd::BorrowedFd<'_>,
    offset: u64,
    done: impl FnOnce(i32, [u8; FILE_BLOCK]) -> continuation::Step + 'static,
) -> continuation::Step {
    let fd = match rustix::io::fcntl_dupfd_cloexec(fd, 0) {
        Ok(fd) => std::sync::Arc::new(fd),
        Err(error) => {
            return continuation::Step::Ready(Box::new(move || {
                done(-error.raw_os_error(), [0; FILE_BLOCK])
            }))
        }
    };
    IoRequest::buffer(
        fd,
        vec![0; FILE_BLOCK].into_boxed_slice(),
        0..FILE_BLOCK,
        Transfer::ReadAt(offset),
        move |completion| {
            let mut bytes = [0; FILE_BLOCK];
            bytes.copy_from_slice(&completion.buffer);
            let status = match completion.result {
                Ok(count) => i32::try_from(count).unwrap_or(-1),
                Err(error) => -error.raw_os_error().unwrap_or(1).max(1),
            };
            done(status, bytes)
        },
    )
}

/// Submit a bounded write with a private buffer and an independent descriptor lease.
pub fn write_file_block(
    fd: std::os::fd::BorrowedFd<'_>,
    offset: u64,
    bytes: [u8; FILE_BLOCK],
    start: usize,
    count: usize,
    done: impl FnOnce(i32) -> continuation::Step + 'static,
) -> continuation::Step {
    if start > FILE_BLOCK || count > FILE_BLOCK - start {
        return continuation::Step::Ready(Box::new(move || {
            done(-rustix::io::Errno::INVAL.raw_os_error())
        }));
    }
    if count == 0 {
        return continuation::Step::Ready(Box::new(move || done(0)));
    }
    let fd = match rustix::io::fcntl_dupfd_cloexec(fd, 0) {
        Ok(fd) => std::sync::Arc::new(fd),
        Err(error) => {
            return continuation::Step::Ready(Box::new(move || done(-error.raw_os_error())))
        }
    };
    IoRequest::buffer(
        fd,
        Box::new(bytes),
        start..start + count,
        Transfer::WriteAt(offset),
        move |completion| {
            let status = match completion.result {
                Ok(count) => i32::try_from(count).unwrap_or(-1),
                Err(error) => -error.raw_os_error().unwrap_or(1).max(1),
            };
            done(status)
        },
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Backend {
    Auto,
    #[cfg(target_os = "linux")]
    Uring,
    #[cfg(target_os = "linux")]
    Epoll,
    #[cfg(target_os = "macos")]
    Kqueue,
    Poll,
}

pub struct IoDriver {
    backend: Backend,
    inner: Box<dyn Driver>,
    fallback: Option<String>,
}

impl IoDriver {
    /// The environment is read at program startup; explicit selection never
    /// falls back. Auto selection probes the platform-preferred backend.
    pub fn from_environment(entries: u32) -> io::Result<Self> {
        let selection = std::env::var("CLUST_IO_BACKEND").unwrap_or_else(|_| "auto".into());
        let backend = match selection.as_str() {
            "auto" => Backend::Auto,
            "poll" => Backend::Poll,
            #[cfg(target_os = "linux")]
            "uring" => Backend::Uring,
            #[cfg(target_os = "linux")]
            "epoll" => Backend::Epoll,
            #[cfg(target_os = "macos")]
            "kqueue" => Backend::Kqueue,
            _ => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    format!("unsupported I/O backend '{selection}'"),
                ))
            }
        };
        let driver = Self::new(backend, entries)?;
        if std::env::var_os("CLUST_IO_DIAGNOSTICS").is_some() {
            eprintln!("Clust I/O backend: {:?}", driver.backend());
            if let Some(reason) = driver.fallback_reason() {
                eprintln!("Clust I/O fallback: {reason}");
            }
        }
        Ok(driver)
    }

    pub fn new(backend: Backend, entries: u32) -> io::Result<Self> {
        if entries < 2 || !entries.is_power_of_two() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "I/O entries must be a power of two greater than one",
            ));
        }
        if backend == Backend::Auto {
            #[cfg(target_os = "linux")]
            match Self::new(Backend::Uring, entries) {
                Ok(driver) => return Ok(driver),
                Err(error) if unavailable(&error) => {
                    let mut driver = Self::new(Backend::Epoll, entries)?;
                    driver.fallback = Some(error.to_string());
                    return Ok(driver);
                }
                Err(error) => return Err(error),
            }
            #[cfg(target_os = "macos")]
            match Self::new(Backend::Kqueue, entries) {
                Ok(driver) => return Ok(driver),
                Err(error) if unavailable(&error) => {
                    let mut driver = Self::new(Backend::Poll, entries)?;
                    driver.fallback = Some(error.to_string());
                    return Ok(driver);
                }
                Err(error) => return Err(error),
            }
        }
        let inner: Box<dyn Driver> = match backend {
            #[cfg(target_os = "linux")]
            Backend::Uring => Box::new(crate::uring::UringDriver::new(entries)?),
            Backend::Auto => unreachable!(),
            _ => Box::new(ReadinessDriver::new(backend, entries as usize)?),
        };
        Ok(Self {
            backend,
            inner,
            fallback: None,
        })
    }
    pub fn backend(&self) -> Backend {
        self.backend
    }
    pub fn fallback_reason(&self) -> Option<&str> {
        self.fallback.as_deref()
    }
    pub fn run(&mut self, initial: impl IntoIterator<Item = Phase>) -> io::Result<()> {
        continuation::run_with_driver(initial, self)
    }
    pub fn cancel_all(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.inner.cancel_all(ready)
    }
}

fn unavailable(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::PermissionDenied | io::ErrorKind::Unsupported
    ) || error.raw_os_error() == Some(rustix::io::Errno::NOSYS.raw_os_error())
}

/// Run native I/O using the platform's preferred available backend.
pub fn run(initial: impl IntoIterator<Item = Phase>, entries: u32) -> io::Result<Backend> {
    let mut driver = IoDriver::new(Backend::Auto, entries)?;
    driver.run(initial)?;
    Ok(driver.backend())
}

impl Driver for IoDriver {
    fn outstanding(&self) -> Option<usize> {
        self.inner.outstanding()
    }

    fn worker_signal(&mut self) -> io::Result<Option<continuation::WorkerSignal>> {
        self.inner.worker_signal()
    }

    fn reuse_send_setup(&mut self) {
        self.inner.reuse_send_setup();
    }

    fn reuse_stream_setup(&mut self) {
        self.inner.reuse_stream_setup();
    }

    fn cancel_requested(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.inner.cancel_requested(ready)
    }
    fn cancel_all(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        IoDriver::cancel_all(self, ready)
    }
    fn enqueue(&mut self, request: IoRequest, ready: &mut VecDeque<Phase>) {
        self.inner.enqueue(request, ready);
    }
    fn poll(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.inner.poll(ready)
    }
    fn pending(&self) -> bool {
        self.inner.pending()
    }
    fn wait(&mut self, timeout: Option<Duration>) -> io::Result<()> {
        self.inner.wait(timeout)
    }
}

pub(crate) fn validate(request: &IoRequest) -> io::Result<()> {
    if let IoRequest::Buffer {
        buffer,
        range,
        kind,
        ..
    } = request
    {
        if range.start > range.end
            || range.end > buffer.len()
            || range.len() > i32::MAX as usize
            || matches!(kind,Transfer::ReadAt(offset)|Transfer::WriteAt(offset) if *offset>i64::MAX as u64)
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid owned I/O range or file offset",
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fallback_is_only_for_denied_or_unavailable_backends() {
        for errno in [
            rustix::io::Errno::PERM,
            rustix::io::Errno::ACCESS,
            rustix::io::Errno::NOSYS,
        ] {
            assert!(unavailable(&errno.into()));
        }
        assert!(unavailable(&io::Error::from(io::ErrorKind::Unsupported)));
        for errno in [
            rustix::io::Errno::INVAL,
            rustix::io::Errno::NOMEM,
            rustix::io::Errno::MFILE,
        ] {
            assert!(!unavailable(&errno.into()));
        }
    }
}
