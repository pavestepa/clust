#![cfg(target_os = "linux")]
use clust_runtime::{
    continuation::{self, CancelToken, Driver, Fd, IoRequest, Phase, Step, Transfer},
    uring::{self, tcp, UringDriver},
};
use std::{
    cell::Cell,
    collections::VecDeque,
    io::{Read, Write},
    net::{TcpListener, TcpStream},
    os::fd::OwnedFd,
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};

fn listener() -> (Fd, std::net::SocketAddr) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    (Arc::new(OwnedFd::from(listener)), address)
}

#[test]
#[ignore = "requires a Linux kernel permitting io_uring; run the dedicated integration target"]
fn native_connect_keeps_the_encoded_address_until_completion() {
    use std::os::fd::FromRawFd;
    let mut driver = UringDriver::new(4).unwrap();
    let (listener, address) = listener();
    let accepted = Rc::new(Cell::new(false));
    let connected = Rc::new(Cell::new(false));
    let observed = accepted.clone();
    let accept: Phase = Box::new(move || {
        IoRequest::accept(listener, move |result| {
            drop(result.unwrap());
            observed.set(true);
            Step::Complete
        })
    });
    let observed = connected.clone();
    let connect: Phase = Box::new(move || {
        clust_runtime::io::socket::connect(
            [127, 0, 0, 1],
            address.port(),
            CancelToken::default(),
            move |fd| {
                assert!(fd >= 0, "connect status {fd}");
                // SAFETY: the successful private adapter transfers one descriptor.
                drop(unsafe { OwnedFd::from_raw_fd(fd) });
                observed.set(true);
                Step::Complete
            },
        )
    });
    continuation::run_with_driver([accept, connect], &mut driver).unwrap();
    assert!(accepted.get() && connected.get());
    assert!(!driver.pending());
}

#[test]
#[ignore = "requires a Linux kernel permitting io_uring; run the dedicated integration target"]
fn task_cancellation_drains_only_matching_kernel_requests() {
    let mut driver = UringDriver::new(4).unwrap();
    let (reader, _writer) = std::os::unix::net::UnixStream::pair().unwrap();
    let (other, mut writer) = std::os::unix::net::UnixStream::pair().unwrap();
    let token = CancelToken::default();
    let cancelled = Rc::new(Cell::new(0));
    let completed = Rc::new(Cell::new(false));
    let observed = cancelled.clone();
    let request_token = token.clone();
    let first: Phase = Box::new(move || {
        IoRequest::buffer(
            Arc::new(OwnedFd::from(reader)),
            vec![7; 4].into_boxed_slice(),
            0..4,
            Transfer::Receive,
            move |result| {
                assert_eq!(
                    result.result.unwrap_err().raw_os_error(),
                    Some(rustix::io::Errno::CANCELED.raw_os_error())
                );
                assert_eq!(&*result.buffer, &[7; 4]);
                observed.set(observed.get() + 1);
                Step::Complete
            },
        )
        .with_cancel(request_token)
    });
    let observed = completed.clone();
    let second: Phase = Box::new(move || {
        IoRequest::buffer(
            Arc::new(OwnedFd::from(other)),
            vec![0; 1].into_boxed_slice(),
            0..1,
            Transfer::Receive,
            move |result| {
                assert_eq!(result.result.unwrap(), 1);
                assert_eq!(&*result.buffer, b"x");
                observed.set(true);
                Step::Complete
            },
        )
    });
    let cancel: Phase = Box::new(move || {
        Step::SleepUntil(
            Instant::now() + Duration::from_millis(5),
            Box::new(move || {
                token.cancel();
                writer.write_all(b"x").unwrap();
                Step::Complete
            }),
        )
    });
    continuation::run_with_driver([first, second, cancel], &mut driver).unwrap();
    assert_eq!(cancelled.get(), 1);
    assert!(completed.get());
    assert!(!driver.pending());
}

#[test]
#[ignore = "requires a Linux kernel permitting io_uring; run the dedicated integration target"]
fn loopback_echo_and_timer_progress() {
    let mut driver =
        UringDriver::new(8).expect("Linux io_uring is required for this integration test");
    let (listener, address) = listener();
    let (signal, proceed) = std::sync::mpsc::channel();
    let client = std::thread::spawn(move || {
        let mut stream = TcpStream::connect(address).unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        stream.write_all(b"abc").unwrap();
        proceed
            .recv_timeout(Duration::from_secs(5))
            .expect("timer must progress during I/O");
        stream.write_all(b"def").unwrap();
        let mut result = [0; 6];
        stream.read_exact(&mut result).unwrap();
        assert_eq!(&result, b"abcdef");
    });
    let timer = Rc::new(Cell::new(false));
    let fired = timer.clone();
    let observed = timer.clone();
    let wait: Phase = Box::new(move || {
        Step::SleepUntil(
            Instant::now() + Duration::from_millis(1),
            Box::new(move || {
                fired.set(true);
                signal.send(()).unwrap();
                Step::Complete
            }),
        )
    });
    let echo: Phase = Box::new(move || {
        IoRequest::accept(listener, move |fd| {
            let fd = Arc::new(fd.unwrap());
            tcp::receive_exact(fd.clone(), vec![0; 6].into_boxed_slice(), move |read| {
                assert_eq!(read.result.unwrap(), 6);
                assert!(observed.get());
                tcp::send_all(fd, read.buffer, |write| {
                    assert_eq!(write.result.unwrap(), 6);
                    Step::Complete
                })
            })
        })
    });
    continuation::run_with_driver([echo, wait], &mut driver).unwrap();
    assert!(timer.get());
    client.join().unwrap();
}

#[test]
#[ignore = "requires a Linux kernel permitting io_uring; run the dedicated integration target"]
fn cancellation_drains_original_completion_and_returns_buffer() {
    check_cancellation_batch(2, 4);
    // Exercise two control batches and cancellation of queued admissions.
    check_cancellation_batch(64, 80);
}

fn check_cancellation_batch(entries: u32, requests: usize) {
    let mut driver = UringDriver::new(entries).expect("Linux io_uring is required for this test");
    let (reader, writer) = std::os::unix::net::UnixStream::pair().unwrap();
    let fd = Arc::new(OwnedFd::from(reader));
    let done = Rc::new(Cell::new(0));
    let mut ready = VecDeque::new();
    for _ in 0..requests {
        let observed = done.clone();
        let Step::Io(request) = IoRequest::buffer(
            fd.clone(),
            vec![7; 8].into_boxed_slice(),
            0..8,
            Transfer::Receive,
            move |completion| {
                assert_eq!(
                    completion.result.unwrap_err().raw_os_error(),
                    Some(rustix::io::Errno::CANCELED.raw_os_error())
                );
                assert_eq!(&*completion.buffer, &[7; 8]);
                observed.set(observed.get() + 1);
                Step::Complete
            },
        ) else {
            unreachable!()
        };
        driver.enqueue(request, &mut ready);
    }
    driver.poll(&mut ready).unwrap();
    driver.cancel_all(&mut ready).unwrap();
    assert!(!driver.pending());
    drop(writer);
    continuation::run(ready);
    assert_eq!(done.get(), requests);
}

#[test]
#[ignore = "requires a Linux kernel permitting io_uring; run the dedicated integration target"]
fn file_offsets_eof_and_invalid_ranges_keep_ownership() {
    let path = std::env::temp_dir().join(format!("clust-uring-{}", std::process::id()));
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(&path)
        .unwrap();
    std::fs::remove_file(path).unwrap();
    let fd = Arc::new(OwnedFd::from(file));
    let phase: Phase = Box::new(move || {
        IoRequest::buffer(
            fd.clone(),
            b"abc".to_vec().into_boxed_slice(),
            0..3,
            Transfer::WriteAt(4),
            move |write| {
                assert_eq!(write.result.unwrap(), 3);
                IoRequest::buffer(
                    fd.clone(),
                    vec![0; 5].into_boxed_slice(),
                    0..5,
                    Transfer::ReadAt(4),
                    move |read| {
                        assert_eq!(read.result.unwrap(), 3);
                        assert_eq!(&read.buffer[..3], b"abc");
                        IoRequest::buffer(
                            fd.clone(),
                            read.buffer,
                            0..5,
                            Transfer::ReadAt(7),
                            move |eof| {
                                assert_eq!(eof.result.unwrap(), 0);
                                IoRequest::buffer(
                                    fd,
                                    eof.buffer,
                                    0..6,
                                    Transfer::ReadAt(0),
                                    |invalid| {
                                        assert_eq!(
                                            invalid.result.unwrap_err().kind(),
                                            std::io::ErrorKind::InvalidInput
                                        );
                                        assert_eq!(invalid.buffer.len(), 5);
                                        Step::Complete
                                    },
                                )
                            },
                        )
                    },
                )
            },
        )
    });
    uring::run([phase], 4).unwrap();
}
