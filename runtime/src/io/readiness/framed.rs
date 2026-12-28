//! A single owner for bounded request/reply streams with synchronous handlers.
//! Each stream has at most one outstanding operation. A handler can borrow both
//! buffers for a call but cannot suspend, retain a slice or run a second request.
//! Jobs with explicit yields, child tasks or database waits use the normal driver.
mod scan;
pub use scan::find_marker;

use super::{
    operation,
    poller::{Interest, Poller},
    Backend,
};
use crate::continuation::Fd;
use rustix::io::Errno;
use std::{
    collections::{HashMap, VecDeque},
    io,
    os::fd::OwnedFd,
    sync::Arc,
    time::Duration,
};

/// The input prefix remains unchanged across More calls. Every successful
/// reply consumes a prefix. A closing reply may consume zero bytes.
pub enum Action {
    More,
    Reply {
        consumed: usize,
        written: usize,
        close: bool,
    },
    Close,
}

pub trait Service {
    type State: Default;
    /// Start of the most recently committed reply. Sampled exactly once
    /// after handle returns Reply. The send phase owns the remaining range.
    fn reply_offset(&self) -> usize {
        0
    }
    fn handle(&mut self, state: &mut Self::State, input: &[u8], output: &mut [u8]) -> Action;
}

enum Phase {
    Read,
    Dispatch,
    Send {
        offset: usize,
        end: usize,
        close: bool,
    },
}

enum Next {
    Advance,
    Queue,
    Wait(Interest),
    Close,
}

const WRITE: Interest = Interest {
    read: false,
    write: true,
};

struct Stream<T, I, O> {
    fd: Fd,
    #[cfg(target_os = "macos")]
    prepared: bool,
    state: T,
    phase: Phase,
    interest: Interest,
    queued: bool,
    used: usize,
    input: I,
    output: O,
}

impl<T, I: AsMut<[u8]>, O: AsMut<[u8]>> Stream<T, I, O> {
    fn step(&mut self, service: &mut impl Service<State = T>) -> io::Result<Next> {
        let input = self.input.as_mut();
        let output = self.output.as_mut();
        match self.phase {
            Phase::Read => match rustix::io::read(&*self.fd, &mut input[self.used..]) {
                Ok(0) => Ok(Next::Close),
                Ok(count) => {
                    self.used += count;
                    self.phase = Phase::Dispatch;
                    Ok(Next::Advance)
                }
                Err(Errno::AGAIN) => Ok(Next::Wait(Interest::READ)),
                Err(Errno::INTR) => Ok(Next::Queue),
                Err(Errno::CONNRESET) => Ok(Next::Close),
                Err(e) => Err(e.into()),
            },
            Phase::Dispatch => match service.handle(&mut self.state, &input[..self.used], output) {
                Action::More if self.used < input.len() => {
                    self.phase = Phase::Read;
                    Ok(Next::Wait(Interest::READ))
                }
                Action::More | Action::Close => Ok(Next::Close),
                Action::Reply {
                    consumed,
                    written,
                    close,
                } => {
                    let offset = service.reply_offset();
                    if consumed > self.used
                        || (consumed == 0 && !close)
                        || written == 0
                        || written > output.len().saturating_sub(offset)
                    {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "invalid framed reply bounds",
                        ));
                    }
                    input.copy_within(consumed..self.used, 0);
                    self.used -= consumed;
                    self.phase = Phase::Send {
                        offset,
                        end: offset + written,
                        close,
                    };
                    Ok(Next::Advance)
                }
            },
            Phase::Send { offset, end, close } => {
                let bytes = &output[offset..end];
                #[cfg(target_os = "macos")]
                let sent = if self.prepared {
                    rustix::net::send(&*self.fd, bytes, rustix::net::SendFlags::DONTWAIT)
                } else {
                    operation::send(&self.fd, bytes)
                };
                #[cfg(target_os = "linux")]
                let sent = operation::send(&self.fd, bytes);
                match sent {
                    Ok(0) | Err(Errno::PIPE | Errno::CONNRESET) => Ok(Next::Close),
                    Ok(n) if offset + n < end => {
                        self.phase = Phase::Send {
                            offset: offset + n,
                            end,
                            close,
                        };
                        Ok(Next::Queue)
                    }
                    Ok(_) if close => Ok(Next::Close),
                    Ok(_) if self.used > 0 => {
                        self.phase = Phase::Dispatch;
                        Ok(Next::Queue)
                    }
                    Ok(_) => {
                        self.phase = Phase::Read;
                        Ok(Next::Wait(Interest::READ))
                    }
                    Err(Errno::INTR) => Ok(Next::Queue),
                    Err(Errno::AGAIN) => Ok(Next::Wait(WRITE)),
                    Err(e) => Err(e.into()),
                }
            }
        }
    }
}

/// Keep the reference dispatch path available for comparing scheduling policies.
#[derive(Clone, Copy)]
pub struct Config {
    pub backend: Backend,
    /// Use a stable slot table and retain read filters between replies.
    pub indexed: bool,
    /// Set SO_NOSIGPIPE once on exclusive Darwin sockets.
    pub prepare_send: bool,
}

enum Slots<S> {
    Hashed(HashMap<u64, Box<S>>),
    Indexed {
        slots: Vec<Option<Box<S>>>,
        live: usize,
    },
}

impl<S> Slots<S> {
    fn new(indexed: bool, capacity: usize) -> Self {
        if indexed {
            Self::Indexed {
                slots: Vec::with_capacity(capacity),
                live: 0,
            }
        } else {
            Self::Hashed(HashMap::with_capacity(capacity))
        }
    }

    fn insert(&mut self, token: u64, stream: Box<S>) {
        match self {
            Self::Hashed(map) => {
                map.insert(token, stream);
            }
            Self::Indexed { slots, live } => {
                debug_assert_eq!(token, slots.len() as u64 + 1);
                slots.push(Some(stream));
                *live += 1;
            }
        }
    }

    fn get_mut(&mut self, token: u64) -> Option<&mut S> {
        match self {
            Self::Hashed(map) => map.get_mut(&token).map(Box::as_mut),
            Self::Indexed { slots, .. } => slots
                .get_mut(token.checked_sub(1)? as usize)?
                .as_deref_mut(),
        }
    }

    fn remove(&mut self, token: u64) {
        match self {
            Self::Hashed(map) => {
                map.remove(&token);
            }
            Self::Indexed { slots, live } => {
                let prior = slots[token as usize - 1].take();
                debug_assert!(prior.is_some());
                *live -= 1;
            }
        }
    }

    fn is_empty(&self) -> bool {
        match self {
            Self::Hashed(map) => map.is_empty(),
            Self::Indexed { live, .. } => *live == 0,
        }
    }
}

/// A fixed cohort. The event token is the immutable one-based ordinal of a
/// stream. Tokens are never recycled in this poller, even after cancellation.
pub struct Owner<T, I = Box<[u8]>, O = Box<[u8]>> {
    fuse: bool,
    poller: Poller,
    streams: Slots<Stream<T, I, O>>,
    ready: VecDeque<u64>,
    events: Vec<(u64, Interest)>,
}

impl<T: Default> Owner<T> {
    /// Transfer exclusive ownership of all socket flags for the lifetime of
    /// the cohort. Select a readiness backend explicitly (kqueue, epoll, poll).
    pub fn new(config: Config, fds: Vec<OwnedFd>, input: usize, output: usize) -> io::Result<Self> {
        Self::with_storage(config, fds, input, output, || {
            (
                vec![0; input].into_boxed_slice(),
                vec![0; output].into_boxed_slice(),
            )
        })
    }
}

impl<T: Default, const IN: usize, const OUT: usize> Owner<T, [u8; IN], [u8; OUT]> {
    /// Inline bounded arrays in the stream allocation. Use dynamic storage
    /// for large buffers to keep construction off the owner stack.
    pub fn packed(config: Config, fds: Vec<OwnedFd>) -> io::Result<Self> {
        Self::with_storage(config, fds, IN, OUT, || ([0; IN], [0; OUT]))
    }
}

impl<T: Default, I: AsMut<[u8]>, O: AsMut<[u8]>> Owner<T, I, O> {
    fn with_storage(
        config: Config,
        fds: Vec<OwnedFd>,
        input: usize,
        output: usize,
        mut storage: impl FnMut() -> (I, O),
    ) -> io::Result<Self> {
        if input == 0 || output == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "empty framed buffer",
            ));
        }
        let mut owner = Self {
            fuse: false,
            poller: Poller::new(config.backend)?,
            streams: Slots::new(config.indexed, fds.len()),
            ready: VecDeque::with_capacity(fds.len()),
            events: Vec::with_capacity(64),
        };
        #[cfg(target_os = "macos")]
        if config.indexed {
            owner.poller.retain_reads();
        }
        for (index, fd) in fds.into_iter().enumerate() {
            #[cfg(target_os = "macos")]
            if config.prepare_send {
                rustix::net::sockopt::set_socket_nosigpipe(&fd, true)?;
            }
            rustix::io::ioctl_fionbio(&fd, true)?;
            let fd = Arc::new(fd);
            let token = index as u64 + 1;
            owner
                .poller
                .update(&fd, token, Interest::default(), Interest::READ)?;
            let (input, output) = storage();
            owner.streams.insert(
                token,
                Box::new(Stream {
                    fd,
                    #[cfg(target_os = "macos")]
                    prepared: config.prepare_send,
                    state: T::default(),
                    phase: Phase::Read,
                    interest: Interest::READ,
                    queued: false,
                    used: 0,
                    input,
                    output,
                }),
            );
        }
        Ok(owner)
    }

    /// Permit one immediate read -> dispatch -> send chain. Short writes,
    /// interruptions and buffered suffixes always defer to another turn.
    pub fn fuse(mut self, enabled: bool) -> Self {
        self.fuse = enabled;
        self
    }

    /// Retire the zero-based stream index. A stale queued token will be skipped.
    pub fn cancel(&mut self, index: usize) -> io::Result<()> {
        let Some(token) = (index as u64).checked_add(1) else {
            return Ok(());
        };
        if let Some(stream) = self.streams.get_mut(token) {
            self.poller
                .update(&stream.fd, token, stream.interest, Interest::default())?;
            self.streams.remove(token);
        }
        Ok(())
    }

    /// Wait at most `timeout` for readiness, then process a bounded FIFO turn.
    /// Returns false once every stream has closed or been cancelled.
    pub fn turn(
        &mut self,
        service: &mut impl Service<State = T>,
        timeout: Option<Duration>,
    ) -> io::Result<bool> {
        if self.streams.is_empty() {
            return Ok(false);
        }
        let timeout = if self.ready.is_empty() {
            timeout
        } else {
            Some(Duration::ZERO)
        };
        self.poller.wait(timeout, &mut self.events)?;
        for (token, interest) in self.events.drain(..) {
            if let Some(stream) = self.streams.get_mut(token) {
                stream.interest = self.poller.remaining(stream.interest, interest);
                if !stream.queued {
                    stream.queued = true;
                    self.ready.push_back(token);
                }
            }
        }
        // Never service a pipelined suffix twice in one turn.
        for _ in 0..self.ready.len().min(64) {
            let token = self.ready.pop_front().unwrap();
            let Some(stream) = self.streams.get_mut(token) else {
                continue;
            };
            let mut next = stream.step(service)?;
            if self.fuse {
                for _ in 0..2 {
                    if !matches!(next, Next::Advance) {
                        break;
                    }
                    next = stream.step(service)?;
                }
            }
            match next {
                Next::Advance | Next::Queue => self.ready.push_back(token),
                Next::Close => self.cancel(token as usize - 1)?,
                Next::Wait(next) => {
                    self.poller
                        .update(&stream.fd, token, stream.interest, next)?;
                    stream.interest = next;
                    stream.queued = false;
                }
            }
        }
        Ok(!self.streams.is_empty())
    }

    pub fn run(mut self, service: &mut impl Service<State = T>) -> io::Result<()> {
        while self.turn(service, None)? {}
        Ok(())
    }
}
