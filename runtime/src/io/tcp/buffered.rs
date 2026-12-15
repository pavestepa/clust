//! One operation per stream. The driver owns the active buffer until the
//! callback returns it. Neither the parser nor the writer holds a suspended loan.
use crate::continuation::{Fd, IoRequest, Step, Transfer};
use std::io;

pub struct BufferedSocket {
    fd: Fd,
    input: Box<[u8]>,
    used: usize,
    output: Box<[u8]>,
}

impl BufferedSocket {
    pub fn new(fd: Fd, input_limit: usize, output_limit: usize) -> Self {
        Self {
            fd,
            input: vec![0; input_limit].into_boxed_slice(),
            used: 0,
            output: vec![0; output_limit].into_boxed_slice(),
        }
    }

    pub fn input(&self) -> &[u8] {
        &self.input[..self.used]
    }

    pub fn output(&mut self) -> &mut [u8] {
        &mut self.output
    }

    /// Retain the next pipelined frame, if any.
    pub fn consume(&mut self, count: usize) {
        assert!(count <= self.used);
        self.input.copy_within(count..self.used, 0);
        self.used -= count;
    }

    /// Append to the initialized prefix. A zero-byte completion means EOF.
    pub fn receive(mut self, done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static) -> Step {
        let end = self.input.len();
        if self.used == end {
            return Step::Ready(Box::new(move || {
                done(self, Err(io::Error::other("input buffer full")))
            }));
        }
        let input = std::mem::take(&mut self.input);
        IoRequest::buffer(
            self.fd.clone(),
            input,
            self.used..end,
            Transfer::Receive,
            move |c| {
                self.input = c.buffer;
                if let Ok(count) = c.result {
                    self.used += count;
                }
                done(self, c.result)
            },
        )
    }

    /// Send only the filled prefix, reusing the full allocation on completion.
    pub fn send(
        mut self,
        count: usize,
        done: impl FnOnce(Self, io::Result<usize>) -> Step + 'static,
    ) -> Step {
        assert!(count <= self.output.len());
        let output = std::mem::take(&mut self.output);
        super::all(
            self.fd.clone(),
            output,
            0,
            count,
            Transfer::Send,
            Box::new(move |c| {
                self.output = c.buffer;
                done(self, c.result)
            }),
        )
    }
}
