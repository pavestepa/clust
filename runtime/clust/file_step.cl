// Resume exports have a separate fault convention from the executable.
mod request;
mod file_frame;
use crate.request.Request;
use crate.file_frame.FileFrame;

pub extern "C" fn file_step(context: var *(), fault: var *bool, result: var *(), out: var *Request): u32 {
    unsafe* {
        let f = context as var *FileFrame;
        if *fault { return 0; }
        if (*f).phase != 0 && (*f).status != 1 { *fault = true; return 0; }
        if (*f).phase == 2 {
            *(result as var *u8) = (*f).byte;
            return 0;
        }
        let op = &var (*f).op;
        if (*f).phase == 0 { (*op).op = 3; }
        else { (*op).op = 2; (*f).byte = 0; }
        (*op).data = &var (*f).byte;
        (*out).child = op as var *();
        (*out).result = &var (*f).status as var *();
        (*f).phase = (*f).phase + 1;
        return 9;
    }
}
