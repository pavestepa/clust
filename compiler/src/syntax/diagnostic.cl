use core.char.from_u32;
use core.option.Option;
use core.string.String;
use crate.source.{Source, Span, decode};

pub fn append_number(var output: String, value: usize) {
    var divisor: usize = 1;
    var remaining = value;
    while remaining >= 10 {
        divisor *= 10;
        remaining /= 10;
    }
    while divisor > 0 {
        let digit = ((value / divisor) % 10) as u32;
        append_scalar(output, digit + 48);
        divisor /= 10;
    }
}

pub fn append_scalar(var output: String, code: u32) {
    match from_u32(code) {
        Option.Some(c) => { output.push(c); },
        Option.None => { assert(false); },
    };
}

pub fn append_name(var output: String, bytes: Array<u8>) {
    var offset: usize = 0;
    while offset < bytes.len() {
        let scalar = decode(bytes, offset);
        append_scalar(output, scalar.code);
        offset += scalar.width;
    }
}

fn append_location(var output: String, source: Source, offset: usize) {
    append_name(output, source.name);
    output.append(":");
    let location = source.location(offset);
    append_number(output, if location.present { location.line } else { 1 });
    output.append(":");
    append_number(output, if location.present { location.column } else { 1 });
}

pub class DiagnosticNote {
    pub span: Span;
    pub message: String;
    new(span: Span, message: String) {
        self.span = span;
        self.message = message;
    }
}

pub class Diagnostic {
    pub code: str;
    pub message: String;
    pub span: Span;
    pub notes: Array<DiagnosticNote>;
    new(code: str, message: String, span: Span) {
        self.code = code;
        self.message = message;
        self.span = span;
        let notes: Array<DiagnosticNote> = [];
        self.notes = notes;
    }

    pub fn render(self, sources: Array<Source>): String {
        var rendered = String.new("");
        let origin = self.span.source_origin();
        if origin.source < sources.len() {
            append_location(rendered, sources[origin.source], origin.start);
            rendered.append(if self.code=="W0001" {": warning["} else {": error["});
            rendered.append(self.code);
            rendered.append("]: ");
        } else {
            rendered.append(self.code);
            rendered.append(": ");
        }
        rendered.append_string(self.message);
        var index: usize = 0;
        while index < self.notes.len() {
            let note = self.notes[index];
            let span = note.span.source_origin();
            rendered.append("\n");
            if span.source < sources.len() {
                append_location(rendered, sources[span.source], span.start);
            } else {
                rendered.append("source ");
                append_number(rendered, span.source);
                rendered.append(":");
                append_number(rendered, span.start);
            }
            rendered.append(": note: ");
            rendered.append_string(note.message);
            index += 1;
        }
        return rendered;
    }
}
