//! Measure one scheduler cycle on local sockets without TCP or a database.
#[cfg(target_os = "macos")]
mod bench {
    use clust_runtime::{
        continuation::{CancelToken, Fd, IoRequest, Phase, Readiness, Step, Transfer},
        io::{Backend, IoDriver},
    };
    use std::{cell::Cell, io::Write, os::unix::net::UnixStream, rc::Rc, sync::Arc, time::Instant};

    struct Lane {
        reader: Fd,
        writer: Fd,
        remaining: usize,
        active: Rc<Cell<usize>>,
        parked: CancelToken,
    }

    impl Lane {
        fn cycle(mut self, bytes: Box<[u8]>) -> Step {
            if self.remaining == 0 {
                self.active.set(self.active.get() - 1);
                if self.active.get() == 0 {
                    self.parked.cancel();
                }
                return Step::Complete;
            }
            self.remaining -= 1;
            IoRequest::wait(self.reader.clone(), Readiness::Read, move |ready| {
                ready.unwrap();
                IoRequest::buffer(
                    self.reader.clone(),
                    bytes,
                    0..1,
                    Transfer::Receive,
                    move |read| {
                        assert_eq!(read.result.unwrap(), 1);
                        assert_eq!(read.buffer[0], 42);
                        IoRequest::buffer(
                            self.writer.clone(),
                            read.buffer,
                            0..1,
                            Transfer::Send,
                            move |write| {
                                assert_eq!(write.result.unwrap(), 1);
                                self.cycle(write.buffer)
                            },
                        )
                    },
                )
            })
        }
    }

    pub fn run(lanes: usize, total: usize) {
        assert!(lanes > 0 && total > 0 && total.is_multiple_of(lanes));
        let mut driver = IoDriver::new(Backend::Kqueue, 2048).unwrap();
        let parked = CancelToken::default();
        let token = parked.clone();
        let active = Rc::new(Cell::new(lanes));
        // Retain a pending read like the benchmark server's listener.
        let (idle, _peer) = UnixStream::pair().unwrap();
        let mut phases: Vec<Phase> = vec![Box::new(move || {
            IoRequest::wait(Arc::new(idle.into()), Readiness::Read, |r| {
                assert_eq!(
                    r.unwrap_err().raw_os_error(),
                    Some(rustix::io::Errno::CANCELED.raw_os_error())
                );
                Step::Complete
            })
            .with_cancel(token)
        })];
        for _ in 0..lanes {
            let (reader, mut writer) = UnixStream::pair().unwrap();
            writer.write_all(&[42]).unwrap();
            let lane = Lane {
                reader: Arc::new(reader.into()),
                writer: Arc::new(writer.into()),
                remaining: total / lanes,
                active: active.clone(),
                parked: parked.clone(),
            };
            phases.push(Box::new(move || lane.cycle(Box::new([0]))));
        }
        let start = Instant::now();
        driver.run(phases).unwrap();
        let elapsed = start.elapsed().as_nanos();
        assert_eq!(active.get(), 0);
        println!("{lanes},{total},{elapsed}");
        #[cfg(feature = "diagnostic")]
        eprintln!("{:?}", clust_runtime::io::readiness::kqueue_counters());
    }
}

#[cfg(target_os = "macos")]
fn main() {
    let mut args = std::env::args().skip(1);
    let mut number = || {
        args.next()
            .expect("expected lanes and total cycles")
            .parse()
            .unwrap()
    };
    bench::run(number(), number());
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("This example requires macOS kqueue");
}
