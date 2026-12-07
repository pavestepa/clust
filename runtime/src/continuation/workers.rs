//! Work-stealing pool for continuations whose captures satisfy Rust's Send
//! bound. Owner-local completion closures never leave the scheduler thread.
use std::{
    any::Any,
    collections::VecDeque,
    io,
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc, Arc, Condvar, Mutex,
    },
    thread::{self, JoinHandle},
    time::Duration,
};

pub(super) type Value = Box<dyn Any + Send>;
pub(super) type Work = Box<dyn FnOnce() -> Value + Send>;
pub(super) type Finished = (u64, thread::Result<Value>);
type Job = Box<dyn FnOnce() + Send>;

struct Shared {
    queues: Vec<Mutex<VecDeque<Job>>>,
    wake: Mutex<()>,
    ready: Condvar,
    stopping: AtomicBool,
    stolen: AtomicUsize,
}

impl Shared {
    fn take(&self, worker: usize) -> Option<Job> {
        if let Some(job) = self.queues[worker].lock().unwrap().pop_front() {
            return Some(job);
        }
        for offset in 1..self.queues.len() {
            let other = (worker + offset) % self.queues.len();
            if let Some(job) = self.queues[other].lock().unwrap().pop_back() {
                self.stolen.fetch_add(1, Ordering::Relaxed);
                return Some(job);
            }
        }
        None
    }

    fn run(&self, worker: usize) {
        loop {
            if let Some(job) = self.take(worker) {
                job();
                continue;
            }
            let mut wake = self.wake.lock().unwrap();
            loop {
                if let Some(job) = self.take(worker) {
                    drop(wake);
                    job();
                    break;
                }
                if self.stopping.load(Ordering::Acquire) {
                    return;
                }
                wake = self.ready.wait(wake).unwrap();
            }
        }
    }

    fn push(&self, worker: usize, job: Job) {
        self.queues[worker].lock().unwrap().push_back(job);
        let _wake = self.wake.lock().unwrap();
        self.ready.notify_one();
    }
}

pub(super) struct Pool {
    shared: Arc<Shared>,
    threads: Vec<JoinHandle<()>>,
    sender: mpsc::Sender<Finished>,
    completed: mpsc::Receiver<Finished>,
    next: usize,
    submitted: usize,
}

impl Pool {
    pub(super) fn new() -> io::Result<Self> {
        let count = match std::env::var("CLUST_WORKERS") {
            Ok(value) => value
                .parse::<usize>()
                .ok()
                .filter(|count| (1..=64).contains(count))
                .ok_or_else(|| {
                    io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "CLUST_WORKERS must be between 1 and 64",
                    )
                })?,
            Err(_) => thread::available_parallelism()
                .map_or(1, usize::from)
                .min(16),
        };
        Self::with_count(count)
    }

    fn with_count(count: usize) -> io::Result<Self> {
        let shared = Arc::new(Shared {
            queues: (0..count).map(|_| Mutex::new(VecDeque::new())).collect(),
            wake: Mutex::new(()),
            ready: Condvar::new(),
            stopping: AtomicBool::new(false),
            stolen: AtomicUsize::new(0),
        });
        let (sender, completed) = mpsc::channel();
        let mut pool = Self {
            shared,
            threads: Vec::new(),
            sender,
            completed,
            next: 0,
            submitted: 0,
        };
        for worker in 0..count {
            let shared = pool.shared.clone();
            pool.threads.push(
                thread::Builder::new()
                    .name(format!("clust-worker-{worker}"))
                    .spawn(move || shared.run(worker))?,
            );
        }
        Ok(pool)
    }

    pub(super) fn submit(&mut self, id: u64, work: Work) {
        let worker = self.next;
        self.next = (worker + 1) % self.shared.queues.len();
        self.submit_to(worker, id, work);
    }

    fn submit_to(&mut self, worker: usize, id: u64, work: Work) {
        let sender = self.sender.clone();
        self.submitted += 1;
        self.shared.push(
            worker,
            Box::new(move || {
                let result = catch_unwind(AssertUnwindSafe(work));
                let _ = sender.send((id, result));
            }),
        );
    }

    pub(super) fn try_finished(&self) -> Option<Finished> {
        self.completed.try_recv().ok()
    }

    pub(super) fn wait(&self, timeout: Option<Duration>) -> io::Result<Option<Finished>> {
        if let Some(timeout) = timeout {
            match self.completed.recv_timeout(timeout) {
                Ok(result) => Ok(Some(result)),
                Err(mpsc::RecvTimeoutError::Timeout) => Ok(None),
                Err(mpsc::RecvTimeoutError::Disconnected) => {
                    Err(io::Error::other("worker completion channel closed"))
                }
            }
        } else {
            self.completed
                .recv()
                .map(Some)
                .map_err(|_| io::Error::other("worker completion channel closed"))
        }
    }
}

impl Drop for Pool {
    fn drop(&mut self) {
        {
            let _wake = self.shared.wake.lock().unwrap();
            self.shared.stopping.store(true, Ordering::Release);
            self.shared.ready.notify_all();
        }
        for thread in self.threads.drain(..) {
            if thread.join().is_err() {
                std::process::abort();
            }
        }
        if std::env::var_os("CLUST_TASK_DIAGNOSTICS").is_some() {
            eprintln!(
                "Clust workers: submitted={}, stolen={}",
                self.submitted,
                self.shared.stolen.load(Ordering::Relaxed)
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn idle_workers_steal_each_job_at_most_once() {
        let mut pool = Pool::with_count(4).unwrap();
        for id in 0..64 {
            pool.submit_to(
                0,
                id,
                Box::new(move || {
                    thread::sleep(Duration::from_millis(1));
                    Box::new(id)
                }),
            );
        }
        let mut seen = std::collections::BTreeSet::new();
        for _ in 0..64 {
            let (id, value) = pool.wait(Some(Duration::from_secs(5))).unwrap().unwrap();
            assert_eq!(id, *value.unwrap().downcast::<u64>().unwrap());
            assert!(seen.insert(id));
        }
        assert!(pool.shared.stolen.load(Ordering::Relaxed) > 0);
    }
}
