// Standalone replacement for the worker packet allocator in native_frame.rs.
// The caller owns the zeroed allocation and releases it exactly once with free.
// Preserve calloc's null failure and the minimum one-byte allocation for size 0.
extern "C" fn calloc(count: usize, size: usize): var *u8;

pub extern "C" fn clust_worker_packet_v1(size: usize): var *u8 {
    unsafe* {
        if size == 0 { return calloc(1, 1); }
        return calloc(1, size);
    }
}
