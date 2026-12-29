#[repr(C)] struct Meta {
    pub tag: u8
    pub count: u32
}
#[repr(C)] struct Packet {
    pub id: u16
    pub data: var *u8
    pub header: Meta
}
pub extern "C" fn verify(p: var *Packet, size: usize, alignment: usize, data: usize, header: usize): i32 {
    if size != size_of<Packet>() || alignment != align_of<Packet>() { return 1; }
    if data != offset_of<Packet>(data) || header != offset_of<Packet>(header) { return 2; }
    unsafe* {
        let second = p + 1;
        if (*second).header.count != 12345 || (*second).id != 8 { return 3; }
        (*second).header.count = 42;
        let byte = (*second).data;
        *byte = 9;
        *p = *second;
    }
    return 0;
}
