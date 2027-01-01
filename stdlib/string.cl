use core.vec.{Vec};
use core.option.{Option};

// An owned UTF-8 string. Only validated str and Unicode scalar inputs can
// extend its private byte buffer; read access never grants mutable bytes.
pub class String {
    // Source str values have static storage. Keep that prefix in place and
    // allocate a suffix only when a nonempty append needs writable bytes.
    prefix: str
    suffix: Option<Vec<u8>>

    new(text: str) {
        self.prefix = text;
        self.suffix = Option.None;
    }

    // Native code releases owned byte storage at this lifecycle hook.
    drop() {}

    pub clone(self): String {
        var result = String.new("");
        result.append_string(self);
        return result;
    }

    pub len(self): usize {
        return str_byte_len(self.prefix) + match self.suffix {
            Option.None => 0,
            Option.Some(bytes) => bytes.len(),
        };
    }

    pub is_empty(self): bool { return self.len() == 0; }

    pub byte_at(self, index: usize): u8 {
        let prefix_len = str_byte_len(self.prefix);
        if index < prefix_len { return str_byte_at(self.prefix, index); }
        return match self.suffix {
            Option.Some(bytes) => bytes.at(index - prefix_len) + 0,
            Option.None => { assert(false); 0 },
        };
    }

    pub at(self, index: usize): u8 { return self.byte_at(index); }

    pub clear(var self) {
        self.prefix = "";
        self.suffix = Option.None;
    }

    append_byte(var self, byte: u8) {
        match self.suffix {
            Option.Some(ref var bytes) => { bytes.push(byte); },
            Option.None => {
                var bytes = Vec<u8>.new();
                bytes.push(byte);
                self.suffix = Option.Some(bytes);
            },
        };
    }

    pub append(var self, text: str) {
        var index: usize = 0;
        while index < str_byte_len(text) {
            self.append_byte(str_byte_at(text, index));
            index += 1;
        }
    }

    pub append_string(var self, text: String) {
        var index: usize = 0;
        while index < text.len() {
            self.append_byte(text.byte_at(index));
            index += 1;
        }
    }

    pub push(var self, value: char) {
        let code = value as u32;
        // Finish any fallible growth before writing a multibyte scalar.
        match self.suffix {
            Option.Some(ref var bytes) => {
                let capacity = bytes.len() + 4;
                if capacity > bytes.capacity() {
                    let grown = bytes.capacity() * 2;
                    bytes.reserve(if grown > capacity { grown } else { capacity });
                }
            },
            Option.None => {
                var bytes = Vec<u8>.new();
                bytes.reserve(4);
                self.suffix = Option.Some(bytes);
            },
        };
        if code < 128 {
            self.append_byte(code as u8);
        } else if code < 2048 {
            self.append_byte(((code >> 6) | 192) as u8);
            self.append_byte(((code & 63) | 128) as u8);
        } else if code < 65536 {
            self.append_byte(((code >> 12) | 224) as u8);
            self.append_byte((((code >> 6) & 63) | 128) as u8);
            self.append_byte(((code & 63) | 128) as u8);
        } else {
            self.append_byte(((code >> 18) | 240) as u8);
            self.append_byte((((code >> 12) & 63) | 128) as u8);
            self.append_byte((((code >> 6) & 63) | 128) as u8);
            self.append_byte(((code & 63) | 128) as u8);
        }
    }

    pub char_count(self): usize {
        var count: usize = 0;
        var index: usize = 0;
        while index < self.len() {
            if (self.byte_at(index) & 192) != 128 { count += 1; }
            index += 1;
        }
        return count;
    }

    pub equals(self, other: String): bool {
        if self.len() != other.len() { return false; }
        var index: usize = 0;
        while index < self.len() {
            if self.byte_at(index) != other.byte_at(index) { return false; }
            index += 1;
        }
        return true;
    }

    pub write(self) {
        var index: usize = 0;
        while index < self.len() {
            write_byte(self.byte_at(index));
            index += 1;
        }
    }
}
