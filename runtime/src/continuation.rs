//! Native single-worker continuation driver. No Future, Poll, or Waker.
use std::{
    collections::{BTreeMap, VecDeque},
    io,
    time::{Duration, Instant},
};
mod workers;

pub trait Runnable {
    fn run(self: Box<Self>) -> Step;
}

impl<F: FnOnce() -> Step> Runnable for F {
    fn run(self: Box<Self>) -> Step {
        self()
    }
}

/// Generated frames implement Runnable directly and requeue the same box.
pub type Phase = Box<dyn Runnable>;

pub enum Step {
    Ready(Phase),
    SleepUntil(Instant, Phase),
    SleepCancelable(Instant, Phase, CancelToken),
    Fork(Phase, Phase),
    Offload(Offload),
    Complete,
    #[cfg(unix)]
    Io(IoRequest),
}

type Completion = Box<dyn FnOnce(workers::Value) -> Step>;

pub struct Offload {
    work: workers::Work,
    done: Completion,
}

impl Offload {
    pub fn new<T: Send + 'static>(
        work: impl FnOnce() -> T + Send + 'static,
        done: impl FnOnce(T) -> Step + 'static,
    ) -> Self {
        Self {
            work: Box::new(move || Box::new(work())),
            done: Box::new(move |value| {
                done(*value.downcast::<T>().expect("worker result type changed"))
            }),
        }
    }
}

thread_local! {
    static CANCELLATION_GENERATION: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
}

#[derive(Clone)]
pub struct CancelToken(std::rc::Rc<CancelState>);
struct CancelState {
    cancelled: std::cell::Cell<bool>,
    parent: Option<CancelToken>,
    children: std::cell::Cell<usize>,
    drained: std::cell::RefCell<Option<Phase>>,
}

impl Default for CancelToken {
    fn default() -> Self {
        Self(std::rc::Rc::new(CancelState {
            cancelled: std::cell::Cell::new(false),
            parent: None,
            children: std::cell::Cell::new(0),
            drained: std::cell::RefCell::new(None),
        }))
    }
}

impl CancelToken {
    fn child(&self) -> Self {
        self.0.children.set(
            self.0
                .children
                .get()
                .checked_add(1)
                .expect("task scope exhausted"),
        );
        Self(std::rc::Rc::new(CancelState {
            cancelled: std::cell::Cell::new(false),
            parent: Some(self.clone()),
            children: std::cell::Cell::new(0),
            drained: std::cell::RefCell::new(None),
        }))
    }
    fn finish(&self, phase: impl FnOnce() -> Step + 'static) -> Step {
        if self.0.children.get() == 0 {
            // The common case needs neither a heap-allocated drain callback
            // nor an additional scheduler turn.
            phase()
        } else {
            self.cancel();
            assert!(self.0.drained.replace(Some(Box::new(phase))).is_none());
            Step::Complete
        }
    }
    fn child_finished(&self, step: Step) -> Step {
        let count = self
            .0
            .children
            .get()
            .checked_sub(1)
            .expect("task scope completed twice");
        self.0.children.set(count);
        if count == 0 {
            if let Some(drained) = self.0.drained.borrow_mut().take() {
                return match step {
                    Step::Complete => Step::Ready(drained),
                    _ => Step::Fork(Box::new(move || step), drained),
                };
            }
        }
        step
    }
    pub fn cancelled(&self) -> bool {
        let mut current = Some(self);
        while let Some(token) = current {
            if token.0.cancelled.get() {
                return true;
            }
            current = token.0.parent.as_ref();
        }
        false
    }
    pub fn cancel(&self) {
        if !self.0.cancelled.replace(true) {
            CANCELLATION_GENERATION.with(|generation| {
                generation.set(
                    generation
                        .get()
                        .checked_add(1)
                        .expect("cancellation generation exhausted"),
                )
            });
        }
    }
}

/// A unique source-level task handle. The scheduler retains the producer
/// state even if the handle is destroyed before completion.
pub struct Task<R> {
    state: std::rc::Rc<std::cell::RefCell<TaskState<R>>>,
    token: CancelToken,
    armed: bool,
}

enum TaskState<R> {
    Pending(Option<Box<dyn FnOnce(R) -> Step>>),
    Complete(R),
    Consumed,
}

impl<R: 'static> Task<R> {
    /// Observe terminal delivery without disarming cancellation or taking R.
    pub fn is_finished(&self) -> bool {
        matches!(&*self.state.borrow(), TaskState::Complete(_))
    }

    pub fn spawn(
        parent_token: &CancelToken,
        start: impl FnOnce(CancelToken, Box<dyn FnOnce(R) -> Step>) -> Step + 'static,
        parent: impl FnOnce(Self) -> Step + 'static,
    ) -> Step {
        let state = std::rc::Rc::new(std::cell::RefCell::new(TaskState::Pending(None)));
        let producer = state.clone();
        let token = parent_token.child();
        let producer_token = token.clone();
        let scope = token.clone();
        let parent_scope = parent_token.clone();
        Step::Fork(
            Box::new(move || {
                start(
                    producer_token,
                    Box::new(move |result| {
                        scope.finish(move || {
                            let previous = producer.replace(TaskState::Consumed);
                            let step = match previous {
                                TaskState::Pending(Some(done)) => {
                                    Step::Ready(Box::new(move || done(result)))
                                }
                                TaskState::Pending(None) => {
                                    *producer.borrow_mut() = TaskState::Complete(result);
                                    Step::Complete
                                }
                                _ => panic!("task completed more than once"),
                            };
                            parent_scope.child_finished(step)
                        })
                    }),
                )
            }),
            Box::new(move || {
                parent(Self {
                    state,
                    token,
                    armed: true,
                })
            }),
        )
    }

    pub fn join(mut self, done: impl FnOnce(R) -> Step + 'static) -> Step {
        self.armed = false;
        let previous = self.state.replace(TaskState::Consumed);
        match previous {
            TaskState::Complete(result) => Step::Ready(Box::new(move || done(result))),
            TaskState::Pending(None) => {
                *self.state.borrow_mut() = TaskState::Pending(Some(Box::new(done)));
                Step::Complete
            }
            _ => panic!("task handle joined more than once"),
        }
    }

    pub fn cancel(self, done: impl FnOnce() -> Step + 'static) -> Step {
        if matches!(&*self.state.borrow(), TaskState::Pending(_)) {
            self.token.cancel();
        }
        self.join(move |_| done())
    }
}

impl<R> Drop for Task<R> {
    fn drop(&mut self) {
        if self.armed && matches!(&*self.state.borrow(), TaskState::Pending(_)) {
            self.token.cancel();
        }
    }
}

#[cfg(unix)]
pub type Fd = std::sync::Arc<std::os::fd::OwnedFd>;
#[cfg(unix)]
pub struct BufferCompletion {
    pub result: io::Result<usize>,
    pub buffer: Box<[u8]>,
}
#[cfg(unix)]
#[derive(Clone, Copy)]
pub enum Transfer {
    Receive,
    Send,
    ReadAt(u64),
    WriteAt(u64),
}
#[cfg(unix)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Readiness {
    Read,
    Write,
}

#[cfg(unix)]
pub enum IoRequest {
    Wait {
        cancel: Option<CancelToken>,
        fd: Fd,
        interest: Readiness,
        done: Box<dyn FnOnce(io::Result<()>) -> Step>,
    },
    Buffer {
        cancel: Option<CancelToken>,
        fd: Fd,
        buffer: Box<[u8]>,
        range: std::ops::Range<usize>,
        kind: Transfer,
        done: Box<dyn FnOnce(BufferCompletion) -> Step>,
    },
    Accept {
        cancel: Option<CancelToken>,
        fd: Fd,
        done: Box<dyn FnOnce(io::Result<std::os::fd::OwnedFd>) -> Step>,
    },
    Connect {
        cancel: Option<CancelToken>,
        fd: Fd,
        address: std::net::SocketAddrV4,
        #[cfg(target_os = "linux")]
        encoded: Box<rustix::net::SocketAddrAny>,
        started: bool,
        done: Box<dyn FnOnce(io::Result<Fd>) -> Step>,
    },
}
#[cfg(unix)]
impl IoRequest {
    /// Wait for a socket owned by a protocol library without consuming data.
    /// Readiness is advisory. Retry the nonblocking operation on wakeup.
    pub fn wait(
        fd: Fd,
        interest: Readiness,
        done: impl FnOnce(io::Result<()>) -> Step + 'static,
    ) -> Step {
        Step::Io(Self::Wait {
            cancel: None,
            fd,
            interest,
            done: Box::new(done),
        })
    }
    pub fn buffer(
        fd: Fd,
        buffer: Box<[u8]>,
        range: std::ops::Range<usize>,
        kind: Transfer,
        done: impl FnOnce(BufferCompletion) -> Step + 'static,
    ) -> Step {
        Step::Io(Self::Buffer {
            cancel: None,
            fd,
            buffer,
            range,
            kind,
            done: Box::new(done),
        })
    }
    pub fn accept(
        fd: Fd,
        done: impl FnOnce(io::Result<std::os::fd::OwnedFd>) -> Step + 'static,
    ) -> Step {
        Step::Io(Self::Accept {
            cancel: None,
            fd,
            done: Box::new(done),
        })
    }
    pub fn cancelled(&self) -> bool {
        match self {
            Self::Buffer { cancel, .. }
            | Self::Wait { cancel, .. }
            | Self::Accept { cancel, .. }
            | Self::Connect { cancel, .. } => cancel.as_ref().is_some_and(CancelToken::cancelled),
        }
    }
    pub fn connect(
        fd: Fd,
        address: std::net::SocketAddrV4,
        done: impl FnOnce(io::Result<Fd>) -> Step + 'static,
    ) -> Step {
        #[cfg(target_os = "linux")]
        use rustix::net::addr::SocketAddrArg;
        Step::Io(Self::Connect {
            cancel: None,
            fd,
            address,
            #[cfg(target_os = "linux")]
            encoded: Box::new(address.as_any()),
            started: false,
            done: Box::new(done),
        })
    }
    /// Return owned resources even if admission or the operation fails.
    pub fn fail(self, error: io::Error) -> Phase {
        match self {
            Self::Buffer { buffer, done, .. } => Box::new(move || {
                done(BufferCompletion {
                    result: Err(error),
                    buffer,
                })
            }),
            Self::Wait { done, .. } => Box::new(move || done(Err(error))),
            Self::Accept { done, .. } => Box::new(move || done(Err(error))),
            Self::Connect { done, .. } => Box::new(move || done(Err(error))),
        }
    }
}

impl Step {
    /// Associate a request with the owner-local task cancellation tree.
    #[cfg(unix)]
    pub fn with_cancel(mut self, token: CancelToken) -> Self {
        if let Self::Io(
            IoRequest::Buffer { cancel, .. }
            | IoRequest::Wait { cancel, .. }
            | IoRequest::Accept { cancel, .. }
            | IoRequest::Connect { cancel, .. },
        ) = &mut self
        {
            *cancel = Some(token);
        }
        self
    }
}

/// Experimental owner policies. The default retains the 64-phase FIFO turn.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Schedule {
    Standard,
    ShortBatch,
    WorkerWake,
    /// Use short turns on a sparse queue and signal only a parking owner.
    Adaptive,
    /// Also account for outstanding requests when a readiness driver can
    /// admit at most one batch of them per turn.
    AdaptiveIo,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct ReadyBudget {
    pub phases: usize,
    /// A performance hint only. The caller must independently prove that
    /// the intermediate scheduling edge is unobservable and bounded.
    pub prefer_local: bool,
}

impl Schedule {
    fn budget(self, ready: usize, previous: usize) -> usize {
        match self {
            Self::ShortBatch => 16,
            Self::Standard | Self::WorkerWake => 64,
            // A gap between thresholds avoids flipping at every poll. Measure
            // runnable phases after collecting I/O and expired timers. Parked
            // connections and the caller's concurrency setting are irrelevant.
            Self::Adaptive | Self::AdaptiveIo => match ready {
                0..=16 => 16,
                32.. => 64,
                _ => previous,
            },
        }
    }
}

/// A signal carries no phase or result. Both stay on their original queues.
pub type WorkerSignal = std::sync::Arc<dyn Fn() + Send + Sync>;

/// All requests are owned by the driver until their terminal completion. A
/// driver may enqueue ready callbacks, but never execute user code itself.
pub trait Driver {
    /// Opt in only when the owner controls nonblocking mode for the entire
    /// lifetime of each stream lease. Drivers without readiness may ignore it.
    fn reuse_stream_setup(&mut self) {}
    /// The socket owner guarantees exclusive control of SO_NOSIGPIPE for
    /// the entire lease. Drivers using per-call send flags need no cache.
    fn reuse_send_setup(&mut self) {}
    /// Current owned requests, including admitted waits. Unknown drivers
    /// leave the adaptive scheduler on its ready-queue policy.
    fn outstanding(&self) -> Option<usize> {
        None
    }
    fn worker_signal(&mut self) -> io::Result<Option<WorkerSignal>> {
        Ok(None)
    }
    #[cfg(unix)]
    fn enqueue(&mut self, request: IoRequest, ready: &mut VecDeque<Phase>);
    fn poll(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()>;
    fn pending(&self) -> bool;
    fn wait(&mut self, timeout: Option<Duration>) -> io::Result<()>;
    /// Cancel only requests belonging to cancelled task trees. Retain all
    /// submitted resources until their terminal completion.
    fn cancel_requested(&mut self, _ready: &mut VecDeque<Phase>) -> io::Result<()> {
        Ok(())
    }
    /// Drain cancellation completions when supported by the driver.
    fn cancel_all(&mut self, _ready: &mut VecDeque<Phase>) -> io::Result<()> {
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "driver cancellation is not supported",
        ))
    }
}

struct NoIo;
impl Driver for NoIo {
    #[cfg(unix)]
    fn enqueue(&mut self, request: IoRequest, ready: &mut VecDeque<Phase>) {
        ready.push_back(request.fail(io::Error::new(
            io::ErrorKind::Unsupported,
            "native I/O driver is not configured",
        )));
    }
    fn poll(&mut self, _: &mut VecDeque<Phase>) -> io::Result<()> {
        Ok(())
    }
    fn pending(&self) -> bool {
        false
    }
    fn wait(&mut self, _: Option<Duration>) -> io::Result<()> {
        unreachable!()
    }
}

/// Execute ready phases once and park timers until their deadlines. Phases
/// and their retained state never leave the owning thread.
pub fn run(initial: impl IntoIterator<Item = Phase>) {
    run_with_driver(initial, &mut NoIo).expect("portable continuation driver failed");
}

pub fn run_with_driver(
    initial: impl IntoIterator<Item = Phase>,
    driver: &mut impl Driver,
) -> io::Result<()> {
    run_scheduled(initial, driver, Schedule::Standard)
}

pub fn run_scheduled(
    initial: impl IntoIterator<Item = Phase>,
    driver: &mut impl Driver,
    policy: Schedule,
) -> io::Result<()> {
    run_scheduled_with_budget(initial, driver, policy, |_| {})
}

/// Publish the first ready budget and subsequent changes on the owner.
/// A host can defer otherwise eligible local work when turns are short.
/// This hint never authorizes skipping a user-visible yield or cancellation.
pub fn run_scheduled_with_budget(
    initial: impl IntoIterator<Item = Phase>,
    driver: &mut impl Driver,
    policy: Schedule,
    mut on_budget: impl FnMut(ReadyBudget),
) -> io::Result<()> {
    let mut batch = 64;
    let mut last_budget = None;
    let mut park = None;
    let mut ready: VecDeque<_> = initial.into_iter().collect();
    let mut timers: BTreeMap<(Instant, u64), (Phase, Option<CancelToken>)> = BTreeMap::new();
    let mut sequence = 0u64;
    let mut workers: Option<workers::Pool> = None;
    let mut worker_sequence = 0u64;
    let mut completions: BTreeMap<u64, Completion> = BTreeMap::new();
    let mut cancellation_generation = CANCELLATION_GENERATION.with(|generation| generation.get());
    loop {
        if let Some(pool) = &workers {
            for _ in 0..64 {
                let Some(result) = pool.try_finished() else {
                    break;
                };
                deliver_worker(result, &mut completions, &mut ready)?;
            }
        }
        let generation = CANCELLATION_GENERATION.with(|generation| generation.get());
        if generation != cancellation_generation {
            cancellation_generation = generation;
            let cancelled = timers
                .iter()
                .filter_map(|(key, (_, token))| {
                    token
                        .as_ref()
                        .is_some_and(CancelToken::cancelled)
                        .then_some(*key)
                })
                .collect::<Vec<_>>();
            for key in cancelled {
                let (phase, _) = timers.remove(&key).unwrap();
                ready.push_back(phase);
            }
            driver.cancel_requested(&mut ready)?;
        }
        driver.poll(&mut ready)?;
        if !timers.is_empty() {
            let now = Instant::now();
            // Bound completion processing so an expired-timer burst cannot
            // indefinitely delay a phase that was already ready.
            for _ in 0..64 {
                if timers
                    .first_key_value()
                    .is_none_or(|(&(deadline, _), _)| deadline > now)
                {
                    break;
                }
                let (_, (phase, _)) = timers.pop_first().unwrap();
                ready.push_back(phase);
            }
        }
        batch = policy.budget(ready.len(), batch);
        let mut budget = ReadyBudget {
            phases: batch,
            prefer_local: batch == 64,
        };
        if policy == Schedule::AdaptiveIo {
            if let Some(io) = driver.outstanding() {
                // A short turn can force an extra poll when many streams
                // remain parked. Keep the sparse/large hysteresis independent
                // of this override so a parked stream cannot grant fusion.
                let backlog = io.saturating_add(ready.len()) > 64;
                if backlog {
                    budget.phases = 64;
                }
                budget.prefer_local &= backlog;
            }
        }
        if last_budget != Some(budget) {
            on_budget(budget);
            last_budget = Some(budget);
        }
        let mut ran = false;
        for _ in 0..budget.phases {
            let Some(phase) = ready.pop_front() else {
                break;
            };
            ran = true;
            match phase.run() {
                Step::Ready(next) => ready.push_back(next),
                Step::Fork(child, parent) => {
                    ready.push_back(child);
                    ready.push_back(parent);
                }
                Step::Offload(request) => {
                    if workers.is_none() {
                        let mut pool = workers::Pool::new()?;
                        if policy == Schedule::WorkerWake {
                            pool.signal = driver.worker_signal()?;
                        } else if matches!(policy, Schedule::Adaptive | Schedule::AdaptiveIo) {
                            if let Some(signal) = driver.worker_signal()? {
                                let gate = workers::ParkGate::default();
                                pool.signal = Some(gate.wrap(signal));
                                park = Some(gate);
                            }
                        }
                        workers = Some(pool);
                    }
                    let id = worker_sequence;
                    worker_sequence = worker_sequence
                        .checked_add(1)
                        .expect("worker sequence exhausted");
                    assert!(completions.insert(id, request.done).is_none());
                    workers.as_mut().unwrap().submit(id, request.work);
                }
                Step::SleepUntil(deadline, next) => {
                    timers.insert((deadline, sequence), (next, None));
                    sequence = sequence.checked_add(1).expect("timer sequence exhausted");
                }
                Step::SleepCancelable(deadline, next, token) => {
                    if token.cancelled() {
                        ready.push_back(next);
                    } else {
                        timers.insert((deadline, sequence), (next, Some(token)));
                        sequence = sequence.checked_add(1).expect("timer sequence exhausted");
                    }
                }
                Step::Complete => {}
                #[cfg(unix)]
                Step::Io(request) => driver.enqueue(request, &mut ready),
            }
        }
        if ran {
            continue;
        }
        let timeout = timers
            .first_key_value()
            .map(|(&(deadline, _), _)| deadline.saturating_duration_since(Instant::now()));
        if driver.pending() {
            // Retain the watchdog for unsupported drivers, failed notifications
            // and the race between the completion check and polling.
            let timeout = if completions.is_empty() {
                timeout
            } else {
                Some(
                    timeout
                        .unwrap_or(Duration::from_millis(2))
                        .min(Duration::from_millis(2)),
                )
            };
            if let Some(gate) = park.as_ref().filter(|_| !completions.is_empty()) {
                let pool = workers.as_ref().unwrap();
                // Recheck the channel after arming. A completion published
                // before arming can have skipped the wake socket.
                if let Some(result) = gate.wait(pool, || driver.wait(timeout))? {
                    deliver_worker(result, &mut completions, &mut ready)?;
                }
            } else {
                driver.wait(timeout)?;
            }
        } else if !completions.is_empty() {
            if let Some(result) = workers.as_ref().unwrap().wait(timeout)? {
                deliver_worker(result, &mut completions, &mut ready)?;
            }
        } else if let Some((&(deadline, _), _)) = timers.first_key_value() {
            std::thread::sleep(deadline.saturating_duration_since(Instant::now()));
        } else {
            return Ok(());
        }
    }
}

fn deliver_worker(
    (id, result): workers::Finished,
    completions: &mut BTreeMap<u64, Completion>,
    ready: &mut VecDeque<Phase>,
) -> io::Result<()> {
    let result = result.map_err(|_| io::Error::other("native worker panicked"))?;
    let done = completions
        .remove(&id)
        .ok_or_else(|| io::Error::other("unknown worker completion"))?;
    ready.push_back(Box::new(move || done(result)));
    Ok(())
}

pub fn root<T: 'static>(start: impl FnOnce(Box<dyn FnOnce(T) -> Step>) -> Step + 'static) -> T {
    root_with_driver(start, &mut NoIo).expect("portable continuation driver failed")
}

pub fn root_with_driver<T: 'static>(
    start: impl FnOnce(Box<dyn FnOnce(T) -> Step>) -> Step + 'static,
    driver: &mut impl Driver,
) -> io::Result<T> {
    let result = std::rc::Rc::new(std::cell::RefCell::new(None));
    let output = result.clone();
    run_with_driver(
        [Box::new(move || {
            start(Box::new(move |value| {
                assert!(output.replace(Some(value)).is_none());
                Step::Complete
            }))
        }) as Phase],
        driver,
    )?;
    let value = result
        .borrow_mut()
        .take()
        .ok_or_else(|| io::Error::other("root did not complete"));
    value
}
