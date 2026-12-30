// Reference-only harness. Use the existing Rust file driver and validate
// each block inside the same timed interval as the Clust version.
use clust_runtime::{
    continuation::{Phase, Step},
    io::{read_file_block, IoDriver},
};
use std::{fs::File, os::fd::AsFd, time::Instant};

fn read(file: std::rc::Rc<File>, left: usize) -> Step {
    if left == 0 {
        return Step::Complete;
    }
    let next = file.clone();
    read_file_block(file.as_fd(), 0, move |n, bytes| {
        assert_eq!(n, 4096);
        assert!(bytes.iter().all(|b| *b == 42));
        read(next, left - 1)
    })
}

fn main() {
    let file = std::rc::Rc::new(File::open(std::env::args().nth(1).unwrap()).unwrap());
    let count = std::env::args().nth(2).unwrap().parse().unwrap();
    let start = Instant::now();
    let mut driver = IoDriver::from_environment(256).unwrap();
    driver
        .run([Box::new(move || read(file, count)) as Phase])
        .unwrap();
    println!("{} 0 0", start.elapsed().as_nanos());
}
