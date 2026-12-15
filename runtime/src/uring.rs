//! Owner-local Linux completion driver. All kernel-visible allocations and fd
//! leases remain in the operation table until their single terminal CQE.
use crate::continuation::{self, Driver, IoRequest, Phase};
use io_uring::{opcode, squeue, types, IoUring, Probe};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    io,
    time::Duration,
};
mod operation;
pub use crate::io::tcp;

pub struct UringDriver {
    ring: IoUring,
    waiting: VecDeque<IoRequest>,
    outstanding: BTreeMap<u64, IoRequest>,
    cancellations: BTreeSet<u64>,
    cancelling_targets: BTreeSet<u64>,
    next_id: u64,
    capacity: usize,
    max_waiting: usize,
}

impl UringDriver {
    pub fn new(entries: u32) -> io::Result<Self> {
        if entries < 2 || !entries.is_power_of_two() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "io_uring entries must be a power of two greater than one",
            ));
        }
        let ring = IoUring::new(entries)?;
        let mut probe = Probe::new();
        ring.submitter().register_probe(&mut probe)?;
        if !ring.params().is_feature_nodrop()
            || !ring.params().is_feature_ext_arg()
            || ![
                opcode::PollAdd::CODE,
                opcode::Accept::CODE,
                opcode::Connect::CODE,
                opcode::Recv::CODE,
                opcode::Send::CODE,
                opcode::Read::CODE,
                opcode::Write::CODE,
                opcode::AsyncCancel::CODE,
            ]
            .iter()
            .all(|&code| probe.is_supported(code))
        {
            return Err(io::Error::new(io::ErrorKind::Unsupported,"io_uring requires NODROP, EXT_ARG, poll, accept, recv, send, read, write and cancel support"));
        }
        let capacity = entries as usize - 1; // reserve one control entry
        Ok(Self {
            ring,
            waiting: VecDeque::new(),
            outstanding: BTreeMap::new(),
            cancellations: BTreeSet::new(),
            cancelling_targets: BTreeSet::new(),
            next_id: 1,
            capacity,
            max_waiting: capacity.saturating_mul(8),
        })
    }

    fn token(next_id: &mut u64) -> u64 {
        let id = *next_id;
        *next_id = next_id
            .checked_add(1)
            .unwrap_or_else(|| std::process::abort());
        id
    }

    fn push(&mut self, entry: &squeue::Entry) -> bool {
        // SAFETY: every referenced allocation and descriptor is already in
        // outstanding; control entries contain only an operation token.
        unsafe { self.ring.submission().push(entry).is_ok() }
    }

    fn flush(&mut self) -> io::Result<()> {
        // Partial submission is allowed; never build or publish a second SQE
        // for an existing token. SQ head is synchronized by each queue borrow.
        while !self.ring.submission().is_empty() {
            match self.ring.submit() {
                Ok(0) if !self.ring.submission().is_empty() => {
                    return Err(io::Error::other("io_uring submission made no progress"))
                }
                Ok(_) => {}
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) => return Err(e),
            }
        }
        if self.ring.submission().dropped() != 0 {
            return Err(io::Error::other("io_uring dropped a submission"));
        }
        Ok(())
    }

    fn reap(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        let mut completions = self.ring.completion();
        if completions.overflow() != 0 {
            return Err(io::Error::other("io_uring completion queue overflow"));
        }
        for cqe in completions.by_ref().take(64) {
            if io_uring::cqueue::more(cqe.flags()) {
                return Err(io::Error::other("unexpected multi-shot completion"));
            }
            let id = cqe.user_data();
            if self.cancellations.remove(&id) {
                // Cancellation completion never releases the target's resources.
                let result = cqe.result();
                if result < 0
                    && result != -rustix::io::Errno::NOENT.raw_os_error()
                    && result != -rustix::io::Errno::ALREADY.raw_os_error()
                {
                    return Err(io::Error::from_raw_os_error(
                        result
                            .checked_neg()
                            .unwrap_or_else(|| std::process::abort()),
                    ));
                }
                continue;
            }
            let request = self
                .outstanding
                .remove(&id)
                .ok_or_else(|| io::Error::other("unknown or duplicate io_uring completion"))?;
            self.cancelling_targets.remove(&id);
            ready.push_back(operation::complete(request, cqe.result()));
        }
        Ok(())
    }

    fn request_cancellation(&mut self, all: bool, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        for _ in 0..self.waiting.len() {
            let request = self.waiting.pop_front().unwrap();
            if all || request.cancelled() {
                ready.push_back(request.fail(io::Error::from_raw_os_error(
                    rustix::io::Errno::CANCELED.raw_os_error(),
                )));
            } else {
                self.waiting.push_back(request);
            }
        }
        self.flush()?;
        let targets: Vec<_> = self
            .outstanding
            .iter()
            .filter_map(|(&id, request)| {
                ((all || request.cancelled()) && !self.cancelling_targets.contains(&id))
                    .then_some(id)
            })
            .collect();
        for batch in targets.chunks(self.capacity.min(32)) {
            for &target in batch {
                if !self.outstanding.contains_key(&target) {
                    continue;
                }
                let id = Self::token(&mut self.next_id);
                let entry = opcode::AsyncCancel::new(target).build().user_data(id);
                if !self.push(&entry) {
                    self.flush()?;
                    if !self.push(&entry) {
                        return Err(io::Error::other("cannot publish cancellation"));
                    }
                }
                self.cancellations.insert(id);
                self.cancelling_targets.insert(target);
            }
            self.flush()?;
            self.reap(ready)?;
        }
        Ok(())
    }
    /// Cancel every operation and drain both original and control CQEs.
    pub fn cancel_all(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.request_cancellation(true, ready)?;
        while !self.outstanding.is_empty() || !self.cancellations.is_empty() {
            self.wait(None)?;
            self.reap(ready)?;
        }
        Ok(())
    }
}

impl Driver for UringDriver {
    fn cancel_requested(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.request_cancellation(false, ready)
    }
    fn cancel_all(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        UringDriver::cancel_all(self, ready)
    }
    fn enqueue(&mut self, request: IoRequest, ready: &mut VecDeque<Phase>) {
        if request.cancelled() {
            ready.push_back(request.fail(io::Error::from_raw_os_error(
                rustix::io::Errno::CANCELED.raw_os_error(),
            )));
        } else if let Err(error) = crate::io::validate(&request) {
            ready.push_back(request.fail(error));
        } else if self.waiting.len() >= self.max_waiting {
            ready.push_back(request.fail(io::Error::new(
                io::ErrorKind::WouldBlock,
                "io_uring admission queue is full",
            )));
        } else {
            self.waiting.push_back(request);
        }
    }
    fn poll(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
        self.reap(ready)?;
        {
            let mut queue = self.ring.submission();
            let count = (queue.capacity() - queue.len())
                .min(self.capacity - self.outstanding.len())
                .min(self.waiting.len());
            for _ in 0..count {
                let id = Self::token(&mut self.next_id);
                let request = self.waiting.pop_front().unwrap();
                let retained = self.outstanding.entry(id).or_insert(request);
                let entry = operation::entry(retained).user_data(id);
                // Each SQE points into owned buffers retained through its CQE.
                // The single producer reserved capacity before entering the loop.
                unsafe { queue.push(&entry) }.expect("reserved submission capacity");
            }
        }
        self.flush()
    }
    fn pending(&self) -> bool {
        !self.waiting.is_empty() || !self.outstanding.is_empty() || !self.cancellations.is_empty()
    }
    fn wait(&mut self, timeout: Option<Duration>) -> io::Result<()> {
        let result = if let Some(duration) = timeout {
            if duration.is_zero() {
                return Ok(());
            }
            let time = types::Timespec::from(duration);
            self.ring
                .submitter()
                .submit_with_args(1, &types::SubmitArgs::new().timespec(&time))
        } else {
            self.ring.submit_and_wait(1)
        };
        match result {
            Ok(_) => Ok(()),
            Err(e)
                if e.kind() == io::ErrorKind::Interrupted
                    || e.raw_os_error() == Some(rustix::io::Errno::TIME.raw_os_error()) =>
            {
                Ok(())
            }
            Err(e) => Err(e),
        }
    }
}

impl Drop for UringDriver {
    fn drop(&mut self) {
        // A driver failure or an unexpected Rust unwind must not free memory
        // that the kernel might still access. Normal shutdown drains every CQE.
        if !self.outstanding.is_empty() || !self.cancellations.is_empty() {
            std::process::abort();
        }
    }
}

pub fn run(initial: impl IntoIterator<Item = Phase>, entries: u32) -> io::Result<()> {
    continuation::run_with_driver(initial, &mut UringDriver::new(entries)?)
}
