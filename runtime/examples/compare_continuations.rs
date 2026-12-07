//! Compare the portable native scheduler with the existing Tokio task adapter.
//! Both execute the same number of tasks and cooperative yields on one worker.
use clust_runtime::{
    continuation::{run, Phase, Runnable, Step},
    tokio_support::spawn,
};
use std::{
    cell::Cell,
    rc::Rc,
    time::{Duration, Instant},
};

const TASKS: usize = 1024;
const YIELDS: usize = 128;
const ROUNDS: usize = 7;

struct YieldFrame {
    rounds: usize,
    result: Rc<Cell<Option<usize>>>,
}

impl Runnable for YieldFrame {
    fn run(mut self: Box<Self>) -> Step {
        if self.rounds == 0 {
            assert!(self.result.replace(Some(YIELDS)).is_none());
            Step::Complete
        } else {
            self.rounds -= 1;
            Step::Ready(self)
        }
    }
}

fn native() -> usize {
    let results: Vec<_> = (0..TASKS).map(|_| Rc::new(Cell::new(None))).collect();
    run(results.iter().map(|result| {
        Box::new(YieldFrame {
            rounds: YIELDS,
            result: result.clone(),
        }) as Phase
    }));
    results
        .iter()
        .map(|result| result.take().expect("task did not complete"))
        .sum()
}

fn tokio(runtime: &clust_tokio::runtime::Runtime) -> usize {
    runtime.block_on(async {
        let tasks: Vec<_> = (0..TASKS)
            .map(|_| {
                spawn(async {
                    for _ in 0..YIELDS {
                        clust_tokio::task::yield_now().await;
                    }
                    YIELDS
                })
            })
            .collect();
        let mut checksum = 0;
        for task in tasks {
            checksum += task.join().await;
        }
        checksum
    })
}

fn measure(operation: impl FnOnce() -> usize) -> Duration {
    let start = Instant::now();
    assert_eq!(operation(), TASKS * YIELDS);
    start.elapsed()
}

fn main() {
    let current_thread = clust_tokio::runtime::Builder::new_current_thread()
        .build()
        .unwrap();
    // The legacy Clust entry point uses the multi-thread builder. Match its
    // execution mode while restricting it to one worker for this comparison.
    let legacy = clust_tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .build()
        .unwrap();
    measure(native);
    measure(|| tokio(&current_thread));
    measure(|| tokio(&legacy));
    let mut native_times = Vec::new();
    let mut current_times = Vec::new();
    let mut legacy_times = Vec::new();
    for round in 0..ROUNDS {
        let (n, c, l) = if round % 2 == 0 {
            (
                measure(native),
                measure(|| tokio(&current_thread)),
                measure(|| tokio(&legacy)),
            )
        } else {
            let l = measure(|| tokio(&legacy));
            let c = measure(|| tokio(&current_thread));
            (measure(native), c, l)
        };
        native_times.push(n);
        current_times.push(c);
        legacy_times.push(l);
        println!(
            "round {}: native={:.3} ms, Tokio current-thread={:.3} ms, old Tokio multi-thread(1)={:.3} ms",
            round + 1,
            n.as_secs_f64() * 1000.0,
            c.as_secs_f64() * 1000.0,
            l.as_secs_f64() * 1000.0,
        );
    }
    native_times.sort();
    current_times.sort();
    legacy_times.sort();
    let n = native_times[ROUNDS / 2].as_secs_f64();
    let c = current_times[ROUNDS / 2].as_secs_f64();
    let l = legacy_times[ROUNDS / 2].as_secs_f64();
    println!("{TASKS} tasks x {YIELDS} yields; one worker; medians: native={:.3} ms, Tokio current-thread={:.3} ms, old Tokio multi-thread(1)={:.3} ms; old Tokio/native={:.3}",n*1000.0,c*1000.0,l*1000.0,l/n);
}
