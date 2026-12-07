//! Level-triggered readiness backends. Registrations retain fd leases until
//! deletion and use monotonically allocated tokens rather than raw fd identity.
use super::Backend;
use crate::continuation::Fd;
use rustix::event::{self, PollFd, PollFlags, Timespec};
use std::{collections::BTreeMap, io, os::fd::OwnedFd, time::Duration};

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct Interest {
    pub read: bool,
    pub write: bool,
}
impl Interest {
    pub const READ: Self = Self {
        read: true,
        write: false,
    };
    pub fn empty(self) -> bool {
        !self.read && !self.write
    }
}
pub(super) type Event = (u64, Interest);

pub(super) enum Poller {
    Poll(BTreeMap<u64, (Fd, Interest)>),
    #[cfg(target_os = "linux")]
    Epoll(OwnedFd),
    #[cfg(target_os = "macos")]
    Kqueue(OwnedFd),
}

impl Poller {
    pub fn new(backend: Backend) -> io::Result<Self> {
        Ok(match backend {
            Backend::Poll => Self::Poll(BTreeMap::new()),
            #[cfg(target_os = "linux")]
            Backend::Epoll => {
                Self::Epoll(event::epoll::create(event::epoll::CreateFlags::CLOEXEC)?)
            }
            #[cfg(target_os = "macos")]
            Backend::Kqueue => {
                let fd = event::kqueue::kqueue()?;
                rustix::io::fcntl_setfd(&fd, rustix::io::FdFlags::CLOEXEC)?;
                Self::Kqueue(fd)
            }
            _ => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "not a readiness backend",
                ))
            }
        })
    }
    pub fn update(
        &mut self,
        fd: &Fd,
        token: u64,
        before: Interest,
        after: Interest,
    ) -> io::Result<()> {
        if before == after {
            return Ok(());
        }
        match self {
            Self::Poll(map) => {
                if after.empty() {
                    map.remove(&token);
                } else {
                    map.insert(token, (fd.clone(), after));
                }
            }
            #[cfg(target_os = "linux")]
            Self::Epoll(poller) => {
                use event::epoll::{self, EventData, EventFlags as F};
                let mut flags = F::empty();
                if after.read {
                    flags |= F::IN;
                }
                if after.write {
                    flags |= F::OUT;
                }
                if after.empty() {
                    epoll::delete(&*poller, &**fd)?;
                } else if before.empty() {
                    epoll::add(&*poller, &**fd, EventData::new_u64(token), flags)?;
                } else {
                    epoll::modify(&*poller, &**fd, EventData::new_u64(token), flags)?;
                }
            }
            #[cfg(target_os = "macos")]
            Self::Kqueue(poller) => {
                use event::kqueue::{self, Event, EventFilter, EventFlags};
                use std::os::fd::AsRawFd;
                for (old, new, filter) in [
                    (before.read, after.read, EventFilter::Read(fd.as_raw_fd())),
                    (
                        before.write,
                        after.write,
                        EventFilter::Write(fd.as_raw_fd()),
                    ),
                ] {
                    if old == new {
                        continue;
                    }
                    let flags = if new {
                        EventFlags::ADD | EventFlags::ENABLE
                    } else {
                        EventFlags::DELETE
                    };
                    let change = Event::new(filter, flags, token as usize as *mut std::ffi::c_void);
                    // SAFETY: the fd is owned by the registration until delete;
                    // the opaque token is never dereferenced by this program.
                    unsafe {
                        kqueue::kevent(
                            &*poller,
                            &[change],
                            &mut [] as &mut [Event],
                            Some(Duration::ZERO),
                        )?;
                    }
                }
            }
        }
        Ok(())
    }
    pub fn wait(&mut self, timeout: Option<Duration>) -> io::Result<Vec<Event>> {
        let result = self.wait_inner(timeout);
        match result {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => Ok(Vec::new()),
            other => other,
        }
    }
    fn wait_inner(&mut self, timeout: Option<Duration>) -> io::Result<Vec<Event>> {
        let time = timeout.map(|duration| {
            let duration = duration.min(Duration::from_millis(i32::MAX as u64));
            Timespec {
                tv_sec: duration.as_secs() as i64,
                tv_nsec: duration.subsec_nanos() as _,
            }
        });
        match self {
            Self::Poll(map) => {
                let mut fds: Vec<_> = map
                    .values()
                    .map(|(fd, interest)| {
                        let mut flags = PollFlags::empty();
                        if interest.read {
                            flags |= PollFlags::IN;
                        }
                        if interest.write {
                            flags |= PollFlags::OUT;
                        }
                        PollFd::new(&**fd, flags)
                    })
                    .collect();
                event::poll(&mut fds, time.as_ref())?;
                Ok(map
                    .keys()
                    .zip(fds)
                    .filter_map(|(&token, fd)| {
                        let flags = fd.revents();
                        let error =
                            flags.intersects(PollFlags::ERR | PollFlags::HUP | PollFlags::NVAL);
                        let interest = Interest {
                            read: error || flags.contains(PollFlags::IN),
                            write: error || flags.contains(PollFlags::OUT),
                        };
                        (!interest.empty()).then_some((token, interest))
                    })
                    .collect())
            }
            #[cfg(target_os = "linux")]
            Self::Epoll(fd) => {
                use event::epoll::{self, EventFlags as F};
                let mut events = Vec::with_capacity(64);
                epoll::wait(
                    &*fd,
                    rustix::buffer::spare_capacity(&mut events),
                    time.as_ref(),
                )?;
                Ok(events
                    .into_iter()
                    .map(|event| {
                        let flags = event.flags;
                        let error = flags.intersects(F::ERR | F::HUP);
                        (
                            event.data.u64(),
                            Interest {
                                read: error || flags.contains(F::IN),
                                write: error || flags.contains(F::OUT),
                            },
                        )
                    })
                    .collect())
            }
            #[cfg(target_os = "macos")]
            Self::Kqueue(fd) => {
                use event::kqueue::{self, EventFilter, EventFlags};
                let mut events = Vec::with_capacity(64);
                // SAFETY: every live registration retains its fd lease.
                unsafe {
                    kqueue::kevent(
                        &*fd,
                        &[],
                        rustix::buffer::spare_capacity(&mut events),
                        timeout,
                    )?;
                }
                let mut result = Vec::with_capacity(events.len());
                for event in events {
                    if event.flags().contains(EventFlags::ERROR) {
                        return Err(io::Error::from_raw_os_error(event.data() as i32));
                    }
                    let interest = match event.filter() {
                        EventFilter::Read(_) => Interest::READ,
                        EventFilter::Write(_) => Interest {
                            read: false,
                            write: true,
                        },
                        _ => continue,
                    };
                    result.push((event.udata() as usize as u64, interest));
                }
                Ok(result)
            }
        }
    }
}
