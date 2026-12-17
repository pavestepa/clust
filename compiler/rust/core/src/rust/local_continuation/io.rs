//! I/O suspension boundaries all preserve the original unwind edge. Acquired
//! descriptors are discarded on the owner thread if cancellation wins.
use super::*;

#[allow(clippy::too_many_arguments)]
pub(super) fn wait(
    emitter: &Emitter,
    out: &mut String,
    id: usize,
    f: &Function,
    destination: &Place,
    operation: &Operation,
    next: usize,
    unwind: usize,
) -> bool {
    let slot = destination.local;
    let ty = emitter.ty(&f.locals[slot].ty);
    let (call, parameters, value, discard) = match operation {
        Operation::Binary(kind @ ("file_read_block" | "socket_read_block"), fd, offset) => {
            writeln!(
                out,
                "let fd={};let offset={};",
                operand(emitter, f, fd),
                operand(emitter, f, offset)
            )
            .unwrap();
            let helper = if *kind == "file_read_block" {
                "clust_read_file_block"
            } else {
                "clust_socket_read_block"
            };
            (
                format!("{helper}(fd,offset,context.cancel.clone()"),
                "count,bytes",
                format!("{ty}{{f0:count,f1:bytes}}"),
                "",
            )
        }
        Operation::Binary(kind @ ("file_write_block" | "socket_write_block"), fd, request) => {
            writeln!(
                out,
                "let fd={};let request={};",
                operand(emitter, f, fd),
                operand(emitter, f, request)
            )
            .unwrap();
            let call = if *kind == "file_write_block" {
                "clust_write_file_block(fd,request.f0,request.f1,request.f2,request.f3,context.cancel.clone()"
            } else {
                "clust_socket_write_block(fd,request.f0,request.f1,request.f2,context.cancel.clone()"
            };
            (call.into(), "count", "count".into(), "")
        }
        Operation::Binary("tcp_listen", address, port) => {
            writeln!(
                out,
                "let address={};let port={};",
                operand(emitter, f, address),
                operand(emitter, f, port)
            )
            .unwrap();
            (
                "clust_tcp_listen(address,port".into(),
                "fd,port",
                format!("{ty}{{f0:fd,f1:port}}"),
                "clust_discard_fd(fd);",
            )
        }
        Operation::Binary("tcp_connect", address, port) => {
            writeln!(
                out,
                "let address={};let port={};",
                operand(emitter, f, address),
                operand(emitter, f, port)
            )
            .unwrap();
            (
                "clust_tcp_connect(address,port,context.cancel.clone()".into(),
                "fd",
                "fd".into(),
                "clust_discard_fd(fd);",
            )
        }
        Operation::Unary("tcp_accept", fd) => {
            writeln!(out, "let fd={};", operand(emitter, f, fd)).unwrap();
            (
                "clust_tcp_accept(fd,context.cancel.clone()".into(),
                "fd",
                "fd".into(),
                "clust_discard_fd(fd);",
            )
        }
        _ => return false,
    };
    let cancellation_raise = if emitter.resources {
        "context.borrow_mut().raise();"
    } else {
        ""
    };
    writeln!(out,"if context.cancel.cancelled(){{{}pending=Some(fault);pc={unwind};continue;}}(*data).pending=pending;drop(guard);return {call},move|{parameters}|{{unsafe{{let data=frame.data;if context.cancel.cancelled(){{{discard}{cancellation_raise}(*data).pending=Some(fault);(*data).pc={unwind};}}else{{let target=std::ptr::addr_of_mut!((*data).v{slot}).cast::<{ty}>();target.write({value});(*data).pc={next};}}}}clust_native::Step::Ready(Box::new(move||resume{id}(frame,context)))}});",raise(emitter)).unwrap();
    true
}
