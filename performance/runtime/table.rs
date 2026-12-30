// Reference-only adapter for the same non-null, caller-owned pointer workload.
use clust_service::PointTable;
use std::ffi::c_void;
use std::ptr::{null_mut, NonNull};

type Table = PointTable<NonNull<c_void>>;

#[no_mangle]
pub extern "C" fn clust_table_new(destroy: Option<extern "C" fn(*mut c_void)>) -> *mut Table {
    assert!(destroy.is_none());
    Box::into_raw(Box::new(Table::default()))
}

#[no_mangle]
pub extern "C" fn clust_table_get(t: &mut Table, key: i32) -> *mut c_void {
    t.get_mut(key).map_or(null_mut(), |p| p.as_ptr())
}

#[no_mangle]
pub extern "C" fn clust_table_put(t: &mut Table, key: i32, value: NonNull<c_void>) -> *mut c_void {
    t.insert(key, value).map_or(null_mut(), NonNull::as_ptr)
}

#[no_mangle]
pub extern "C" fn clust_table_remove(t: &mut Table, key: i32) -> *mut c_void {
    t.remove(key).map_or(null_mut(), NonNull::as_ptr)
}

#[no_mangle]
pub unsafe extern "C" fn clust_table_drop(t: *mut Table) {
    // The host releases the only table handle after the last removal.
    drop(unsafe { Box::from_raw(t) });
}
