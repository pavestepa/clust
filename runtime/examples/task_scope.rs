//! Reproducible owner-local task lifecycle probe. No I/O or generated Clust
//! code; the two workloads measure different task policies, not equivalent work.
use clust_runtime::continuation::{root, CancelToken, Step, Task};
use std::{
    cell::Cell,
    hint::black_box,
    rc::Rc,
    time::{Duration, Instant},
};

const TASKS: usize = 4096;
type Done = Box<dyn FnOnce(usize) -> Step>;

fn join_all(mut tasks: Vec<Task<usize>>, total: usize, done: Done) -> Step {
    match tasks.pop() {
        Some(task) => task.join(move |value| join_all(tasks, total + value, done)),
        None => done(total),
    }
}

fn spawn_all(scope: CancelToken, mut tasks: Vec<Task<usize>>, done: Done) -> Step {
    if tasks.len() == TASKS {
        return join_all(tasks, 0, done);
    }
    let value = tasks.len() + 1;
    let next = scope.clone();
    Task::spawn(
        &scope,
        move |_, done| done(value),
        move |task| {
            tasks.push(task);
            spawn_all(next, tasks, done)
        },
    )
}

fn joined() -> usize {
    root(|done| spawn_all(CancelToken::default(), Vec::with_capacity(TASKS), done))
}

fn abandon(scope: CancelToken, remaining: usize, cleaned: Rc<Cell<usize>>, done: Done) -> Step {
    if remaining == 0 {
        return done(0);
    }
    let observed = cleaned.clone();
    let next = scope.clone();
    Task::spawn(
        &scope,
        move |token, done| {
            let check = token.clone();
            Step::SleepCancelable(
                Instant::now() + Duration::from_secs(60),
                Box::new(move || {
                    assert!(check.cancelled());
                    observed.set(observed.get() + 1);
                    done(0usize)
                }),
                token,
            )
        },
        move |task| {
            drop(task);
            abandon(next, remaining - 1, cleaned, done)
        },
    )
}

fn cancelled() -> usize {
    root(|done| {
        let cleaned = Rc::new(Cell::new(0));
        let observed = cleaned.clone();
        Task::spawn(
            &CancelToken::default(),
            move |scope, done| abandon(scope, TASKS, cleaned, done),
            move |task| task.join(move |_| done(observed.get())),
        )
    })
}

fn measure(name: &str, work: fn() -> usize, expected: usize) {
    assert_eq!(black_box(work()), expected);
    let mut samples = Vec::new();
    for _ in 0..7 {
        let start = Instant::now();
        assert_eq!(black_box(work()), expected);
        samples.push(start.elapsed());
    }
    samples.sort();
    println!(
        "{name}: median {:.3} ms ({:.1} ns/task), range {:.3}–{:.3} ms",
        samples[3].as_secs_f64() * 1000.0,
        samples[3].as_secs_f64() * 1e9 / TASKS as f64,
        samples[0].as_secs_f64() * 1000.0,
        samples[6].as_secs_f64() * 1000.0
    );
}

fn main() {
    measure("spawn and join", joined, TASKS * (TASKS + 1) / 2);
    measure("abandoned children and scope drain", cancelled, TASKS);
}
