// Bridge the trusted core.fs/core.net intrinsics to an owned status-3
// activation. Arguments are borrowed only during construction. The parent
// owns the result slot through the final resume, including fault unwind.
use crate.request.{Request, Transfer};
use crate.state.try_zeroed;
use crate.leaf_memory.copy;

extern "C" fn clust_tcp_socket(listener: u32, endpoint: u64, port: var *u16): i32;
extern "C" fn clust_tcp_close(fd: i32);
extern "C" fn clust_io_invalid(): i32;

#[repr(C)]
struct Frame {
    pub op: Transfer
    pub status: i64
    pub resumed: u32
    pub port: u16
}

// The physical write argument is (bytes, start, count), preceded by a
// u64 offset for files. All offsets are multiples of the word alignment.
#[repr(C)]
struct Write {
    pub bytes: {u8; 4096}
    pub start: usize
    pub count: usize
}

pub extern "C" fn clust_io_frame_v3(kind: u32, first: *u8, second: *u8): var *() {
    unsafe* {
        let n = if kind < 4 { 4096 as usize } else { 0 as usize };
        let raw = try_zeroed(size_of<Frame>() + n);
        if (raw as usize) == 0 { return raw as var *(); }
        let f = raw as var *Frame;
        let op = &var (*f).op;
        (*op).op = kind;
        (*op).data = raw + size_of<Frame>();
        (*f).status = -1;
        if kind == 4 || kind == 7 {
            let addr = (((*first as u64) * 256 + (*(first + 1) as u64)) * 256 +
                       (*(first + 2) as u64)) * 256 + (*(first + 3) as u64);
            (*op).offset = addr * 65536 + (*(second as *u16) as u64);
            (*op).fd = -1;
        } else {
            (*op).fd = *(first as *i32);
            if kind == 2 || kind == 3 { (*op).offset = *(second as *u64); }
            if kind == 0 { (*op).length = *(second as *usize); }
            if kind == 2 { (*op).length = 4096; }
            if kind == 1 || kind == 3 {
                let bytes = if kind == 3 { second + size_of<u64>() } else { second };
                let span = bytes as *Write;
                let start = (*span).start;
                let count = (*span).count;
                if start > 4096 || count > 4096 - start {
                    (*f).status = clust_io_invalid() as i64;
                    (*f).resumed = 1;
                } else {
                    (*op).length = count;
                    copy((*op).data, bytes + start, count);
                }
            }
        }
        return f as var *();
    }
}

pub extern "C" fn clust_io_resume_v3(frame: var *(), fault: var *bool, result: var *(), req: var *Request): u32 {
    unsafe* {
        let f = frame as var *Frame;
        let op = &var (*f).op;
        let kind = (*op).op;
        let dest = result as var *i32;
        if *fault {
            // Cancellation can arrive after a successful accept or connect
            // has been queued but before its descriptor has reached the user.
            if kind == 6 && (*f).status >= 0 { clust_tcp_close((*f).status as i32); }
            if kind == 7 && (*op).fd >= 0 { clust_tcp_close((*op).fd); }
            return 0;
        }
        if (*f).resumed == 0 {
            if kind == 4 || kind == 7 {
                let listen: u32 = if kind == 4 { 1 } else { 0 };
                (*op).fd = clust_tcp_socket(listen, (*op).offset, &var (*f).port);
                if kind == 4 {
                    *dest = (*op).fd;
                    *((dest + 1) as var *u16) = (*f).port;
                    return 0;
                }
                if (*op).fd < 0 { *dest = (*op).fd; return 0; }
            }
            (*f).resumed = 1;
            (*req).child = op as var *();
            (*req).result = &var (*f).status as var *();
            return 9;
        }
        *dest = (*f).status as i32;
        if kind == 0 || kind == 2 {
            // The read tuple carries an initialized zero tail even at EOF.
            copy((dest + 1) as var *u8, (*op).data as *u8, 4096);
        } else if kind == 7 {
            if (*f).status < 0 { clust_tcp_close((*op).fd); }
            else { *dest = (*op).fd; }
        }
        return 0;
    }
}
