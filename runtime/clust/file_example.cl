// A Clust host for the explicit v3 ABI. No generated Rust or C application
// wrapper is needed. The synchronous root call pins all storage until drain.
mod request;
mod file_frame;
use crate.file_frame.FileFrame;
use crate.request.{Request, Transfer};

extern "C" fn tmpfile(): var *();
extern "C" fn fileno(file: var *()): i32;
extern "C" fn fclose(file: var *()): i32;
extern "C" fn clust_runtime_root_v3(frame: var *(), fault: var *bool, result: var *(),
    entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32);
extern "C" fn clust_table_new(destroy: extern "C" (var *()) => ()): var *();
extern "C" fn clust_table_put(t: var *(), key: i32, value: var *()): var *();
extern "C" fn clust_table_get(t: var *(), key: i32): var *();
extern "C" fn clust_table_drop(t: var *());

extern "C" fn file_step(context: var *(), fault: var *bool, result: var *(), out: var *Request): u32;

fn main(): i32 {
    unsafe* {
        let file = tmpfile();
        assert((file as usize) != 0);
        let op = Transfer { op: 0, fd: fileno(file), offset: 7, data: (0 as usize) as var *u8, length: 1 };
        var frame = FileFrame { op: op, phase: 0, status: 0, byte: 42 };
        var fault = false;
        var answer: u8 = 0;
        clust_runtime_root_v3(&var frame as var *(), &var fault, &var answer as var *(), file_step);
        assert(fclose(file) == 0 && !fault && answer == 42);
        let table = clust_table_new(null);
        let old = clust_table_put(table, 1, &var answer as var *());
        assert((old as usize) == 0);
        let value = *(clust_table_get(table, 1) as *u8);
        clust_table_drop(table);
        println(value as i32);
        return 0;
    }
}
