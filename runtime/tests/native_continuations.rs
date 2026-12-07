use clust_runtime::continuation::{root, run, CancelToken, Phase, Step, Task};
use std::{
    cell::RefCell,
    rc::Rc,
    time::{Duration, Instant},
};

#[test]
fn parked_timer_does_not_block_ready_work() {
    let events = Rc::new(RefCell::new(Vec::new()));
    let first = events.clone();
    let second = events.clone();
    let deadline = Instant::now() + Duration::from_millis(10);
    let waiting: Phase = Box::new(move || {
        first.borrow_mut().push(1);
        Step::SleepUntil(
            deadline,
            Box::new(move || {
                assert!(Instant::now() >= deadline);
                first.borrow_mut().push(3);
                Step::Complete
            }),
        )
    });
    let ready: Phase = Box::new(move || {
        second.borrow_mut().push(2);
        Step::Complete
    });
    run([waiting, ready]);
    assert_eq!(*events.borrow(), vec![1, 2, 3]);
}

#[test]
fn typed_root_result_is_published_after_yield() {
    assert_eq!(root(|done| Step::Ready(Box::new(move || done(42u32)))), 42);
}

#[test]
fn scope_drains_many_abandoned_children_before_publishing_result() {
    use std::cell::Cell;
    fn children(
        parent: CancelToken,
        remaining: usize,
        cleaned: Rc<Cell<usize>>,
        done: Box<dyn FnOnce(usize) -> Step>,
    ) -> Step {
        if remaining == 0 {
            return done(42);
        }
        let observed = cleaned.clone();
        let next = parent.clone();
        Task::spawn(
            &parent,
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
                children(next, remaining - 1, cleaned, done)
            },
        )
    }
    let result = root(|done| {
        let cleaned = Rc::new(Cell::new(0));
        let observed = cleaned.clone();
        Task::spawn(
            &CancelToken::default(),
            move |token, done| children(token, 512, cleaned, done),
            move |task| {
                task.join(move |result| {
                    assert_eq!(observed.get(), 512);
                    done(result)
                })
            },
        )
    });
    assert_eq!(result, 42);
}

#[test]
fn ready_phases_run_once_in_fifo_order_on_the_owner_thread() {
    let events = Rc::new(RefCell::new(Vec::new()));
    let owner = std::thread::current().id();
    run((0..3).map(|task| {
        let events = events.clone();
        Box::new(move || {
            assert_eq!(std::thread::current().id(), owner);
            events.borrow_mut().push((task, 0));
            Step::Ready(Box::new(move || {
                assert_eq!(std::thread::current().id(), owner);
                events.borrow_mut().push((task, 1));
                Step::Complete
            }))
        }) as Phase
    }));
    assert_eq!(
        *events.borrow(),
        vec![(0, 0), (1, 0), (2, 0), (0, 1), (1, 1), (2, 1)]
    );
}

#[cfg(unix)]
#[test]
fn unsupported_io_returns_the_original_owned_buffer() {
    use clust_runtime::continuation::{IoRequest, Transfer};
    let (reader, _writer) = std::os::unix::net::UnixStream::pair().unwrap();
    let fd = std::sync::Arc::new(std::os::fd::OwnedFd::from(reader));
    let phase: Phase = Box::new(move || {
        IoRequest::buffer(
            fd,
            vec![7; 4].into_boxed_slice(),
            0..4,
            Transfer::Receive,
            |completion| {
                assert_eq!(
                    completion.result.unwrap_err().kind(),
                    std::io::ErrorKind::Unsupported
                );
                assert_eq!(&*completion.buffer, &[7; 4]);
                Step::Complete
            },
        )
    });
    run([phase]);
}

#[cfg(unix)]
#[test]
fn completion_driver_resumes_parked_phases_once_and_out_of_order() {
    use clust_runtime::continuation::{
        run_with_driver, BufferCompletion, Driver, IoRequest, Transfer,
    };
    use std::{collections::VecDeque, io};
    #[derive(Default)]
    struct Mock {
        waiting: Vec<IoRequest>,
        release: bool,
        waits: usize,
    }
    impl Driver for Mock {
        fn enqueue(&mut self, request: IoRequest, _: &mut VecDeque<Phase>) {
            self.waiting.push(request);
        }
        fn poll(&mut self, ready: &mut VecDeque<Phase>) -> io::Result<()> {
            if self.release {
                while let Some(request) = self.waiting.pop() {
                    let IoRequest::Buffer {
                        buffer,
                        range,
                        done,
                        ..
                    } = request
                    else {
                        unreachable!()
                    };
                    ready.push_back(Box::new(move || {
                        done(BufferCompletion {
                            result: Ok(range.len()),
                            buffer,
                        })
                    }));
                }
            }
            Ok(())
        }
        fn pending(&self) -> bool {
            !self.waiting.is_empty()
        }
        fn wait(&mut self, _: Option<Duration>) -> io::Result<()> {
            self.waits += 1;
            self.release = true;
            Ok(())
        }
    }
    let events = Rc::new(RefCell::new(Vec::new()));
    let (reader, _writer) = std::os::unix::net::UnixStream::pair().unwrap();
    let fd = std::sync::Arc::new(std::os::fd::OwnedFd::from(reader));
    let mut initial: Vec<Phase> = (1..=2)
        .map(|id| {
            let fd = fd.clone();
            let events = events.clone();
            Box::new(move || {
                IoRequest::buffer(
                    fd,
                    vec![id; 1].into_boxed_slice(),
                    0..1,
                    Transfer::Receive,
                    move |completion| {
                        assert_eq!(completion.result.unwrap(), 1);
                        assert_eq!(completion.buffer[0], id);
                        events.borrow_mut().push(id);
                        Step::Complete
                    },
                )
            }) as Phase
        })
        .collect();
    let ready = events.clone();
    initial.push(Box::new(move || {
        ready.borrow_mut().push(0);
        Step::Complete
    }));
    let mut driver = Mock::default();
    run_with_driver(initial, &mut driver).unwrap();
    assert_eq!(*events.borrow(), vec![0, 2, 1]);
    assert_eq!(driver.waits, 1);
}
