//! Readiness backends. Registrations retain descriptor leases through delivery
//! or removal and use monotonic tokens rather than raw descriptor identity.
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
    Kqueue {
        fd: OwnedFd,
        persistent_reads: bool,
        changes: Vec<event::kqueue::Event>,
        events: Vec<event::kqueue::Event>,
    },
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
                Self::Kqueue {
                    fd,
                    persistent_reads: false,
                    changes: Vec::with_capacity(64),
                    events: Vec::with_capacity(64),
                }
            }
            _ => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "not a readiness backend",
                ))
            }
        })
    }
    /// Only a dedicated framed owner may retain a read registration. The
    /// general scheduler has independent queues for each direction.
    #[cfg(target_os = "macos")]
    pub fn retain_reads(&mut self) {
        if let Self::Kqueue {
            persistent_reads, ..
        } = self
        {
            *persistent_reads = true;
        }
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
            Self::Kqueue {
                fd: poller,
                persistent_reads,
                changes,
                ..
            } => {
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
                    let data = token as usize as *mut std::ffi::c_void;
                    if new {
                        // Wake sockets are level-triggered and stay registered.
                        let mut flags = EventFlags::ADD | EventFlags::ENABLE;
                        let keep = *persistent_reads && matches!(filter, EventFilter::Read(_));
                        if token != 0 && token != super::WORKER_WAKE && !keep {
                            flags |= EventFlags::ONESHOT;
                        }
                        changes.push(Event::new(filter, flags, data));
                        continue;
                    }

                    // Cancellation can happen before submission or after a
                    // one-shot event has been copied into the driver's batch.
                    // Remove every pending reference before dropping the lease.
                    changes.retain(|change| {
                        change.udata() != data
                            || std::mem::discriminant(&change.filter())
                                != std::mem::discriminant(&filter)
                    });
                    let delete = Event::new(filter, EventFlags::DELETE, data);
                    loop {
                        #[cfg(feature = "diagnostic")]
                        super::record_kevent(0, 1);
                        // SAFETY: the queue holds fd until removal. The opaque
                        // token is never dereferenced.
                        match unsafe {
                            kqueue::kevent(&*poller, &[delete], &mut [] as &mut [Event], None)
                        } {
                            Ok(_) | Err(rustix::io::Errno::NOENT) => break,
                            Err(rustix::io::Errno::INTR) => continue,
                            Err(error) => return Err(error.into()),
                        }
                    }
                }
            }
        }
        Ok(())
    }

    /// The kernel has already removed each delivered one-shot filter. Only
    /// rearm a direction if there are still operations waiting for it.
    pub fn remaining(&self, before: Interest, delivered: Interest) -> Interest {
        #[cfg(target_os = "macos")]
        if let Self::Kqueue {
            persistent_reads, ..
        } = self
        {
            return Interest {
                read: before.read && (*persistent_reads || !delivered.read),
                write: before.write && !delivered.write,
            };
        }
        let _ = delivered;
        before
    }

    pub fn wait(&mut self, timeout: Option<Duration>, output: &mut Vec<Event>) -> io::Result<()> {
        output.clear();
        match self.wait_inner(timeout, output) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => Ok(()),
            other => other,
        }
    }

    fn wait_inner(&mut self, timeout: Option<Duration>, output: &mut Vec<Event>) -> io::Result<()> {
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
                output.extend(map.keys().zip(fds).filter_map(|(&token, fd)| {
                    let flags = fd.revents();
                    let error = flags.intersects(PollFlags::ERR | PollFlags::HUP | PollFlags::NVAL);
                    let interest = Interest {
                        read: error || flags.contains(PollFlags::IN),
                        write: error || flags.contains(PollFlags::OUT),
                    };
                    (!interest.empty()).then_some((token, interest))
                }));
                Ok(())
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
                output.extend(events.into_iter().map(|event| {
                    let flags = event.flags;
                    let error = flags.intersects(F::ERR | F::HUP);
                    (
                        event.data.u64(),
                        Interest {
                            read: error || flags.contains(F::IN),
                            write: error || flags.contains(F::OUT),
                        },
                    )
                }));
                Ok(())
            }
            #[cfg(target_os = "macos")]
            Self::Kqueue {
                fd,
                changes,
                events,
                ..
            } => {
                use event::kqueue::{self, EventFilter, EventFlags};
                events.clear();
                #[cfg(feature = "diagnostic")]
                super::record_kevent(changes.len(), 0);
                // SAFETY: socket queues and the file worker retain each fd.
                // Changes only contain idempotent ADDs, safe to replay on EINTR.
                unsafe {
                    kqueue::kevent(
                        &*fd,
                        changes,
                        rustix::buffer::spare_capacity(events),
                        timeout,
                    )?;
                }
                changes.clear();
                for event in events.iter() {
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
                    output.push((event.udata() as usize as u64, interest));
                }
                Ok(())
            }
        }
    }
}
