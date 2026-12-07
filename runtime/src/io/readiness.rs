//! Single-worker socket readiness driver for epoll, kqueue and poll.
use super::Backend;
use crate::continuation::{Driver, Fd, IoRequest, Phase};
use std::{
    collections::{HashMap, VecDeque},
    io,
    os::fd::{AsRawFd, RawFd},
    time::Duration,
};
mod files;
mod operation;
mod poller;
use files::Files;
use operation::Attempt;
use poller::{Event, Interest, Poller};

fn cancelled_error() -> io::Error {
    io::Error::from_raw_os_error(rustix::io::Errno::CANCELED.raw_os_error())
}

struct SocketQueue {
    fd: Fd,
    token: u64,
    read: VecDeque<IoRequest>,
    write: VecDeque<IoRequest>,
}
impl SocketQueue {
    fn new(fd: Fd, token: u64) -> Self {
        Self {
            fd,
            token,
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

pub struct ReadinessDriver {
    // The poller is dropped before any retained descriptor leases.
    poller: Poller,
    incoming: VecDeque<IoRequest>,
    sockets: HashMap<RawFd, SocketQueue>,
    tokens: HashMap<u64, RawFd>,
    events: Vec<Event>,
    files: Option<Files>,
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
            tokens: HashMap::new(),
            events: Vec::new(),
            files: None,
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
        let raw = operation::fd(&request).as_raw_fd();
        let mut group = match self.sockets.remove(&raw) {
            Some(group) => group,
            None => {
                let fd = operation::fd(&request).clone();
                // Readiness must never enter a blocking socket syscall. Some
                // platforms do not honor per-call DONTWAIT for every socket.
                if let Err(error) = rustix::io::ioctl_fionbio(&*fd, true) {
                    self.complete(request.fail(error.into()), ready);
                    return Ok(());
                }
                SocketQueue::new(fd, self.token())
            }
        };
        let before = group.interest();
        let queue = group.queue(operation::writing(&request));
        if queue.is_empty() {
            match operation::attempt(request) {
                Attempt::Pending(request) => queue.push_back(request),
                Attempt::Complete(phase) => self.complete(phase, ready),
            }
        } else {
            queue.push_back(request);
        }
        self.update(group, before)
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
        let before = group.interest();
        for (enabled, write) in [(interest.read, false), (interest.write, true)] {
            if !enabled {
                continue;
            }
            let queue = group.queue(write);
            for _ in 0..16 {
                let Some(request) = queue.pop_front() else {
                    break;
                };
                match operation::attempt(request) {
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
                self.poller.wait(None)?;
            }
        }
        Ok(())
    }
}
impl Driver for ReadinessDriver {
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
        if events.is_empty() && !self.sockets.is_empty() {
            events = self.poller.wait(Some(Duration::ZERO))?;
        }
        for (token, interest) in events {
            if token != 0 {
                self.socket_ready(token, interest, ready)?;
            }
        }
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
        if self.incoming.is_empty() {
            self.events = self.poller.wait(timeout)?;
        }
        Ok(())
    }
}
