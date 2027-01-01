// Stable programmatic codes are independent of human-readable messages.
pub interface Error {
    fn code(self): i32;
    fn message(self): str;
}

pub class Failure: Error {
    number: i32
    text: str

    new(number: i32, text: str) {
        self.number = number;
        self.text = text;
    }

    pub fn code(self): i32 { return self.number; }
    pub fn message(self): str { return self.text; }
}

pub fn describe<E: Error>(error: E): str { return error.message(); }
