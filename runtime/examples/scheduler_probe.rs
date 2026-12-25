//! Rotate scheduling policies on an owner with a pending socket,
//! short CPU offloads and deadlines. Run with CLUST_WORKERS=2.
use clust_runtime::{
    continuation::{run_scheduled, IoRequest, Offload, Phase, Schedule, Step, Transfer},
    io::{Backend, IoDriver},
};
use std::{
    cell::RefCell,
    io::Write,
    os::unix::net::UnixStream,
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};

type Samples = Rc<RefCell<Vec<u128>>>;

fn job(mut peer: UnixStream, left: usize, delays: Samples) -> Step {
    let owner = std::thread::current().id();
    Step::Offload(Offload::new(
        || {
            let start = Instant::now();
            while start.elapsed() < Duration::from_micros(80) {
                std::hint::spin_loop();
            }
            Instant::now()
        },
        move |finished| {
            assert_eq!(owner, std::thread::current().id());
            delays.borrow_mut().push(finished.elapsed().as_nanos());
            if left == 1 {
                peer.write_all(&[73]).unwrap();
                Step::Complete
            } else {
                job(peer, left - 1, delays)
            }
        },
    ))
}

fn timer(left: usize, delays: Samples) -> Step {
    let deadline = Instant::now() + Duration::from_micros(250);
    Step::SleepUntil(
        deadline,
        Box::new(move || {
            delays
                .borrow_mut()
                .push(Instant::now().duration_since(deadline).as_nanos());
            if left == 1 {
                Step::Complete
            } else {
                timer(left - 1, delays)
            }
        }),
    )
}

fn busy(left: usize) -> Step {
    if left == 0 {
        return Step::Complete;
    }
    let start = Instant::now();
    while start.elapsed() < Duration::from_micros(3) {
        std::hint::spin_loop();
    }
    Step::Ready(Box::new(move || busy(left - 1)))
}

fn p99(samples: Samples, expected: usize) -> u128 {
    let mut values = samples.borrow_mut();
    assert_eq!(values.len(), expected);
    values.sort_unstable();
    values[(expected * 99).div_ceil(100) - 1]
}

fn sample(policy: Schedule, load: bool) -> (u128, u128, u128) {
    let (reader, writer) = UnixStream::pair().unwrap();
    let workers = Samples::default();
    let timers = Samples::default();
    let jobs = workers.clone();
    let deadlines = timers.clone();
    let observed = Rc::new(std::cell::Cell::new(false));
    let received = observed.clone();
    let mut initial: Vec<Phase> = vec![
        Box::new(move || {
            IoRequest::buffer(
                Arc::new(reader.into()),
                Box::new([0]),
                0..1,
                Transfer::Receive,
                move |c| {
                    assert_eq!(c.result.unwrap(), 1);
                    assert_eq!(c.buffer[0], 73);
                    received.set(true);
                    Step::Complete
                },
            )
        }),
        Box::new(move || job(writer, 96, jobs)),
        Box::new(move || timer(48, deadlines)),
    ];
    if load {
        initial.push(Box::new(|| busy(7500)));
    }
    let mut driver = IoDriver::new(Backend::Auto, 32).unwrap();
    let start = Instant::now();
    run_scheduled(initial, &mut driver, policy).unwrap();
    assert!(observed.get());
    (
        start.elapsed().as_nanos(),
        p99(workers, 96),
        p99(timers, 48),
    )
}

fn main() {
    let policies = [
        ("r2", Schedule::Standard),
        ("r5", Schedule::ShortBatch),
        ("r5wake", Schedule::WorkerWake),
        ("r5adaptive", Schedule::Adaptive),
        ("r345c", Schedule::AdaptiveIo),
    ];
    println!("round,busy,stage,elapsed_ns,worker_p99_ns,timer_p99_ns");
    for round in 0..=3 * policies.len() {
        for load in [false, true] {
            for i in 0..policies.len() {
                let (name, policy) = policies[(i + round) % policies.len()];
                let (elapsed, wake, timer) = sample(policy, load);
                if round > 0 {
                    println!("{round},{load},{name},{elapsed},{wake},{timer}");
                }
            }
        }
    }
}
