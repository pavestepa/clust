//! Synchronous Clust ABI. The driver owns the buffers, and pending operations
//! never retain a pointer into Clust storage.
use crate::pg::{Query, Row};

type Handler = unsafe extern "C" fn(i64, i32, i32, i32, i32) -> i32;
extern "C" {
    #[cfg(puro_resume)]
    fn nativePuroHttpResume(pending: i32, status: i32) -> i32;
    fn nativeColiHttp(ctx: i64, status: i32, id: i32, done: i32, len: i32) -> i32;
    fn nativePuroHttp(ctx: i64, status: i32, id: i32, done: i32, len: i32) -> i32;
    fn nativeColiCodec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
    fn nativePuroCodec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
}

#[derive(Clone, Copy)]
pub struct HandlerSet {
    pub(super) puro: bool,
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

#[no_mangle]
unsafe extern "C" fn setRequest(ctx: i64, id: i32, size: i32) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    cx.head.id = id;
    cx.head.size = size as usize;
    0
}

#[no_mangle]
unsafe extern "C" fn readInput(ctx: i64, ptr: *mut u8, len: usize) -> i32 {
    let cx = &*(ctx as *const Context);
    assert_eq!(cx.input.len(), len);
    if len != 0 {
        std::ptr::copy_nonoverlapping(cx.input.as_ptr(), ptr, len);
    }
    0
}

#[no_mangle]
unsafe extern "C" fn writeOutput(ctx: i64, ptr: *const u8, len: usize) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    if len != 0 {
        cx.output[cx.used..cx.used + len].copy_from_slice(std::slice::from_raw_parts(ptr, len));
        cx.used += len;
    }
    0
}

#[cfg(trial_r7)]
extern "C" {
    fn borrowedHead(ctx: i64, data: *const u8, len: usize) -> i32;
    fn borrowedQuery(ctx: i64, data: *const u8, len: usize) -> i32;
    fn borrowedResponse(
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
unsafe extern "C" fn putWord(ctx: i64, word: u64, size: usize) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    cx.output[cx.used..cx.used + size].copy_from_slice(&word.to_le_bytes()[..size]);
    cx.used += size;
    0
}

#[cfg(trial_r7)]
#[no_mangle]
unsafe extern "C" fn putRange(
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

#[cfg(all(test, trial_control, not(feature = "profile")))]
pub(super) fn checksum(input: &[u8]) -> u64 {
    extern "C" {
        #[cfg(not(trial_r7))]
        fn copiedRecord(ctx: i64, size: usize) -> u64;
        #[cfg(trial_r7)]
        fn borrowedRecord(data: *const u8, len: usize) -> u64;
    }
    #[cfg(trial_r7)]
    unsafe {
        borrowedRecord(input.as_ptr(), input.len())
    }
    #[cfg(not(trial_r7))]
    {
        let mut cx = Context {
            input,
            output: &mut [],
            used: 0,
            head: Head::default(),
        };
        unsafe { copiedRecord(&mut cx as *mut _ as i64, input.len()) }
    }
}

impl HandlerSet {
    pub(super) fn resume(self, pending: usize, status: i32) -> bool {
        #[cfg(puro_resume)]
        {
            // The ABI takes two values and cannot borrow the socket.
            self.puro && unsafe { nativePuroHttpResume(pending as i32, status) == 1 }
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
                puro: false,
                http: nativeColiHttp,
                codec: nativeColiCodec,
            },
            "native-puro" => Self {
                puro: true,
                http: nativePuroHttp,
                codec: nativePuroCodec,
            },
            _ => panic!("Unknown native handler"),
        }
    }

    pub fn head(self, input: &[u8]) -> Option<Head> {
        let mut cx = Context {
            input,
            output: &mut [],
            used: 0,
            head: Head::default(),
        };
        let ctx = &mut cx as *mut _ as i64;
        #[cfg(trial_r7)]
        if self.puro {
            cx.head.method = unsafe { borrowedHead(ctx, input.as_ptr(), input.len()) };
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
            unsafe { borrowedQuery(ctx, input.as_ptr(), input.len()) }
        } else {
            decode()
        };
        #[cfg(not(trial_r7))]
        let code = decode();
        match code {
            1 if (1..=256).contains(&cx.used) => {
                let text = std::str::from_utf8(&cx.output[..cx.used]).ok()?.to_owned();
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
                borrowedResponse(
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
