// Diagnostic only. One executable, one Clust object, the same delimiter,
// framing, scheduling and client. SWITCH varies the ABI at run time, so both
// modes use the same Rust poll loop and the same dispatch instructions.
use super::*;

const COPY: u8 = 0;
const DIRECT: u8 = 1;
const SWITCH: u8 = 2;

#[inline(always)]
fn dispatch<const KIND: u8>(direct: bool, input: &[u8], output: &mut [u8]) -> Action {
    let Some(end) = delimiter(input, MARKER) else {
        return Action::More;
    };
    let data = &input[..end];
    let word = if KIND == DIRECT || (KIND == SWITCH && direct) {
        http::checksum(data, true)
    } else {
        http::ordinary_checksum(data)
    };
    output[..8].copy_from_slice(&word.to_le_bytes());
    Action::Reply {
        consumed: end + 4,
        written: 8,
        close: false,
    }
}

struct Embedded<const KIND: u8>(bool);
struct Separate<const KIND: u8>(bool);

impl<const KIND: u8> Service for Embedded<KIND> {
    type State = ();
    #[inline(always)]
    fn handle(&mut self, _: &mut (), input: &[u8], output: &mut [u8]) -> Action {
        dispatch::<KIND>(self.0, input, output)
    }
}

impl<const KIND: u8> Service for Separate<KIND> {
    type State = ();
    #[inline(never)]
    fn handle(&mut self, _: &mut (), input: &[u8], output: &mut [u8]) -> Action {
        dispatch::<KIND>(self.0, input, output)
    }
}

pub(super) fn run(backend: Backend, fds: Vec<OwnedFd>, mode: &str) {
    if matches!(mode, "count-copy" | "count-direct") {
        let config = Config {
            backend,
            indexed: true,
            prepare_send: true,
        };
        let mut owner = Owner::new(config, fds, 1024, 8).unwrap().fuse(true);
        let mut service = Separate::<SWITCH>(mode == "count-direct");
        let mut turns = 0u64;
        while owner.turn(&mut service, None).unwrap() {
            turns += 1;
        }
        eprintln!("RECORD_TURNS {turns}");
        return;
    }
    match mode {
        "inline-copy" => drive::<1024, 8>(backend, fds, &mut Embedded::<COPY>(false)),
        "inline-direct" => drive::<1024, 8>(backend, fds, &mut Embedded::<DIRECT>(true)),
        "call-copy" => drive::<1024, 8>(backend, fds, &mut Separate::<COPY>(false)),
        "call-direct" => drive::<1024, 8>(backend, fds, &mut Separate::<DIRECT>(true)),
        "switch-copy" | "switch-direct" => drive::<1024, 8>(
            backend,
            fds,
            &mut Separate::<SWITCH>(mode == "switch-direct"),
        ),
        _ => panic!("unknown record probe"),
    }
}

#[test]
#[ignore = "diagnostic timings without I/O"]
fn replay_records() {
    use std::{hint::black_box, time::Instant};
    let mut inputs = Vec::new();
    for n in [0, 7, 16, 29, 63, 128, 511] {
        let mut bytes: Vec<_> = (0..n).map(|i| ((i * 13 + 1) % 251) as u8).collect();
        let sum: u64 = bytes
            .iter()
            .enumerate()
            .map(|(i, b)| (i as u64 + 1) * u64::from(*b))
            .sum();
        bytes.extend_from_slice(&MARKER);
        inputs.push((bytes, sum));
    }
    for round in 0..=24 {
        for position in 0..2 {
            let direct = ((round + round / 2 + position) & 1) != 0;
            let mut service = Separate::<SWITCH>(black_box(direct));
            let mut output = [0; 8];
            let start = Instant::now();
            let cycles = 16_384;
            for _ in 0..cycles {
                for (bytes, sum) in &inputs {
                    let result = service.handle(&mut (), black_box(bytes), &mut output);
                    assert!(
                        matches!(result, Action::Reply { consumed, written: 8, close: false }
                                     if consumed == bytes.len())
                    );
                    assert_eq!(u64::from_le_bytes(output), *sum);
                }
            }
            let ns = start.elapsed().as_nanos();
            if round > 0 {
                println!(
                    "\nRECORD {round} {position} {direct} {} {ns}",
                    cycles * inputs.len()
                );
            }
        }
    }
}
