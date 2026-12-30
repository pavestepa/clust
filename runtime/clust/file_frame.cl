use crate.request.Transfer;

#[repr(C)]
pub struct FileFrame {
    pub op: Transfer
    pub phase: u32
    pub status: i64
    pub byte: u8
}
