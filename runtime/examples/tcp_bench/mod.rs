use clust_runtime::{
    continuation::{Fd, IoRequest, Phase, Step},
    io::{tcp, Backend, IoDriver},
    tokio_support::spawn,
};
use std::{
    io::{self, Read, Write},
    net::{SocketAddr, TcpListener, TcpStream},
    os::fd::OwnedFd,
    sync::{Arc, Barrier},
    time::{Duration, Instant},
};

const CLIENTS: usize = 16;
const MESSAGES: usize = 256;
const PAYLOAD: usize = 128;
const ROUNDS: usize = 5;

fn echo(fd: Fd, buffer: Box<[u8]>, remaining: usize) -> Step {
    if remaining == 0 {
        return Step::Complete;
    }
    tcp::receive_exact(fd.clone(), buffer, move |read| {
        assert_eq!(read.result.expect("native receive"), PAYLOAD);
        tcp::send_all(fd.clone(), read.buffer, move |write| {
            assert_eq!(write.result.expect("native send"), PAYLOAD);
            echo(fd, write.buffer, remaining - 1)
        })
    })
}

fn native(listener: TcpListener, driver: &mut IoDriver) -> io::Result<()> {
    let listener = Arc::new(OwnedFd::from(listener));
    driver.run((0..CLIENTS).map(|_| {
        let listener = listener.clone();
        Box::new(move || {
            IoRequest::accept(listener, |result| {
                let fd = Arc::new(result.expect("native accept"));
                rustix::net::sockopt::set_tcp_nodelay(&*fd, true).expect("native TCP_NODELAY");
                echo(fd, vec![0; PAYLOAD].into_boxed_slice(), MESSAGES)
            })
        }) as Phase
    }))
}

fn tokio(listener: TcpListener, runtime: &clust_tokio::runtime::Runtime) -> io::Result<()> {
    listener.set_nonblocking(true)?;
    runtime.block_on(async move {
        use clust_tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = clust_tokio::net::TcpListener::from_std(listener)?;
        let mut tasks = Vec::new();
        for _ in 0..CLIENTS {
            let (mut socket, _) = listener.accept().await?;
            socket.set_nodelay(true)?;
            tasks.push(spawn(async move {
                let mut buffer = vec![0; PAYLOAD];
                for _ in 0..MESSAGES {
                    socket.read_exact(&mut buffer).await?;
                    socket.write_all(&buffer).await?;
                }
                Ok::<_, io::Error>(())
            }));
        }
        for task in tasks {
            task.join().await?;
        }
        Ok(())
    })
}

fn client(address: SocketAddr, barrier: Arc<Barrier>, id: usize) -> Vec<Duration> {
    barrier.wait();
    let mut stream = TcpStream::connect_timeout(&address, Duration::from_secs(10)).unwrap();
    stream.set_nodelay(true).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(10)))
        .unwrap();
    stream
        .set_write_timeout(Some(Duration::from_secs(10)))
        .unwrap();
    let mut input = [0u8; PAYLOAD];
    let mut output = [0u8; PAYLOAD];
    let mut latencies = Vec::with_capacity(MESSAGES);
    for message in 0..MESSAGES {
        input.fill((id.wrapping_add(message) % 256) as u8);
        let start = Instant::now();
        stream.write_all(&input).unwrap();
        stream.read_exact(&mut output).unwrap();
        latencies.push(start.elapsed());
        assert_eq!(input, output);
    }
    latencies
}

fn measure(
    server: impl FnOnce(TcpListener) -> io::Result<()>,
) -> io::Result<(Duration, Vec<Duration>)> {
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let address = listener.local_addr()?;
    let barrier = Arc::new(Barrier::new(CLIENTS + 1));
    let clients: Vec<_> = (0..CLIENTS)
        .map(|id| {
            let barrier = barrier.clone();
            std::thread::spawn(move || client(address, barrier, id))
        })
        .collect();
    let start = Instant::now();
    barrier.wait();
    server(listener)?;
    let samples: Vec<_> = clients
        .into_iter()
        .flat_map(|client| client.join().unwrap())
        .collect();
    assert_eq!(samples.len(), CLIENTS * MESSAGES);
    Ok((start.elapsed(), samples))
}

fn percentiles(label: &str, mut samples: Vec<Duration>) {
    samples.sort_unstable();
    let micros = |percentile: usize| {
        samples[(samples.len() - 1) * percentile / 100].as_secs_f64() * 1_000_000.0
    };
    println!(
        "{label} round-trip latency: p50={:.1} us, p95={:.1} us, p99={:.1} us",
        micros(50),
        micros(95),
        micros(99)
    );
}

struct Samples {
    label: String,
    native: Option<IoDriver>,
    times: Vec<Duration>,
    latencies: Vec<Duration>,
}
impl Samples {
    fn new(label: String, native: Option<IoDriver>) -> Self {
        Self {
            label,
            native,
            times: Vec::new(),
            latencies: Vec::new(),
        }
    }
    fn measure(
        &mut self,
        runtime: &clust_tokio::runtime::Runtime,
    ) -> io::Result<(Duration, Vec<Duration>)> {
        match &mut self.native {
            Some(driver) => measure(|listener| native(listener, driver)),
            None => measure(|listener| tokio(listener, runtime)),
        }
    }
}

pub fn run(args: &[String]) -> io::Result<()> {
    let choices = match args {
        [] => {
            #[cfg(target_os = "linux")]
            {
                vec![Backend::Auto, Backend::Epoll]
            }
            #[cfg(target_os = "macos")]
            {
                vec![Backend::Kqueue, Backend::Poll]
            }
        }
        [flag] if flag == "--tokio-only" => vec![],
        [flag] if flag == "--auto" => vec![Backend::Auto],
        [flag] if flag == "--poll" => vec![Backend::Poll],
        #[cfg(target_os = "linux")]
        [flag] if flag == "--epoll" => vec![Backend::Epoll],
        #[cfg(target_os = "linux")]
        [flag] if flag == "--uring" => vec![Backend::Uring],
        #[cfg(target_os = "macos")]
        [flag] if flag == "--kqueue" => vec![Backend::Kqueue],
        _ => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "usage: compare_tcp [--auto|--epoll|--uring|--kqueue|--poll|--tokio-only]",
            ))
        }
    };
    let mut samples: Vec<Samples> = Vec::new();
    for choice in choices {
        let driver = IoDriver::new(choice, 256)?;
        if let Some(reason) = driver.fallback_reason() {
            println!(
                "preferred I/O backend unavailable ({reason}); selected {:?}",
                driver.backend()
            );
        }
        if samples.iter().any(|sample| {
            sample
                .native
                .as_ref()
                .is_some_and(|existing| existing.backend() == driver.backend())
        }) {
            continue;
        }
        samples.push(Samples::new(
            format!("native {:?}", driver.backend()),
            Some(driver),
        ));
    }
    let runtime = clust_tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_io()
        .build()?;
    samples.push(Samples::new("old Tokio".into(), None));
    for sample in &mut samples {
        sample.measure(&runtime)?;
    }
    for round in 0..ROUNDS {
        let count = samples.len();
        for offset in 0..count {
            let sample = &mut samples[(round + offset) % count];
            let (time, latencies) = sample.measure(&runtime)?;
            println!(
                "round {}: {}={:.3} ms",
                round + 1,
                sample.label,
                time.as_secs_f64() * 1000.0
            );
            sample.times.push(time);
            sample.latencies.extend(latencies);
        }
    }
    println!("{CLIENTS} connections x {MESSAGES} echo messages x {PAYLOAD} bytes");
    for mut sample in samples {
        sample.times.sort();
        let elapsed = sample.times[ROUNDS / 2].as_secs_f64();
        println!(
            "{} median={:.3} ms ({:.0} msg/s)",
            sample.label,
            elapsed * 1000.0,
            (CLIENTS * MESSAGES) as f64 / elapsed
        );
        percentiles(&sample.label, sample.latencies);
    }
    Ok(())
}
