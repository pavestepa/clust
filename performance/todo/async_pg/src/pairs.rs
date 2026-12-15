//! Test-only endpoints for the two-process benchmark in socket_bench.py.
//! No listener, database credentials or network access are required.
use std::os::{fd::FromRawFd, unix::net::UnixStream};

pub fn streams() -> Vec<UnixStream> {
    let mut seen = std::collections::HashSet::new();
    let fds = std::env::var("TODO_PAIR_FDS").unwrap();
    fds.split(',')
        .map(|s| {
            let fd: i32 = s.parse().unwrap();
            assert!(fd >= 3 && seen.insert(fd));
            // SAFETY: the benchmark launcher passes one end of each distinct
            // socket via pass_fds. No Rust owner exists until this conversion.
            let socket = unsafe { UnixStream::from_raw_fd(fd) };
            socket.set_nonblocking(true).unwrap();
            socket
        })
        .collect()
}
