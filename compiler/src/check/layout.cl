// Initial 64-bit target layout. A fault code stays with the failed layout.
pub const INVALID_ALIGNMENT: u8 = 1;
pub const UNPADDED: u8 = 2;
pub const TOO_LARGE: u8 = 3;
pub const TOO_MANY_VARIANTS: u8 = 4;
pub const MAX_SIZE: u64 = 9223372036854775807;

[Copy] pub struct Layout {
    pub size: u64;
    pub align: u64;
    pub error: u8;
    new(size: u64, align: u64) {
        self.size = size;
        self.align = align;
        self.error = 0;
        if align == 0 || (align & (align-1)) != 0 { self.error = INVALID_ALIGNMENT; }
        else if align > MAX_SIZE || size > MAX_SIZE { self.error = TOO_LARGE; }
        else if size % align != 0 { self.error = UNPADDED; }
    }

    pub array(self, count: u64): Layout {
        if self.error != 0 { return Layout.new(self.size,self.align); }
        if count > 0 && self.size > MAX_SIZE / count { return Layout.new(MAX_SIZE+1,self.align); }
        return Layout.new(self.size*count,self.align);
    }
}

fn round_up(size: u64, align: u64): u64 {
    let extra = (align - (size % align)) % align;
    if extra > MAX_SIZE-size { return MAX_SIZE+1; }
    return size + extra;
}

pub class Compound {
    pub layout: Layout;
    pub offsets: Array<u64>;
    pub tag: bool;
    pub payload: u64;
    new(layout: Layout, offsets: Array<u64>, tag: bool, payload: u64) {
        self.layout = layout;
        self.offsets = offsets;
        self.tag = tag;
        self.payload = payload;
    }
}

pub fn compound(fields: Array<Layout>, tagged: bool): Compound {
    var offsets: Array<u64> = [];
    var align: u64 = 1;
    var end: u64 = 0;
    var i: usize = 0;
    if tagged && fields.len() > 4294967296 {
        var invalid = Layout.new(0,1);
        invalid.error = TOO_MANY_VARIANTS;
        return Compound.new(invalid,offsets,false,0);
    }
    while i < fields.len() {
        if fields[i].error != 0 { return Compound.new(Layout.new(fields[i].size,fields[i].align),offsets,false,0); }
        if fields[i].align > align { align = fields[i].align; }
        if tagged {
            if fields[i].size > end { end = fields[i].size; }
        } else {
            let at = round_up(end,fields[i].align);
            if at > MAX_SIZE-fields[i].size { return Compound.new(Layout.new(MAX_SIZE+1,align),offsets,false,0); }
            offsets.push(at);
            end = at + fields[i].size;
        }
        i += 1;
    }
    let tag = tagged && fields.len() > 0;
    var payload: u64 = 0;
    if tag {
        payload = round_up(4,align);
        if align < 4 { align = 4; }
        if end > MAX_SIZE-payload { return Compound.new(Layout.new(MAX_SIZE+1,align),offsets,false,0); }
        end += payload;
    }
    return Compound.new(Layout.new(round_up(end,align),align),offsets,tag,payload);
}
