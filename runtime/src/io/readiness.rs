//! Single-worker socket readiness driver for epoll, kqueue and poll.
use super::Backend;
use crate::continuation::{Driver, Fd, IoRequest, Phase};
use std::{
    collections::{HashMap, VecDeque},
    io,
    os::fd::{AsRawFd, OwnedFd, RawFd},
    sync::{Arc, Weak},
    time::Duration,
};
mod files;
pub mod framed;
mod operation;
mod poller;
use files::Files;
use operation::Attempt;
use poller::{Event, Interest, Poller};

#[cfg(feature = "readiness-timing")]
thread_local! {
    static COMPLETED: std::cell::Cell<Option<std::time::Instant>> = const { std::cell::Cell::new(None) };
}

/// Time the readiness driver made this socket wait or transfer runnable.
/// Only valid inside its completion callback. This is a userspace timestamp,
/// so it includes any delay before the worker observed the event.
#[cfg(feature = "readiness-timing")]
pub fn socket_completed_at() -> Option<std::time::Instant> {
    COMPLETED.get()
}

fn socket_phase(done: impl FnOnce() -> crate::continuation::Step + 'static) -> Phase {
    #[cfg(not(feature = "readiness-timing"))]
    return Box::new(done);
    #[cfg(feature = "readiness-timing")]
    return socket_phase_at(Some(std::time::Instant::now()), done);
}

#[cfg(feature = "readiness-timing")]
pub(super) fn socket_phase_at(
    completed: Option<std::time::Instant>,
    done: impl FnOnce() -> crate::continuation::Step + 'static,
) -> Phase {
    struct Restore(Option<std::time::Instant>);
    impl Drop for Restore {
        fn drop(&mut self) {
            COMPLETED.set(self.0);
        }
    }
    Box::new(move || {
        let _guard = Restore(COMPLETED.replace(completed));
        done()
    })
}

#[cfg(all(target_os = "macos", feature = "diagnostic"))]
#[derive(Default, Debug, Clone, Copy)]
pub struct KqueueCounters {
    pub calls: usize,
    pub additions: usize,
    pub deletions: usize,
}

#[cfg(all(target_os = "macos", feature = "diagnostic"))]
thread_local! {
    static COUNTERS: std::cell::Cell<KqueueCounters> = Default::default();
}

/// Cumulative kevent calls and submitted filters on this worker thread.
#[cfg(all(target_os = "macos", feature = "diagnostic"))]
pub fn kqueue_counters() -> KqueueCounters {
    COUNTERS.with(std::cell::Cell::get)
}

#[cfg(all(target_os = "macos", feature = "diagnostic"))]
fn record_kevent(additions: usize, deletions: usize) {
    COUNTERS.with(|c| {
        let mut counts = c.get();
        counts.calls += 1;
        counts.additions += additions;
        counts.deletions += deletions;
        c.set(counts);
    });
}

fn cancelled_error() -> io::Error {
    io::Error::from_raw_os_error(rustix::io::Errno::CANCELED.raw_os_error())
}

struct SocketQueue {
    fd: Fd,
    token: u64,
    nonblocking: bool,
    read: VecDeque<IoRequest>,
    write: VecDeque<IoRequest>,
}
impl SocketQueue {
    fn new(fd: Fd, token: u64) -> Self {
        Self {
            fd,
            token,
            nonblocking: false,
            read: VecDeque::new(),
            write: VecDeque::new(),
        }
    }
    fn interest(&self) -> Interest {
        Interest {
            read: !self.read.is_empty(),
            write: !self.write.is_empty(),
        }
    }
    fn queue(&mut self, write: bool) -> &mut VecDeque<IoRequest> {
        if write {
            &mut self.write
        } else {
            &mut self.read
        }
    }
}

// A raw descriptor selects a bucket, never the identity. A Weak keeps the
// allocation address unique without keeping the socket open. Collisions and
// new leases (including reuse of the very same fd number) repeat setup.
#[derive(Default)]
struct StreamSetup {
    leases: Vec<Weak<OwnedFd>>,
}

impl StreamSetup {
    fn enable(&mut self, entries: usize) {
        self.leases
            .resize_with(entries.clamp(1, 4096).next_power_of_two(), Weak::new);
    }

    fn ensure(&mut self, fd: &Fd) -> rustix::io::Result<()> {
        self.configure(fd, || rustix::io::ioctl_fionbio(&**fd, true))
    }

    fn configure(
        &mut self,
        fd: &Fd,
        apply: impl FnOnce() -> rustix::io::Result<()>,
    ) -> rustix::io::Result<()> {
        if self.leases.is_empty() {
            return apply();
        }
        let index = fd.as_raw_fd() as usize & (self.leases.len() - 1);
        let slot = &mut self.leases[index];
        if slot.as_ptr() != Arc::as_ptr(fd) {
            apply()?;
            *slot = Arc::downgrade(fd);
        }
        Ok(())
    }
}

// token() checks the increment before returning, so MAX is never a socket.
const WORKER_WAKE: u64 = u64::MAX;
use crate::continuation::WorkerSignal;

pub struct ReadinessDriver {
    // The poller is dropped before any retained descriptor leases.
    poller: Poller,
    incoming: VecDeque<IoRequest>,
    sockets: HashMap<RawFd, SocketQueue>,
    setup: StreamSetup,
    send_setup: StreamSetup,
    tokens: HashMap<u64, RawFd>,
    events: Vec<Event>,
    deferred: usize,
    files: Option<Files>,
    worker: Option<(Fd, WorkerSignal)>,
    next_token: u64,
    active: usize,
    capacity: usize,
}
impl ReadinessDriver {
    pub fn new(backend: Backend, entries: usize) -> io::Result<Self> {
        if entries == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "readiness capacity must be positive",
            ));
        }
        Ok(Self {
            poller: Poller::new(backend)?,
            incoming: VecDeque::new(),
            sockets: HashMap::new(),
            setup: StreamSetup::default(),
            send_setup: StreamSetup::default(),
            tokens: HashMap::new(),
            events: Vec::with_capacity(64),
            deferred: 0,
            files: None,
            worker: None,
            next_token: 1,
            active: 0,
            capacity: entries.saturating_mul(8),
        })
    }
    fn token(&mut self) -> u64 {
        let id = self.next_token;
        self.next_token = id.checked_add(1).expect("readiness token exhausted");
        id
    }
    fn complete(&mut self, phase: Phase, ready: &mut VecDeque<Phase>) {
        self.active -= 1;
        ready.push_back(phase);
    }
    fn update(&mut self, group: SocketQueue, before: Interest) -> io::Result<()> {
        let after = group.interest();
        let raw = group.fd.as_raw_fd();
        if let Err(error) = self.poller.update(&group.fd, group.token, before, after) {
            self.sockets.insert(raw, group);
            return Err(error);
        }
        if after.empty() {
            self.tokens.remove(&group.token);
        } else {
            self.tokens.insert(group.token, raw);
            self.sockets.insert(raw, group);
        }
        Ok(())
    }
    fn admit(&mut self, request: IoRequest, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        if operation::file(&request) {
            if self.files.is_none() {
                let files = match Files::new() {
                    Ok(files) => files,
                    Err(error) => {
                        self.complete(request.fail(error), ready);
                        return Ok(());
                    }
                };
                self.poller
                    .update(&files.wake, 0, Interest::default(), Interest::READ)?;
                self.files = Some(files);
            }
            let id = self.token();
            if let Some(phase) = self.files.as_mut().unwrap().submit(id, request) {
                self.complete(phase, ready);
            }
            return Ok(());
        }
        let fd = operation::fd(&request);
        let raw = fd.as_raw_fd();
        let write = operation::writing(&request);
        let transfer = !matches!(request, IoRequest::Wait { .. });
        let mut existing = self.sockets.get_mut(&raw);
        // A library wait only observes readiness. Never change its socket
        // flags. Transfers still require nonblocking mode before first use.
        if transfer && !existing.as_ref().is_some_and(|group| group.nonblocking) {
            let setup = if matches!(request, IoRequest::Buffer { .. }) {
                self.setup.ensure(fd)
            } else {
                rustix::io::ioctl_fionbio(&**fd, true)
            };
            if let Err(error) = setup {
                self.complete(request.fail(error.into()), ready);
                return Ok(());
            }
            if let Some(group) = existing.as_mut() {
                group.nonblocking = true;
            }
        }
        if let Some(group) = existing {
            let queue = group.queue(write);
            if !queue.is_empty() {
                queue.push_back(request);
                return Ok(());
            }
        }
        // Immediate transfers need no token, descriptor clone or registration.
        match operation::attempt(request, false, &mut self.send_setup) {
            Attempt::Complete(phase) => {
                self.complete(phase, ready);
                Ok(())
            }
            Attempt::Pending(request) => {
                let mut group = self.sockets.remove(&raw).unwrap_or_else(|| {
                    SocketQueue::new(operation::fd(&request).clone(), self.token())
                });
                let before = group.interest();
                group.nonblocking |= transfer;
                group.queue(write).push_back(request);
                self.update(group, before)
            }
        }
    }
    fn socket_ready(
        &mut self,
        token: u64,
        interest: Interest,
        ready: &mut VecDeque<Phase>,
    ) -> io::Result<()> {
        // A stale event cannot target a newly reused fd number.
        let Some(&raw) = self.tokens.get(&token) else {
            return Ok(());
        };
        let Some(mut group) = self.sockets.remove(&raw) else {
            return Ok(());
        };
        let before = self.poller.remaining(group.interest(), interest);
        for (enabled, write) in [(interest.read, false), (interest.write, true)] {
            if !enabled {
                continue;
            }
            let queue = group.queue(write);
            for _ in 0..16 {
                let Some(request) = queue.pop_front() else {
                    break;
                };
                match operation::attempt(request, true, &mut self.send_setup) {
                    Attempt::Pending(request) => {
                        queue.push_front(request);
                        break;
                    }
                    Attempt::Complete(phase) => self.complete(phase, ready),
                }
            }
        }
        self.update(group, before)
    }
    fn collect_files(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        if let Some(files) = &mut self.files {
            let phases = files.collect()?;
            for phase in phases {
                self.complete(phase, ready);
            }
        }
        Ok(())
    }
    fn cancel_queued(&mut self, all: bool, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        if let Some(files) = &self.files {
            files.cancel_requested(all);
        }
        let cancelled = |request: &IoRequest| all || request.cancelled();
        let count = self.incoming.len();
        for _ in 0..count {
            let request = self.incoming.pop_front().unwrap();
            if cancelled(&request) {
                self.complete(request.fail(cancelled_error()), ready);
            } else {
                self.incoming.push_back(request);
            }
        }
        let keys: Vec<_> = self
            .sockets
            .iter()
            .filter_map(|(&raw, group)| {
                group
                    .read
                    .iter()
                    .chain(&group.write)
                    .any(cancelled)
                    .then_some(raw)
            })
            .collect();
        for raw in keys {
            let mut group = self.sockets.remove(&raw).unwrap();
            let before = group.interest();
            for queue in [&mut group.read, &mut group.write] {
                for _ in 0..queue.len() {
                    let request = queue.pop_front().unwrap();
                    if cancelled(&request) {
                        self.complete(request.fail(cancelled_error()), ready);
                    } else {
                        queue.push_back(request);
                    }
                }
            }
            self.update(group, before)?;
        }
        Ok(())
    }
    /// Cancel socket and unpublished work; an already submitted regular-file
    /// syscall must finish before its owned buffer can be returned.
    pub fn cancel_all(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.cancel_queued(true, ready)?;
        self.events.clear();
        while self.files.as_ref().is_some_and(Files::pending) {
            self.collect_files(ready)?;
            if self.files.as_ref().is_some_and(Files::pending) {
                self.poller.wait(None, &mut self.events)?;
                self.events.clear();
            }
        }
        Ok(())
    }
}
impl Driver for ReadinessDriver {
    fn outstanding(&self) -> Option<usize> {
        Some(self.active)
    }

    fn worker_signal(&mut self) -> io::Result<Option<WorkerSignal>> {
        if let Some((_, signal)) = &self.worker {
            return Ok(Some(signal.clone()));
        }
        let (reader, writer) = std::os::unix::net::UnixStream::pair()?;
        reader.set_nonblocking(true)?;
        writer.set_nonblocking(true)?;
        #[cfg(target_os = "macos")]
        rustix::net::sockopt::set_socket_nosigpipe(&writer, true)?;
        let fd = Arc::new(OwnedFd::from(reader));
        self.poller
            .update(&fd, WORKER_WAKE, Interest::default(), Interest::READ)?;
        let signal: WorkerSignal = Arc::new(move || {
            // Publish to the result channel first. A full socket is already
            // readable. The scheduler retains its watchdog on other errors.
            #[cfg(target_os = "linux")]
            let flags = rustix::net::SendFlags::DONTWAIT | rustix::net::SendFlags::NOSIGNAL;
            #[cfg(target_os = "macos")]
            let flags = rustix::net::SendFlags::DONTWAIT;
            while let Err(rustix::io::Errno::INTR) = rustix::net::send(&writer, &[1], flags) {}
        });
        self.worker = Some((fd, signal.clone()));
        Ok(Some(signal))
    }

    fn reuse_send_setup(&mut self) {
        #[cfg(target_os = "macos")]
        self.send_setup.enable(self.capacity);
    }

    fn reuse_stream_setup(&mut self) {
        self.setup.enable(self.capacity / 8);
    }

    fn cancel_requested(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.cancel_queued(false, ready)
    }
    fn cancel_all(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        ReadinessDriver::cancel_all(self, ready)
    }
    fn enqueue(&mut self, request: IoRequest, ready: &mut VecDeque<Phase>) {
        if request.cancelled() {
            ready.push_back(request.fail(cancelled_error()));
        } else if let Err(error) = super::validate(&request) {
            ready.push_back(request.fail(error));
        } else if self.active >= self.capacity {
            ready.push_back(request.fail(io::Error::new(
                io::ErrorKind::WouldBlock,
                "readiness admission queue is full",
            )));
        } else {
            self.active += 1;
            self.incoming.push_back(request);
        }
    }
    fn poll(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.collect_files(ready)?;
        let mut events = std::mem::take(&mut self.events);
        // Let a short chain of immediate transfers run before probing other
        // sockets. When the chain parks, wait submits the new filters and
        // retrieves events in one call. A busy chain cannot starve the poller.
        if events.is_empty() && !self.sockets.is_empty() {
            let work = self.incoming.len();
            if work != 0 && ready.is_empty() && self.deferred + work <= 64 {
                self.deferred += work;
            } else {
                self.poller.wait(Some(Duration::ZERO), &mut events)?;
                self.deferred = 0;
            }
        }
        for (token, interest) in events.drain(..) {
            if token == WORKER_WAKE {
                let (fd, _) = self.worker.as_ref().expect("registered worker wake");
                match rustix::io::read(&**fd, &mut [0u8; 256]) {
                    Ok(_) | Err(rustix::io::Errno::AGAIN | rustix::io::Errno::INTR) => {}
                    Err(error) => return Err(error.into()),
                }
                // A notification can race the result check above poll().
                // Force another owner turn before parking in that case.
                if ready.is_empty() {
                    ready.push_back(Box::new(|| crate::continuation::Step::Complete));
                }
            } else if token != 0 {
                self.socket_ready(token, interest, ready)?;
            }
        }
        self.events = events;
        for _ in 0..64 {
            let Some(request) = self.incoming.pop_front() else {
                break;
            };
            self.admit(request, ready)?;
        }
        Ok(())
    }
    fn pending(&self) -> bool {
        self.active != 0
    }
    fn wait(&mut self, timeout: Option<Duration>) -> io::Result<()> {
        if self.incoming.is_empty() && self.events.is_empty() {
            self.deferred = 0;
            self.poller.wait(timeout, &mut self.events)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{io::Read, os::unix::net::UnixStream};

    #[test]
    fn failed_setup_is_retried_and_successful_setup_is_per_lease() {
        let (a, b) = UnixStream::pair().unwrap();
        let a = Arc::new(OwnedFd::from(a));
        let b = Arc::new(OwnedFd::from(b));
        let mut setup = StreamSetup::default();
        setup.enable(1);
        assert!(setup
            .configure(&a, || Err(rustix::io::Errno::INTR))
            .is_err());
        let mut calls = 0;
        for fd in [&a, &a, &b, &a] {
            setup
                .configure(fd, || {
                    calls += 1;
                    Ok(())
                })
                .unwrap();
        }
        assert_eq!(calls, 3);
        assert_eq!(Arc::strong_count(&a), 1);
    }

    #[test]
    fn setup_tracks_the_lease_and_never_owns_the_stream() {
        let (reader, mut peer) = UnixStream::pair().unwrap();
        let mut setup = StreamSetup::default();
        setup.enable(1);
        let fd = Arc::new(OwnedFd::from(reader));
        setup.ensure(&fd).unwrap();
        assert_eq!(setup.leases[0].as_ptr(), Arc::as_ptr(&fd));
        setup.ensure(&fd.clone()).unwrap();
        assert_eq!(Arc::strong_count(&fd), 1);

        // A new Arc around the same number is a distinct setup obligation.
        let raw = fd.as_raw_fd();
        let owned = Arc::try_unwrap(fd).unwrap();
        rustix::io::ioctl_fionbio(&owned, false).unwrap();
        let next = Arc::new(owned);
        assert_eq!(next.as_raw_fd(), raw);
        assert_ne!(setup.leases[0].as_ptr(), Arc::as_ptr(&next));
        setup.ensure(&next).unwrap();
        assert!(rustix::fs::fcntl_getfl(&*next)
            .unwrap()
            .contains(rustix::fs::OFlags::NONBLOCK));
        drop(next);
        assert!(setup.leases[0].upgrade().is_none());
        peer.set_nonblocking(true).unwrap();
        assert_eq!(peer.read(&mut [0]).unwrap(), 0);
    }

    #[test]
    fn setup_collisions_only_repeat_configuration() {
        let (a, b) = UnixStream::pair().unwrap();
        let a = Arc::new(OwnedFd::from(a));
        let b = Arc::new(OwnedFd::from(b));
        let mut setup = StreamSetup::default();
        setup.enable(1);
        for fd in [&a, &b, &a] {
            setup.ensure(fd).unwrap();
            assert_eq!(setup.leases[0].as_ptr(), Arc::as_ptr(fd));
            assert!(rustix::fs::fcntl_getfl(&**fd)
                .unwrap()
                .contains(rustix::fs::OFlags::NONBLOCK));
        }
    }
}
