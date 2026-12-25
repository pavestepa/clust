//! Closed-loop workload only. One record follows a request across pool and I/O suspensions.
use clust_runtime::io::readiness::socket_completed_at;
use std::time::Instant;

#[derive(Clone, Copy)]
pub enum Stage {
    Http,
    ReceiveQueue,
    Pool,
    HandoffQueue,
    PgActive,
    PgRead,
    PgWrite,
    PgQueue,
    ReplyQueue,
    Send,
}
const COUNT: usize = Stage::Send as usize + 1;
const NAMES: [&str; COUNT] = [
    "http",
    "receive_queue",
    "pool",
    "handoff_queue",
    "pg_active",
    "pg_read",
    "pg_write",
    "pg_queue",
    "reply_queue",
    "send",
];

#[derive(Default)]
pub struct Trace {
    last: Option<Instant>,
    ns: [u64; COUNT],
    id: i32,
    ordinal: usize,
}

impl Trace {
    fn until(&mut self, stage: Stage, end: Instant) {
        if let Some(start) = self.last.replace(end) {
            self.ns[stage as usize] += end
                .checked_duration_since(start)
                .expect("non-monotonic profile boundary")
                .as_nanos() as u64;
        }
    }

    pub fn mark(&mut self, stage: Stage) {
        self.until(stage, Instant::now());
    }

    pub fn received(&mut self) {
        // Exclude the idle interval before the first bytes of a request.
        // Additional fragments belong to the same HTTP handling interval.
        let ready = socket_completed_at();
        #[cfg(test)]
        let ready = ready.or_else(|| Some(Instant::now())); // Manually completed fragments.
        self.until(Stage::Http, ready.expect("missing receive timestamp"));
        self.mark(Stage::ReceiveQueue);
    }

    pub fn submit(&mut self, id: i32) {
        self.mark(Stage::Http);
        self.id = id;
    }

    pub fn resumed(&mut self, wait: Stage) {
        self.until(
            wait,
            socket_completed_at().expect("missing database timestamp"),
        );
        self.mark(Stage::PgQueue);
    }

    pub fn sent(&mut self, recorder: &mut Recorder) {
        // The client may have the response before the send callback runs.
        self.until(
            Stage::Send,
            socket_completed_at().expect("missing send timestamp"),
        );
        recorder.rows.push((self.id, self.ordinal, self.ns));
        self.ordinal += 1;
        self.last = None;
        self.ns = [0; COUNT];
    }
}

#[derive(Default)]
pub struct Recorder {
    pub remaining: usize,
    rows: Vec<(i32, usize, [u64; COUNT])>,
}

impl Recorder {
    pub fn new(connections: usize, requests: usize) -> Self {
        Self {
            remaining: connections,
            rows: Vec::with_capacity(requests),
        }
    }

    pub fn write(&self, mut out: impl std::io::Write) -> std::io::Result<()> {
        serde_json::to_writer(&mut out, &(NAMES, &self.rows))?;
        out.flush()
    }

    #[cfg(test)]
    pub fn verify(&self, connections: usize, immediate: bool) {
        assert_eq!(self.rows.len(), connections * 7);
        let mut next = vec![0; connections];
        for &(id, ordinal, times) in &self.rows {
            let count = &mut next[id as usize - 1];
            assert_eq!(ordinal, *count);
            *count += 1;
            assert!(times.iter().sum::<u64>() > 0);
        }
        assert!(next.iter().all(|n| *n == 7));
        // A synchronous map release has no waiting job to hand off. Keep
        // positive evidence of contention on the queued control path.
        for stage in [Stage::Pool, Stage::HandoffQueue, Stage::ReplyQueue] {
            let measured = self.rows.iter().any(|r| r.2[stage as usize] > 0);
            assert_eq!(measured, !immediate, "unexpected {}", NAMES[stage as usize]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use clust_runtime::{
        continuation::{Driver, Fd, IoRequest, Readiness, Step},
        io::{Backend, IoDriver},
    };
    use std::{collections::VecDeque, io::Write, os::unix::net::UnixStream, time::Duration};

    #[test]
    fn database_wait_and_ready_queue_are_disjoint() {
        let (reader, mut writer) = UnixStream::pair().unwrap();
        let fd: Fd = std::sync::Arc::new(reader.into());
        let mut driver = IoDriver::new(Backend::Auto, 8).unwrap();
        let mut ready = VecDeque::new();
        let mut trace = Trace::default();
        trace.submit(1);
        let start = trace.last.unwrap();
        let Step::Io(request) = IoRequest::wait(fd, Readiness::Read, move |result| {
            result.unwrap();
            let observed = socket_completed_at().unwrap();
            trace.resumed(Stage::PgRead);
            assert_eq!(
                trace.ns[Stage::PgRead as usize],
                (observed - start).as_nanos() as u64
            );
            assert!(trace.ns[Stage::PgQueue as usize] >= 1_000_000);
            assert_eq!(
                trace.ns.iter().sum::<u64>(),
                (trace.last.unwrap() - start).as_nanos() as u64
            );
            Step::Complete
        }) else {
            unreachable!()
        };
        driver.enqueue(request, &mut ready);
        driver.poll(&mut ready).unwrap();
        assert!(ready.is_empty());
        writer.write_all(b"x").unwrap();
        driver.wait(Some(Duration::from_secs(1))).unwrap();
        driver.poll(&mut ready).unwrap();
        assert_eq!(ready.len(), 1);
        std::thread::sleep(Duration::from_millis(2));
        assert!(socket_completed_at().is_none());
        assert!(matches!(ready.pop_front().unwrap().run(), Step::Complete));
        assert!(socket_completed_at().is_none());
    }
}
