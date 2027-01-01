//! Synchronous Clust ABI. The driver owns the buffers, and pending operations
//! never retain a pointer into Clust storage.
use crate::pg::{Query, Row};

type Handler = unsafe extern "C" fn(i64, i32, i32, i32, i32) -> i32;
extern "C" {
    #[cfg(puro_resume)]
    fn native_puro_http_resume(pending: i32, status: i32) -> i32;
    fn native_coli_http(ctx: i64, status: i32, id: i32, done: i32, len: i32) -> i32;
    fn native_puro_http(ctx: i64, status: i32, id: i32, done: i32, len: i32) -> i32;
    fn native_coli_codec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
    fn native_puro_codec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
}

#[derive(Clone, Copy)]
pub struct HandlerSet {
    pub(super) puro: bool,
    #[cfg(all(test, service_buffers))]
    direct: bool,
    http: Handler,
    codec: Handler,
}

#[derive(Default, Debug)]
pub struct Head {
    pub method: i32,
    pub id: i32,
    pub size: usize,
}

struct Context<'a> {
    input: &'a [u8],
    output: &'a mut [u8],
    used: usize,
    head: Head,
}

#[cfg(all(test, any(service_buffers, record_buffers)))]
impl Context<'_> {
    fn scratch() -> Self {
        Self {
            input: &[],
            output: &mut [],
            used: 0,
            head: Head::default(),
        }
    }
}

#[no_mangle]
unsafe extern "C" fn set_request(ctx: i64, id: i32, size: i32) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    cx.head.id = id;
    cx.head.size = size as usize;
    0
}

#[no_mangle]
unsafe extern "C" fn read_input(ctx: i64, ptr: *mut u8, len: usize) -> i32 {
    let cx = &*(ctx as *const Context);
    assert_eq!(cx.input.len(), len);
    if len != 0 {
        std::ptr::copy_nonoverlapping(cx.input.as_ptr(), ptr, len);
    }
    0
}

#[no_mangle]
unsafe extern "C" fn write_output(ctx: i64, ptr: *const u8, len: usize) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    if len != 0 {
        cx.output[cx.used..cx.used + len].copy_from_slice(std::slice::from_raw_parts(ptr, len));
        cx.used += len;
    }
    0
}

#[cfg(trial_r7)]
extern "C" {
    fn borrowed_head(ctx: i64, data: *const u8, len: usize) -> i32;
    fn borrowed_query(ctx: i64, data: *const u8, len: usize) -> i32;
    fn borrowed_response(
        ctx: i64,
        status: i32,
        id: i32,
        done: i32,
        data: *const u8,
        len: usize,
    ) -> i32;
}

#[cfg(trial_r7)]
#[no_mangle]
unsafe extern "C" fn put_word(ctx: i64, word: u64, size: usize) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    cx.output[cx.used..cx.used + size].copy_from_slice(&word.to_le_bytes()[..size]);
    cx.used += size;
    0
}

#[cfg(trial_r7)]
#[no_mangle]
unsafe extern "C" fn put_range(
    ctx: i64,
    data: *const u8,
    len: usize,
    start: usize,
    size: usize,
) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    assert_eq!((data, len), (cx.input.as_ptr(), cx.input.len()));
    cx.output[cx.used..cx.used + size].copy_from_slice(&cx.input[start..start + size]);
    cx.used += size;
    0
}

#[cfg(all(test, record_buffers, not(feature = "profile")))]
const RECORD_LIMITS: (usize, usize) = include!(concat!(env!("OUT_DIR"), "/record_limits.rs"));

#[cfg(all(test, any(trial_control, service_records), not(feature = "profile")))]
#[cfg_attr(feature = "record-probe", inline(always))]
pub(super) fn checksum(input: &[u8], _buffered: bool) -> u64 {
    extern "C" {
        #[cfg(not(trial_r7))]
        fn copied_record(ctx: i64, size: usize) -> u64;
        #[cfg(record_buffers)]
        #[link_name = "copied_record.clust.f2"]
        fn direct_record(ctx: i64, size: usize, buffers: *mut clust_service::BufferFrame) -> u64;
        #[cfg(trial_r7)]
        fn borrowed_record(data: *const u8, len: usize) -> u64;
    }
    #[cfg(record_buffers)]
    if clust_service::BufferFrame::prefer_direct(RECORD_LIMITS, input.len(), _buffered) {
        let mut cx = Context::scratch();
        if let Some((sum, _)) =
            clust_service::BufferFrame::run(input, &mut [], &mut [], |frame| unsafe {
                direct_record(&mut cx as *mut _ as i64, input.len(), frame)
            })
        {
            return sum;
        }
    }
    #[cfg(trial_r7)]
    unsafe {
        borrowed_record(input.as_ptr(), input.len())
    }
    #[cfg(not(trial_r7))]
    {
        let mut cx = Context {
            input,
            output: &mut [],
            used: 0,
            head: Head::default(),
        };
        unsafe { copied_record(&mut cx as *mut _ as i64, input.len()) }
    }
}

#[cfg(all(test, service_buffers))]
extern "C" {
    #[link_name = "native_puro_http.clust.f2"]
    fn direct_http(
        ctx: i64,
        status: i32,
        id: i32,
        done: i32,
        len: i32,
        buffers: *mut clust_service::BufferFrame,
    ) -> i32;
    #[link_name = "native_puro_codec.clust.f2"]
    fn direct_codec(
        ctx: i64,
        kind: i32,
        id: i32,
        done: i32,
        len: i32,
        buffers: *mut clust_service::BufferFrame,
    ) -> i32;
}

impl HandlerSet {
    #[cfg(all(
        test,
        any(trial_r8, service_frames, service_records),
        not(feature = "profile")
    ))]
    pub(super) fn framed() -> Self {
        Self {
            #[cfg(service_buffers)]
            direct: true,
            ..Self::new("native-puro")
        }
    }

    /// The two output borrows are disjoint. Only the small prefix moves to
    /// close the gap. A partial socket write keeps the original body in place.
    #[cfg(all(test, service_buffers))]
    pub(super) fn frame_response(
        self,
        status: i32,
        row: Option<&Row>,
        output: &mut [u8],
    ) -> (usize, usize) {
        const PREFIX: usize = 128;
        if self.direct && output.len() >= PREFIX {
            let (id, done, input) =
                row.map_or((0, false, &[][..]), |r| (r.id, r.done, r.title.as_bytes()));
            let (head, body) = output.split_at_mut(PREFIX);
            let mut cx = Context::scratch();
            let ctx = &mut cx as *mut _ as i64;
            let response = clust_service::BufferFrame::run(input, head, body, |frame| unsafe {
                direct_http(ctx, status, id, done as i32, input.len() as i32, frame)
            });
            if let Some((1, [header, payload])) = response {
                let offset = PREFIX - header;
                output.copy_within(..header, offset);
                return (offset, header + payload);
            }
        }
        (0, self.response(status, row, output))
    }

    pub(super) fn resume(self, pending: usize, status: i32) -> bool {
        #[cfg(puro_resume)]
        {
            // The ABI takes two values and cannot borrow the socket.
            self.puro && unsafe { native_puro_http_resume(pending as i32, status) == 1 }
        }
        #[cfg(not(puro_resume))]
        {
            let _ = (pending, status);
            false
        }
    }

    pub fn new(name: &str) -> Self {
        match name {
            "native-coli" => Self {
                #[cfg(all(test, service_buffers))]
                direct: false,
                puro: false,
                http: native_coli_http,
                codec: native_coli_codec,
            },
            "native-puro" => Self {
                #[cfg(all(test, service_buffers))]
                direct: false,
                puro: true,
                http: native_puro_http,
                codec: native_puro_codec,
            },
            _ => panic!("Unknown native handler"),
        }
    }

    pub fn head(self, input: &[u8]) -> Option<Head> {
        #[cfg(all(test, service_buffers))]
        if self.direct {
            let mut cx = Context::scratch();
            if let Some((method, _)) =
                clust_service::BufferFrame::run(input, &mut [], &mut [], |frame| unsafe {
                    direct_http(&mut cx as *mut _ as i64, 0, 0, 0, input.len() as i32, frame)
                })
            {
                cx.head.method = method;
                return (method != 0 && cx.head.size <= super::BODY_LIMIT).then_some(cx.head);
            }
        }
        let mut cx = Context {
            input,
            output: &mut [],
            used: 0,
            head: Head::default(),
        };
        let ctx = &mut cx as *mut _ as i64;
        #[cfg(trial_r7)]
        if self.puro {
            cx.head.method = unsafe { borrowed_head(ctx, input.as_ptr(), input.len()) };
            return (cx.head.method != 0 && cx.head.size <= super::BODY_LIMIT).then_some(cx.head);
        }
        cx.head.method = unsafe { (self.http)(ctx, 0, 0, 0, input.len() as i32) };
        (cx.head.method != 0 && cx.head.size <= super::BODY_LIMIT).then_some(cx.head)
    }

    pub fn query(self, method: i32, input: &[u8]) -> Option<Query> {
        match method {
            1 => return Some(Query::Read),
            4 => return Some(Query::Delete),
            _ => {}
        }
        let mut bytes = [0; super::BODY_LIMIT];
        #[cfg(all(test, service_buffers))]
        if self.direct {
            let mut cx = Context::scratch();
            if let Some((code, [used, _])) =
                clust_service::BufferFrame::run(input, &mut bytes, &mut [], |frame| unsafe {
                    direct_codec(&mut cx as *mut _ as i64, 0, 0, 0, input.len() as i32, frame)
                })
            {
                return Self::decoded(method, code, &bytes[..used]);
            }
        }
        let mut cx = Context {
            input,
            output: &mut bytes,
            used: 0,
            head: Head::default(),
        };
        let ctx = &mut cx as *mut _ as i64;
        let decode = || unsafe { (self.codec)(ctx, 0, 0, 0, input.len() as i32) };
        #[cfg(trial_r7)]
        let code = if self.puro {
            unsafe { borrowed_query(ctx, input.as_ptr(), input.len()) }
        } else {
            decode()
        };
        #[cfg(not(trial_r7))]
        let code = decode();
        Self::decoded(method, code, &cx.output[..cx.used])
    }

    fn decoded(method: i32, code: i32, bytes: &[u8]) -> Option<Query> {
        match code {
            1 if (1..=256).contains(&bytes.len()) => {
                let text = std::str::from_utf8(bytes).ok()?.to_owned();
                Some(if method == 2 {
                    Query::Insert(text)
                } else {
                    Query::Title(text)
                })
            }
            2 | 3 if method == 3 => Some(Query::Done(code == 2)),
            _ => None,
        }
    }

    pub fn response(self, status: i32, row: Option<&Row>, output: &mut [u8]) -> usize {
        let (id, done, input) =
            row.map_or((0, false, &[][..]), |r| (r.id, r.done, r.title.as_bytes()));
        let mut cx = Context {
            input,
            output,
            used: 0,
            head: Head::default(),
        };
        #[cfg(trial_r7)]
        if self.puro {
            unsafe {
                borrowed_response(
                    &mut cx as *mut _ as i64,
                    status,
                    id,
                    done as i32,
                    input.as_ptr(),
                    input.len(),
                );
            }
            return cx.used;
        }
        unsafe {
            (self.http)(
                &mut cx as *mut _ as i64,
                status,
                id,
                done as i32,
                input.len() as i32,
            );
        }
        cx.used
    }
}

#[cfg(all(test, service_buffers))]
mod buffer_tests {
    use super::*;
    use clust_service::BufferFrame;

    #[test]
    fn bounded_sinks_keep_the_payload_and_retry_short_buffers() {
        let handler = HandlerSet::framed();
        let mut expected = [0; 1024];
        let mut actual = [0xa5; 1024];
        for size in [0, 1, 2, 7, 8, 63, 128, 255, 256] {
            for c in ['a', '"', '\\', '\n'] {
                let row = Row {
                    id: 999_999_999,
                    done: size % 2 == 0,
                    title: c.to_string().repeat(size),
                };
                let n = handler.response(201, Some(&row), &mut expected);
                let (offset, m) = handler.frame_response(201, Some(&row), &mut actual);
                assert!(offset > 0);
                assert_eq!(&expected[..n], &actual[offset..offset + m]);
                // A destination can fit the exact message while being too
                // short for the speculative split. Only publish the retry.
                let (offset, m) = handler.frame_response(201, Some(&row), &mut actual[..n]);
                assert_eq!((offset, m), (0, n));
                assert_eq!(&expected[..n], &actual[..n]);
            }
        }
    }

    #[test]
    fn direct_bounds_and_input_length_are_checked_before_publication() {
        let mut cx = Context::scratch();
        let ctx = &mut cx as *mut _ as i64;
        let input = br#"{"title":"abcdef"}"#;
        for cap in 0..=7 {
            let mut out = [0x55; 10];
            let got = BufferFrame::run(input, &mut out[1..1 + cap], &mut [], |frame| unsafe {
                direct_codec(ctx, 0, 0, 0, input.len() as i32, frame)
            });
            assert_eq!(got, (cap >= 6).then_some((1, [6, 0])));
            assert_eq!(out[0], 0x55);
            assert!(out[1 + cap..].iter().all(|v| *v == 0x55));
        }
        let mut out = [0xaa; 200];
        for size in [-1, 0, 1, 999] {
            assert_eq!(
                BufferFrame::run(input, &mut out, &mut [], |frame| unsafe {
                    direct_codec(ctx, 0, 0, 0, size, frame)
                }),
                None
            );
            assert_eq!(out, [0xaa; 200]);
        }
    }

    #[test]
    fn borrowed_parser_and_decoder_match_the_ordinary_abi() {
        let plain = HandlerSet::new("native-puro");
        let direct = HandlerSet::framed();
        let header = b"PATCH /todos/17 HTTP/1.1\r\nContent-Length: 12\r\n\r\n";
        for end in 0..=header.len() {
            let parse = |h: HandlerSet| h.head(&header[..end]).map(|v| (v.method, v.id, v.size));
            assert_eq!(parse(direct), parse(plain));
        }
        for data in [
            br#"{"title":"hi\"a"}"#.as_slice(),
            br#"{"title":"\n"}"#,
            br#"{"done":false}"#,
            b"",
            b"{\"title\":\"\xff\"}",
            br#"{"bad":1}"#,
        ] {
            for end in 0..=data.len() {
                let decode = |h: HandlerSet| match h.query(3, &data[..end]) {
                    Some(Query::Title(s)) => (1, s),
                    Some(Query::Done(b)) => (if b { 2 } else { 3 }, String::new()),
                    None => (0, String::new()),
                    _ => unreachable!(),
                };
                assert_eq!(decode(direct), decode(plain));
            }
        }
    }
}

// A diagnostic build can exercise the original export in exactly the same
// module as the direct entry. This helper is absent from measured services.
#[cfg(all(
    test,
    feature = "record-probe",
    record_buffers,
    not(feature = "profile")
))]
#[inline(always)]
pub(super) fn ordinary_checksum(input: &[u8]) -> u64 {
    extern "C" {
        fn copied_record(ctx: i64, size: usize) -> u64;
    }
    let mut cx = Context {
        input,
        ..Context::scratch()
    };
    unsafe { copied_record(&mut cx as *mut _ as i64, input.len()) }
}

#[cfg(all(test, record_buffers, not(feature = "profile")))]
#[test]
fn record_selection_preserves_the_value_on_both_sides_of_the_cutoff() {
    let (single, queued) = RECORD_LIMITS;
    for n in [
        0,
        single.saturating_sub(1),
        single,
        single.saturating_add(1),
        1020,
    ] {
        if n > 1020 {
            continue;
        }
        let data: Vec<u8> = (0..n).map(|i| (i % 251) as u8).collect();
        let sum: u64 = data
            .iter()
            .enumerate()
            .map(|(i, b)| (i as u64 + 1) * u64::from(*b))
            .sum();
        for buffered in [false, true] {
            assert_eq!(
                clust_service::BufferFrame::prefer_direct(RECORD_LIMITS, n, buffered),
                n >= if buffered { queued } else { single }
            );
            assert_eq!(checksum(&data, buffered), sum);
        }
    }
}
