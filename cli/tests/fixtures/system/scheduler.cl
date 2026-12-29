pub extern "C" fn binding_layout(field: i32): usize {
    if field == 0 { return size_of<ResumeBinding>(); }
    if field == 1 { return align_of<ResumeBinding>(); }
    if field == 2 { return offset_of<ResumeBinding>(context); }
    return offset_of<ResumeBinding>(entry);
}
