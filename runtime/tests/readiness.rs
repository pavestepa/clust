#![cfg(any(target_os = "linux", target_os = "macos"))]
use clust_runtime::{
    continuation::{self, CancelToken, Driver, Fd, IoRequest, Phase, Step, Transfer},
    io::{tcp, Backend, IoDriver},
};
use std::{
    cell::Cell,
    collections::VecDeque,
    io::{Read, Write},
    net::{TcpListener, TcpStream},
    os::{fd::OwnedFd, unix::net::UnixStream},
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};

fn backends() -> Vec<Backend> {
    #[cfg(target_os = "linux")]
    {
        vec![Backend::Epoll, Backend::Poll]
    }
    #[cfg(target_os = "macos")]
    {
        vec![Backend::Kqueue, Backend::Poll]
    }
}

#[test]
fn task_cancellation_removes_only_its_waiting_socket_requests() {
    for backend in backends() {
        let mut driver = IoDriver::new(backend, 8).unwrap();
        let (reader, mut writer) = UnixStream::pair().unwrap();
        let fd = Arc::new(OwnedFd::from(reader));
        let token = CancelToken::default();
        let cancelled = Rc::new(Cell::new(0));
        let received = Rc::new(Cell::new(false));
        let mut phases: Vec<Phase> = Vec::new();
        for _ in 0..2 {
            let fd = fd.clone();
            let token = token.clone();
            let cancelled = cancelled.clone();
            phases.push(Box::new(move || {
                IoRequest::buffer(
                    fd,
                    vec![7; 4].into_boxed_slice(),
                    0..4,
                    Transfer::Receive,
                    move |result| {
                        assert_eq!(
                            result.result.unwrap_err().raw_os_error(),
                            Some(rustix::io::Errno::CANCELED.raw_os_error())
                        );
                        assert_eq!(&*result.buffer, &[7; 4]);
                        cancelled.set(cancelled.get() + 1);
                        Step::Complete
                    },
                )
                .with_cancel(token)
            }));
        }
        let observed = received.clone();
        phases.push(Box::new(move || {
            IoRequest::buffer(
                fd,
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
        }));
        let observed = cancelled.clone();
        phases.push(Box::new(move || {
            Step::SleepUntil(
                Instant::now() + Duration::from_millis(5),
                Box::new(move || {
                    token.cancel();
                    Step::SleepUntil(
                        Instant::now() + Duration::from_millis(5),
                        Box::new(move || {
                            assert_eq!(observed.get(), 2);
                            writer.write_all(b"x").unwrap();
                            Step::Complete
                        }),
                    )
                }),
            )
        }));
        driver.run(phases).unwrap();
        assert_eq!(cancelled.get(), 2);
        assert!(received.get());
        assert!(!driver.pending());
    }
}

#[test]
fn auto_selects_available_platform_driver() {
    let auto = IoDriver::new(Backend::Auto, 8).unwrap();
    #[cfg(target_os = "linux")]
    match IoDriver::new(Backend::Uring, 8) {
        Ok(_) => {
            assert_eq!(auto.backend(), Backend::Uring);
            assert!(auto.fallback_reason().is_none());
        }
        Err(_) => {
            assert_eq!(auto.backend(), Backend::Epoll);
            assert!(auto.fallback_reason().is_some());
        }
    }
    #[cfg(target_os = "macos")]
    match IoDriver::new(Backend::Kqueue, 8) {
        Ok(_) => {
            assert_eq!(auto.backend(), Backend::Kqueue);
            assert!(auto.fallback_reason().is_none());
        }
        Err(_) => {
            assert_eq!(auto.backend(), Backend::Poll);
            assert!(auto.fallback_reason().is_some());
        }
    }
    assert!(IoDriver::new(Backend::Auto, 3).is_err());
}

#[test]
fn native_connect_accept_transfers_one_descriptor_per_side() {
    use std::os::fd::FromRawFd;
    for backend in backends() {
        let mut driver = IoDriver::new(backend, 8).unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let accepted = Rc::new(Cell::new(false));
        let connected = Rc::new(Cell::new(false));
        let observed = accepted.clone();
        let accept: Phase = Box::new(move || {
            IoRequest::accept(Arc::new(OwnedFd::from(listener)), move |result| {
                drop(result.unwrap());
                observed.set(true);
                Step::Complete
            })
        });
        let observed = connected.clone();
        let connect: Phase = Box::new(move || {
            clust_runtime::io::socket::connect(
                [127, 0, 0, 1],
                port,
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
        driver.run([accept, connect]).unwrap();
        assert!(accepted.get() && connected.get());
        assert!(!driver.pending());
    }
}

#[test]
fn tcp_partial_echo_multiple_accepts_and_timer() {
    for backend in backends().into_iter().chain([Backend::Auto]) {
        let mut driver = IoDriver::new(backend, 8).unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let listener = Arc::new(OwnedFd::from(listener));
        let (signal, proceed) = std::sync::mpsc::channel();
        let timer = Rc::new(Cell::new(false));
        let client = std::thread::spawn(move || {
            let mut first = TcpStream::connect(address).unwrap();
            let mut second = TcpStream::connect(address).unwrap();
            for stream in [&mut first, &mut second] {
                stream
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                stream.write_all(b"abc").unwrap();
            }
            proceed.recv_timeout(Duration::from_secs(5)).unwrap();
            for stream in [&mut first, &mut second] {
                stream.write_all(b"def").unwrap();
                let mut echo = [0; 6];
                stream.read_exact(&mut echo).unwrap();
                assert_eq!(&echo, b"abcdef");
            }
        });
        let mut phases: Vec<Phase> = (0..2)
            .map(|_| {
                let fd = listener.clone();
                let timer = timer.clone();
                Box::new(move || {
                    IoRequest::accept(fd, move |accepted| {
                        let fd = Arc::new(accepted.unwrap());
                        tcp::receive_exact(fd.clone(), vec![0; 6].into_boxed_slice(), move |read| {
                            assert!(timer.get());
                            assert_eq!(read.result.unwrap(), 6);
                            tcp::send_all(fd, read.buffer, |write| {
                                assert_eq!(write.result.unwrap(), 6);
                                Step::Complete
                            })
                        })
                    })
                }) as Phase
            })
            .collect();
        phases.push(Box::new(move || {
            Step::SleepUntil(
                Instant::now() + Duration::from_millis(10),
                Box::new(move || {
                    timer.set(true);
                    signal.send(()).unwrap();
                    Step::Complete
                }),
            )
        }));
        driver.run(phases).unwrap();
        client.join().unwrap();
        assert!(!driver.pending());
    }
}

#[test]
fn socket_read_and_write_interests_progress_independently() {
    for backend in backends() {
        let (socket, mut peer) = UnixStream::pair().unwrap();
        let fd = Arc::new(OwnedFd::from(socket));
        peer.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let thread = std::thread::spawn(move || {
            let mut byte = [0];
            peer.read_exact(&mut byte).unwrap();
            assert_eq!(byte, [9]);
            peer.write_all(&[8]).unwrap();
        });
        let receiver = fd.clone();
        let receive: Phase = Box::new(move || {
            IoRequest::buffer(
                receiver,
                vec![0].into_boxed_slice(),
                0..1,
                Transfer::Receive,
                |result| {
                    assert_eq!(result.result.unwrap(), 1);
                    assert_eq!(&*result.buffer, &[8]);
                    Step::Complete
                },
            )
        });
        let send: Phase = Box::new(move || {
            IoRequest::buffer(
                fd,
                vec![9].into_boxed_slice(),
                0..1,
                Transfer::Send,
                |result| {
                    assert_eq!(result.result.unwrap(), 1);
                    Step::Complete
                },
            )
        });
        IoDriver::new(backend, 8)
            .unwrap()
            .run([receive, send])
            .unwrap();
        thread.join().unwrap();
    }
}

#[test]
fn bounded_socket_send_retries_short_transfers_without_duplication() {
    for backend in backends() {
        let (socket, mut peer) = UnixStream::pair().unwrap();
        let fd = Arc::new(OwnedFd::from(socket));
        rustix::net::sockopt::set_socket_send_buffer_size(&*fd, 4096).unwrap();
        peer.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let data = (0..262_144)
            .map(|index| (index % 251) as u8)
            .collect::<Vec<_>>();
        let expected = data.clone();
        let (signal, proceed) = std::sync::mpsc::channel();
        let reader = std::thread::spawn(move || {
            proceed.recv_timeout(Duration::from_secs(5)).unwrap();
            let mut received = vec![0; expected.len()];
            peer.read_exact(&mut received).unwrap();
            assert_eq!(received, expected);
        });
        let timer = Rc::new(Cell::new(false));
        let observed = timer.clone();
        let send: Phase = Box::new(move || {
            tcp::send_all(fd, data.into_boxed_slice(), move |result| {
                assert!(observed.get());
                assert_eq!(result.result.unwrap(), 262_144);
                Step::Complete
            })
        });
        let wake: Phase = Box::new(move || {
            Step::SleepUntil(
                Instant::now() + Duration::from_millis(5),
                Box::new(move || {
                    timer.set(true);
                    signal.send(()).unwrap();
                    Step::Complete
                }),
            )
        });
        IoDriver::new(backend, 8)
            .unwrap()
            .run([send, wake])
            .unwrap();
        reader.join().unwrap();
    }
}

#[test]
fn file_worker_returns_owned_buffers_and_eof() {
    for backend in backends() {
        let path = std::env::temp_dir().join(format!(
            "clust-readiness-{}-{backend:?}",
            std::process::id()
        ));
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
        IoDriver::new(backend, 8).unwrap().run([phase]).unwrap();
    }
}

#[test]
fn cancellation_and_admission_return_each_buffer_once() {
    for backend in backends() {
        let mut driver = IoDriver::new(backend, 2).unwrap();
        let (reader, _writer) = UnixStream::pair().unwrap();
        let fd: Fd = Arc::new(OwnedFd::from(reader));
        let callbacks = Rc::new(Cell::new(0));
        let mut ready = VecDeque::new();
        for index in 0..18 {
            let observed = callbacks.clone();
            let Step::Io(request) = IoRequest::buffer(
                fd.clone(),
                vec![index; 2].into_boxed_slice(),
                0..2,
                Transfer::Receive,
                move |result| {
                    let error = result.result.unwrap_err();
                    if index < 16 {
                        assert_eq!(
                            error.raw_os_error(),
                            Some(rustix::io::Errno::CANCELED.raw_os_error())
                        );
                    } else {
                        assert_eq!(error.kind(), std::io::ErrorKind::WouldBlock);
                    }
                    assert_eq!(&*result.buffer, &[index; 2]);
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
        continuation::run(ready);
        assert_eq!(callbacks.get(), 18);
    }
}

#[test]
fn library_socket_readiness_does_not_consume_protocol_bytes() {
    use clust_runtime::continuation::Readiness;
    for backend in backends() {
        let mut driver = IoDriver::new(backend, 8).unwrap();
        let (mut reader, mut writer) = UnixStream::pair().unwrap();
        let read = Arc::new(OwnedFd::from(reader.try_clone().unwrap()));
        let write = Arc::new(OwnedFd::from(writer.try_clone().unwrap()));
        let woke = Rc::new(Cell::new(false));
        let check = woke.clone();
        let mut phases: Vec<Phase> = vec![];
        let token = CancelToken::default();
        let cancelled = token.clone();
        let other = read.clone();
        phases.push(Box::new(move || {
            IoRequest::wait(other, Readiness::Read, |r| {
                assert_eq!(
                    r.unwrap_err().raw_os_error(),
                    Some(rustix::io::Errno::CANCELED.raw_os_error())
                );
                Step::Complete
            })
            .with_cancel(cancelled)
        }));
        phases.push(Box::new(move || {
            IoRequest::wait(read, Readiness::Read, move |r| {
                r.unwrap();
                let mut bytes = [0; 4];
                reader.read_exact(&mut bytes).unwrap();
                assert_eq!(&bytes, b"data");
                check.set(true);
                Step::Complete
            })
        }));
        phases.push(Box::new(move || {
            IoRequest::wait(write, Readiness::Write, move |r| {
                r.unwrap();
                token.cancel();
                writer.write_all(b"data").unwrap();
                Step::Complete
            })
        }));
        driver.run(phases).unwrap();
        assert!(woke.get());
    }
}

fn enqueue_step(driver: &mut IoDriver, ready: &mut VecDeque<Phase>, step: Step) {
    let Step::Io(request) = step else {
        panic!("expected socket operation")
    };
    driver.enqueue(request, ready);
}

#[test]
fn readiness_rearms_after_partial_queue_and_keeps_socket_flags() {
    use clust_runtime::continuation::Readiness;
    for backend in backends() {
        let (reader, mut peer) = UnixStream::pair().unwrap();
        let fd = Arc::new(OwnedFd::from(reader));
        let flags = rustix::fs::fcntl_getfl(&*fd).unwrap();
        let mut driver = IoDriver::new(backend, 16).unwrap();
        let mut ready = VecDeque::new();
        // Keep the byte unread. Each notification handles at most 16 waiters.
        peer.write_all(&[1]).unwrap();
        for _ in 0..41 {
            enqueue_step(
                &mut driver,
                &mut ready,
                IoRequest::wait(fd.clone(), Readiness::Read, |r| {
                    r.unwrap();
                    Step::Complete
                }),
            );
        }
        driver.poll(&mut ready).unwrap();
        for count in [16, 32, 41] {
            driver.wait(Some(Duration::from_secs(1))).unwrap();
            driver.poll(&mut ready).unwrap();
            assert_eq!(ready.len(), count);
        }
        assert!(!driver.pending());
        assert_eq!(rustix::fs::fcntl_getfl(&*fd).unwrap(), flags);
        continuation::run(ready);
    }
}

#[test]
fn cancel_before_submission_and_after_delivery_preserves_other_direction() {
    use clust_runtime::continuation::Readiness;
    for backend in backends() {
        for delivered in [false, true] {
            let (socket, mut peer) = UnixStream::pair().unwrap();
            let fd = Arc::new(OwnedFd::from(socket));
            let token = CancelToken::default();
            let mut driver = IoDriver::new(backend, 8).unwrap();
            let mut ready = VecDeque::new();
            peer.write_all(&[42]).unwrap();
            enqueue_step(
                &mut driver,
                &mut ready,
                IoRequest::wait(fd.clone(), Readiness::Read, |r| {
                    assert_eq!(
                        r.unwrap_err().raw_os_error(),
                        Some(rustix::io::Errno::CANCELED.raw_os_error())
                    );
                    Step::Complete
                })
                .with_cancel(token.clone()),
            );
            enqueue_step(
                &mut driver,
                &mut ready,
                IoRequest::wait(fd.clone(), Readiness::Write, |r| {
                    r.unwrap();
                    Step::Complete
                }),
            );
            driver.poll(&mut ready).unwrap();
            if delivered {
                driver.wait(Some(Duration::from_secs(1))).unwrap();
            }
            token.cancel();
            driver.cancel_requested(&mut ready).unwrap();
            driver.poll(&mut ready).unwrap();
            if driver.pending() {
                driver.wait(Some(Duration::from_secs(1))).unwrap();
                driver.poll(&mut ready).unwrap();
            }
            assert_eq!(ready.len(), 2);
            assert!(!driver.pending());
            continuation::run(ready);
            // Reuse the same descriptor with a fresh registration.
            let mut ready = VecDeque::new();
            enqueue_step(
                &mut driver,
                &mut ready,
                IoRequest::wait(fd, Readiness::Read, |r| {
                    r.unwrap();
                    Step::Complete
                }),
            );
            driver.poll(&mut ready).unwrap();
            driver.wait(Some(Duration::from_secs(1))).unwrap();
            driver.poll(&mut ready).unwrap();
            assert_eq!(ready.len(), 1);
            continuation::run(ready);
        }
    }
}

#[test]
fn immediate_transfers_cannot_starve_a_ready_socket() {
    use clust_runtime::continuation::Readiness;
    for backend in backends() {
        let (reader, mut peer) = UnixStream::pair().unwrap();
        let (writer, _sink) = UnixStream::pair().unwrap();
        let fd = Arc::new(OwnedFd::from(writer));
        let mut driver = IoDriver::new(backend, 16).unwrap();
        let mut ready = VecDeque::new();
        let seen = Rc::new(Cell::new(false));
        let mark = seen.clone();
        enqueue_step(
            &mut driver,
            &mut ready,
            IoRequest::wait(Arc::new(reader.into()), Readiness::Read, move |r| {
                r.unwrap();
                mark.set(true);
                Step::Complete
            }),
        );
        driver.poll(&mut ready).unwrap();
        peer.write_all(&[1]).unwrap();
        for _ in 0..65 {
            enqueue_step(
                &mut driver,
                &mut ready,
                IoRequest::buffer(fd.clone(), Box::new([1]), 0..1, Transfer::Send, |c| {
                    assert_eq!(c.result.unwrap(), 1);
                    Step::Complete
                }),
            );
            driver.poll(&mut ready).unwrap();
            continuation::run(ready.drain(..));
            if seen.get() {
                break;
            }
        }
        assert!(seen.get());
        assert!(!driver.pending());
    }
}

#[cfg(all(target_os = "macos", feature = "diagnostic"))]
#[test]
fn kqueue_submits_ready_filters_together_without_per_socket_deletes() {
    use clust_runtime::{continuation::Readiness, io::readiness::kqueue_counters};
    let mut driver = IoDriver::new(Backend::Kqueue, 16).unwrap();
    let mut phases: Vec<Phase> = Vec::new();
    let mut peers = Vec::new();
    for _ in 0..16 {
        let (reader, mut peer) = UnixStream::pair().unwrap();
        peer.write_all(&[1]).unwrap();
        peers.push(peer);
        phases.push(Box::new(move || {
            IoRequest::wait(Arc::new(reader.into()), Readiness::Read, |r| {
                r.unwrap();
                Step::Complete
            })
        }));
    }
    let before = kqueue_counters();
    driver.run(phases).unwrap();
    let after = kqueue_counters();
    assert_eq!(after.additions - before.additions, 16);
    assert_eq!(after.deletions, before.deletions);
    assert!(after.calls - before.calls < 16);
}
