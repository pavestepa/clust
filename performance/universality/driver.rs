//! Shared timing boundary. Every linked executable gets this same driver.
use clust_runtime::io::{
    readiness::framed::{Action, Config, Owner, Service},
    Backend,
};
use std::{
    env,
    fs::{self, File},
    hint::black_box,
    io::{Read, Write},
    os::unix::net::UnixStream,
    sync::mpsc::sync_channel,
    thread,
    time::Instant,
};

type Kernel = unsafe extern "C" fn(*const u8, usize) -> u64;
extern "C" {
    fn kv(p: *const u8, n: usize) -> u64;
    fn mq(p: *const u8, n: usize) -> u64;
    fn logs(p: *const u8, n: usize) -> u64;
    fn world(p: *const u8, n: usize) -> u64;
    fn graph(p: *const u8, n: usize) -> u64;
}
const KERNELS: [Kernel; 5] = [kv, mq, logs, world, graph];

fn checked(kind: usize, data: &[u8]) -> Kernel {
    // All timed inputs and intermediate sums fit in 64 bits.
    assert!(data.len() <= 16 * 1024 * 1024);
    if kind == 4 {
        let w = |i: usize| u32::from_le_bytes(data[i * 4..i * 4 + 4].try_into().unwrap()) as usize;
        let n = w(0);
        assert!(n > 0 && w(1) < n && data.len() % 4 == 0 && n + 3 <= data.len() / 4);
        assert_eq!(w(2), 0);
        assert!((0..n).all(|i| w(i + 2) <= w(i + 3)));
        assert_eq!(n + 3 + w(n + 2), data.len() / 4);
        assert!((n + 3..data.len() / 4).all(|i| w(i) < n));
    }
    KERNELS[kind]
}

fn eval(f: Kernel, data: &[u8]) -> u64 {
    // SAFETY: immutable bytes live through the call. Graph inputs are checked
    // above. Other kernels check their frame lengths, including short tails.
    unsafe { f(data.as_ptr(), data.len()) }
}

fn verify(mut bytes: &[u8]) {
    let mut cases = 0;
    while !bytes.is_empty() {
        let kind = bytes[0] as usize;
        let n = u32::from_le_bytes(bytes[1..5].try_into().unwrap()) as usize;
        let expected = u64::from_le_bytes(bytes[5..13].try_into().unwrap());
        let data = &bytes[13..13 + n];
        assert_eq!(
            eval(checked(kind, data), data),
            expected,
            "case {cases}, kind {kind}, n={n}"
        );
        bytes = &bytes[13 + n..];
        cases += 1;
    }
    println!("{cases}");
}

struct Batch(usize);
impl Service for Batch {
    type State = ();
    fn handle(&mut self, _: &mut (), input: &[u8], output: &mut [u8]) -> Action {
        if input.len() < self.0 {
            return Action::More;
        }
        output[..8].copy_from_slice(&eval(kv, &input[..self.0]).to_le_bytes());
        Action::Reply {
            consumed: self.0,
            written: 8,
            close: false,
        }
    }
}

fn sockets(data: &[u8], reps: usize, expected: u64, fast: bool) -> u128 {
    const CLIENTS: usize = 32;
    assert!(reps > 0 && reps % CLIENTS == 0 && !data.is_empty());
    let (mut clients, servers): (Vec<_>, Vec<_>) = (0..CLIENTS)
        .map(|_| {
            let (a, b) = UnixStream::pair().unwrap();
            (a, b.into())
        })
        .unzip();
    let n = data.len();
    let server = thread::spawn(move || {
        let config = Config {
            backend: Backend::Kqueue,
            indexed: fast,
            prepare_send: fast,
        };
        Owner::new(config, servers, n, 8)
            .unwrap()
            .fuse(true)
            .run(&mut Batch(n))
            .unwrap();
    });
    let mut turn = || {
        for c in &mut clients {
            c.write_all(data).unwrap();
        }
        for c in &mut clients {
            let mut answer = [0; 8];
            c.read_exact(&mut answer).unwrap();
            assert_eq!(u64::from_le_bytes(answer), expected);
        }
    };
    turn();
    let start = Instant::now();
    for _ in 0..reps / CLIENTS {
        turn();
    }
    let elapsed = start.elapsed().as_nanos();
    drop(clients);
    server.join().unwrap();
    elapsed
}

// A bounded producer and consumer exchange eight owned batches. Each return
// is an acknowledgement. Initialization and allocation precede the timer.
fn handoff(data: &[u8], reps: usize, expected: u64, copy: bool) -> u128 {
    let (submit, receive) = sync_channel::<Box<[u8]>>(8);
    let (ack, recycle) = sync_channel(8);
    for _ in 0..8 {
        ack.send(Box::from(data)).unwrap();
    }
    let worker = thread::spawn(move || {
        for packet in receive {
            assert_eq!(eval(mq, &packet), expected);
            ack.send(packet).unwrap();
        }
    });
    let start = Instant::now();
    for _ in 0..reps {
        let buffer = recycle.recv().unwrap();
        let packet = if copy { buffer.clone() } else { buffer };
        submit.send(packet).unwrap();
    }
    drop(submit);
    worker.join().unwrap();
    start.elapsed().as_nanos()
}

fn main() {
    let args: Vec<_> = env::args().collect();
    if args[1] == "verify" {
        return verify(&fs::read(&args[2]).unwrap());
    }
    let path = &args[2];
    let kind: usize = args[3].parse().unwrap();
    let reps: usize = args[4].parse().unwrap();
    let expected: u64 = args[5].parse().unwrap();
    if args[1] == "stream" {
        // The generator ends every 4 MiB block at a record boundary.
        let mut reader = File::open(path).unwrap();
        let mut buf = vec![0; 4 << 20];
        let mut hits = 0;
        let start = Instant::now();
        for _ in 0..reps {
            reader.read_exact(&mut buf).unwrap();
            assert_eq!(buf.last(), Some(&b'\n'));
            hits += eval(logs, &buf);
        }
        let ns = start.elapsed().as_nanos();
        assert_eq!(reader.read(&mut buf).unwrap(), 0);
        assert_eq!(hits, expected);
        println!("{ns}");
        return;
    }
    let data = fs::read(path).unwrap();
    let f = checked(kind, &data);
    assert_eq!(eval(f, &data), expected);
    let ns = match args[1].as_str() {
        "cpu" => {
            let start = Instant::now();
            for _ in 0..reps {
                assert_eq!(eval(f, black_box(&data)), expected);
            }
            start.elapsed().as_nanos()
        }
        "handoff" | "copy" if kind == 1 => handoff(&data, reps, expected, args[1] == "copy"),
        "probe" => return,
        "socket" | "oneshot" if kind == 0 => sockets(&data, reps, expected, args[1] == "socket"),
        _ => panic!("invalid workload"),
    };
    println!("{ns}");
}
