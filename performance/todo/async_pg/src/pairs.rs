//! Test-only endpoints for the preconnected benchmark in socket_bench.py.
//! No listener, database credentials or network access are required.
use std::os::fd::{FromRawFd, OwnedFd};

pub fn streams() -> Vec<OwnedFd> {
    let mut seen = std::collections::HashSet::new();
    let fds = std::env::var("TODO_PAIR_FDS").unwrap();
    fds.split(',')
        .map(|s| {
            let fd: i32 = s.parse().unwrap();
            assert!(fd >= 3 && seen.insert(fd));
            // SAFETY: the benchmark launcher passes one end of each distinct
            // socket via pass_fds. No Rust owner exists until this conversion.
            unsafe { OwnedFd::from_raw_fd(fd) }
        })
        .collect()
}

pub fn database() -> Option<(String, usize)> {
    std::env::var("TODO_PAIR_DATABASE").ok().map(|dsn| {
        let size = std::env::var("TODO_PAIR_POOL").unwrap().parse().unwrap();
        assert!(size > 0);
        (dsn, size)
    })
}
