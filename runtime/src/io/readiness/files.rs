//! Regular-file operations are not readiness-driven. One bounded-admission
//! blocking worker owns their buffers, while callbacks stay on the runtime thread.
use crate::continuation::{BufferCompletion, CancelToken, Fd, IoRequest, Phase, Step, Transfer};
use std::{
    collections::HashMap,
    io,
    ops::Range,
    os::{fd::OwnedFd, unix::net::UnixStream},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc,
    },
    thread,
};
type Callback = Box<dyn FnOnce(BufferCompletion) -> Step>;
struct Job {
    id: u64,
    fd: Fd,
    buffer: Box<[u8]>,
    range: Range<usize>,
    kind: Transfer,
    cancelled: Arc<AtomicBool>,
}
type ResultMessage = (u64, BufferCompletion);
struct Pending {
    done: Callback,
    token: Option<CancelToken>,
    cancelled: Arc<AtomicBool>,
}

pub(super) struct Files {
    pub wake: Fd,
    outgoing: Option<mpsc::Sender<Job>>,
    incoming: mpsc::Receiver<ResultMessage>,
    callbacks: HashMap<u64, Pending>,
    worker: Option<thread::JoinHandle<()>>,
}
impl Files {
    pub fn new() -> io::Result<Self> {
        let (reader, writer) = UnixStream::pair()?;
        reader.set_nonblocking(true)?;
        writer.set_nonblocking(true)?;
        #[cfg(target_os = "macos")]
        rustix::net::sockopt::set_socket_nosigpipe(&writer, true)?;
        let (outgoing, jobs) = mpsc::channel::<Job>();
        let (results, incoming) = mpsc::channel();
        let worker = thread::Builder::new()
            .name("clust-file-io".into())
            .spawn(move || {
                while let Ok(job) = jobs.recv() {
                    let id = job.id;
                    let completion = execute(job);
                    if results.send((id, completion)).is_err() {
                        break;
                    }
                    // A full wake socket already represents a pending notification.
                    loop {
                        #[cfg(target_os = "linux")]
                        let flags =
                            rustix::net::SendFlags::DONTWAIT | rustix::net::SendFlags::NOSIGNAL;
                        #[cfg(target_os = "macos")]
                        let flags = rustix::net::SendFlags::DONTWAIT;
                        match rustix::net::send(&writer, &[1], flags) {
                            Ok(_) | Err(rustix::io::Errno::AGAIN) => break,
                            Err(rustix::io::Errno::INTR) => continue,
                            Err(_) => return,
                        }
                    }
                }
            })?;
        Ok(Self {
            wake: Arc::new(OwnedFd::from(reader)),
            outgoing: Some(outgoing),
            incoming,
            callbacks: HashMap::new(),
            worker: Some(worker),
        })
    }
    pub fn submit(&mut self, id: u64, request: IoRequest) -> Option<Phase> {
        let IoRequest::Buffer {
            cancel,
            fd,
            buffer,
            range,
            kind,
            done,
        } = request
        else {
            unreachable!()
        };
        let cancelled = Arc::new(AtomicBool::new(false));
        let job = Job {
            id,
            fd,
            buffer,
            range,
            kind,
            cancelled: cancelled.clone(),
        };
        match self.outgoing.as_ref().unwrap().send(job) {
            Ok(()) => {
                assert!(self
                    .callbacks
                    .insert(
                        id,
                        Pending {
                            done,
                            token: cancel,
                            cancelled
                        }
                    )
                    .is_none());
                None
            }
            Err(error) => Some(Box::new(move || {
                done(BufferCompletion {
                    result: Err(io::Error::other("file worker stopped")),
                    buffer: error.0.buffer,
                })
            })),
        }
    }
    pub fn cancel_requested(&self, all: bool) {
        for pending in self.callbacks.values() {
            if all || pending.token.as_ref().is_some_and(CancelToken::cancelled) {
                pending.cancelled.store(true, Ordering::Release);
            }
        }
    }
    pub fn collect(&mut self) -> io::Result<Vec<Phase>> {
        loop {
            match rustix::io::read(&*self.wake, &mut [0u8; 256]) {
                Ok(0) | Err(rustix::io::Errno::AGAIN) => break,
                Ok(_) | Err(rustix::io::Errno::INTR) => continue,
                Err(error) => return Err(error.into()),
            }
        }
        let mut phases: Vec<Phase> = Vec::new();
        loop {
            match self.incoming.try_recv() {
                Ok((id, mut result)) => {
                    let pending = self
                        .callbacks
                        .remove(&id)
                        .ok_or_else(|| io::Error::other("unknown file completion"))?;
                    if pending.cancelled.load(Ordering::Acquire)
                        || pending.token.as_ref().is_some_and(CancelToken::cancelled)
                    {
                        result.result = Err(super::cancelled_error());
                    }
                    phases.push(Box::new(move || (pending.done)(result)));
                }
                Err(mpsc::TryRecvError::Empty) => break,
                Err(mpsc::TryRecvError::Disconnected) if self.callbacks.is_empty() => break,
                Err(mpsc::TryRecvError::Disconnected) => {
                    return Err(io::Error::other(
                        "file worker stopped with outstanding operations",
                    ))
                }
            }
        }
        Ok(phases)
    }
    pub fn pending(&self) -> bool {
        !self.callbacks.is_empty()
    }
}
impl Drop for Files {
    fn drop(&mut self) {
        self.outgoing.take();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

fn execute(job: Job) -> BufferCompletion {
    let Job {
        fd,
        mut buffer,
        range,
        kind,
        cancelled,
        ..
    } = job;
    let result = (|| {
        if cancelled.load(Ordering::Acquire) {
            return Err(super::cancelled_error());
        }
        let stat = rustix::fs::fstat(&*fd)?;
        if !rustix::fs::FileType::from_raw_mode(stat.st_mode).is_file() {
            return Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "readiness file worker requires a regular file",
            ));
        }
        loop {
            if cancelled.load(Ordering::Acquire) {
                return Err(super::cancelled_error());
            }
            let result = match kind {
                Transfer::ReadAt(offset) => {
                    rustix::io::pread(&*fd, &mut buffer[range.clone()], offset)
                }
                Transfer::WriteAt(offset) => {
                    rustix::io::pwrite(&*fd, &buffer[range.clone()], offset)
                }
                _ => unreachable!(),
            };
            match result {
                Err(rustix::io::Errno::INTR) => continue,
                other => return other.map_err(io::Error::from),
            }
        }
    })();
    BufferCompletion { buffer, result }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancelled_unstarted_file_job_returns_buffer_without_a_write() {
        let path =
            std::env::temp_dir().join(format!("clust-cancelled-file-{}", std::process::id()));
        let file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
            .unwrap();
        let fd = Arc::new(OwnedFd::from(file));
        let completion = execute(Job {
            id: 0,
            fd,
            buffer: vec![7; 4].into_boxed_slice(),
            range: 0..4,
            kind: Transfer::WriteAt(0),
            cancelled: Arc::new(AtomicBool::new(true)),
        });
        let metadata = std::fs::metadata(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        assert_eq!(metadata.len(), 0);
        assert_eq!(
            completion.result.unwrap_err().raw_os_error(),
            Some(rustix::io::Errno::CANCELED.raw_os_error())
        );
        assert_eq!(&*completion.buffer, &[7; 4]);
    }
}
