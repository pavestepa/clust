use core.string.String;

pub fn assert_text(actual: String, expected: String) {
    assert(actual.equals(expected));
}

pub fn assert_bytes(actual: Array<u8>, expected: Array<u8>) {
    assert(actual.len() == expected.len());
    var i: usize = 0;
    while i < actual.len() {
        assert(actual.at(i) == expected.at(i));
        i += 1;
    }
}

// Named checks accumulate failures. Language faults still abort the test process.
pub class Suite {
    count: usize
    failures: usize

    new() {
        self.count = 0;
        self.failures = 0;
    }

    pub check(var self, name: str, passed: bool) {
        self.count += 1;
        if !passed {
            self.failures += 1;
            var text = String.new("failed test ");
            text.append(name);
            core.log.error(text);
        }
    }

    pub run(var self, name: str, test: () => bool) {
        self.check(name, test());
    }

    pub total(self): usize { return self.count; }
    pub failed(self): usize { return self.failures; }
    pub exit_code(self): i32 { return if self.failures == 0 { 0 } else { 1 }; }
}
