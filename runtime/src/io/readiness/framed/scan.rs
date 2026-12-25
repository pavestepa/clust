//! Compare sixteen candidate positions for an arbitrary four-byte delimiter.
//! Leave any incomplete suffix to the stream decoder.
#[inline]
pub fn find_marker(input: &[u8], marker: [u8; 4]) -> Option<usize> {
    #[cfg(all(target_arch = "aarch64", target_feature = "neon"))]
    let start = {
        use std::arch::aarch64::*;
        let mut i = 0;
        // SAFETY: NEON is enabled for this target. Each iteration has 19
        // initialized bytes remaining. The four unaligned 16-byte loads end
        // at offsets 15 through 18. The local mask has exactly 16 lanes.
        unsafe {
            let [a, b, c, d] = marker.map(|x| vdupq_n_u8(x));
            while input.len() - i >= 19 {
                let ptr = input.as_ptr().add(i);
                let ab = vandq_u8(
                    vceqq_u8(vld1q_u8(ptr), a),
                    vceqq_u8(vld1q_u8(ptr.add(1)), b),
                );
                let cd = vandq_u8(
                    vceqq_u8(vld1q_u8(ptr.add(2)), c),
                    vceqq_u8(vld1q_u8(ptr.add(3)), d),
                );
                let mask = vandq_u8(ab, cd);
                if vmaxvq_u8(mask) != 0 {
                    let mut lanes = [0; 16];
                    vst1q_u8(lanes.as_mut_ptr(), mask);
                    return lanes.iter().position(|&x| x != 0).map(|pos| pos + i);
                }
                i += 16;
            }
        }
        i
    };
    #[cfg(not(all(target_arch = "aarch64", target_feature = "neon")))]
    let start = 0;
    input[start..]
        .windows(4)
        .position(|w| w == marker)
        .map(|pos| pos + start)
}

#[test]
fn matches_first_scalar_hit_at_every_alignment_and_tail() {
    for marker in [*b"\r\n\r\n", [255, 254, 253, 252], [0; 4], *b"aaaa"] {
        for offset in 0..16 {
            let mut storage = [17; 144];
            for n in 0..=128 {
                let buf = &mut storage[offset..offset + n];
                buf.fill(17);
                assert_eq!(find_marker(buf, marker), None);
                if n < 4 {
                    continue;
                }
                for i in 0..=n - 4 {
                    buf.fill(17);
                    buf[n - 4..].copy_from_slice(&marker);
                    buf[i..i + 4].copy_from_slice(&marker);
                    buf[..i.min(3)].copy_from_slice(&marker[..i.min(3)]);
                    let first = buf.windows(4).position(|w| w == marker);
                    assert_eq!(find_marker(buf, marker), first);
                }
            }
        }
    }
}
