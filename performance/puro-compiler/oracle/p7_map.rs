//! Diagnostic export for a scratch copy of the Rust LLVM emitter.
use crate::mir::{Operation, Program, Terminator};
use clust_frontend::source::Source;
use std::io::{BufWriter, Write};

pub(super) fn export(program: &Program, sources: &[Source]) {
    let path = std::env::var_os("P7_BLOCKS").unwrap();
    let mut out = BufWriter::new(std::fs::File::create(path).unwrap());
    for (id, source) in sources.iter().enumerate() {
        writeln!(out, "S\t{id}\t{}", source.name).unwrap();
    }
    for (id, f) in program.functions.iter().enumerate() {
        let start = f.span.source_origin();
        writeln!(
            out,
            "F\t{id}\t{}\t{}\t{}\t{}\t{}",
            f.name,
            f.entry,
            f.blocks.len(),
            start.source.0,
            start.start
        )
        .unwrap();
        for (index, block) in f.blocks.iter().enumerate() {
            let span = block.span.source_origin();
            let target = match &block.terminator {
                Terminator::Evaluate {
                    operation:
                        Operation::Call(n, _)
                        | Operation::CallView { function: n, .. }
                        | Operation::CallStorage { function: n, .. },
                    ..
                } => n.to_string(),
                Terminator::Evaluate {
                    operation: Operation::CallIndirect(..),
                    ..
                } => "indirect".into(),
                _ => String::new(),
            };
            let next = block
                .terminator
                .successors()
                .iter()
                .map(usize::to_string)
                .collect::<Vec<_>>()
                .join(",");
            writeln!(
                out,
                "B\t{id}\t{index}\t{}\t{}\t{}\t{target}\t{next}",
                span.source.0, span.start, span.end
            )
            .unwrap();
        }
    }
    out.flush().unwrap();
}
