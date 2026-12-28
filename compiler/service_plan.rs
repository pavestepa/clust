//! Bind offers from a freshly generated Clust module to a synchronous host.
//! This is an ABI agreement with the owner, not a way to trust arbitrary IR.
//! A host must only list callbacks that finish during the call, cannot retain
//! or invalidate arguments, re-enter the service, block, or schedule a task.

/// Properties outside the Clust call graph. Each turn must be independent of
/// scheduling order across streams and may retain only owned state on return.
pub struct Owner<'a> {
    pub input_limit: usize,
    pub output_limit: usize,
    pub independent_turns: bool,
    pub exclusive_streams: bool,
    pub callbacks: &'a [&'a str],
}

impl Owner<'_> {
    pub fn bind(&self, ir: &str, exports: &[&str]) -> bool {
        if !self.independent_turns
            || !self.exclusive_streams
            || self.input_limit == 0
            || self.output_limit == 0
            || self.input_limit.checked_add(self.output_limit).is_none()
            || exports.is_empty()
        {
            return false;
        }
        exports.iter().all(|export| {
            let Some((symbol, _)) = export.split_once('(') else {
                return false;
            };
            let mut matching = ir.lines().filter_map(|line| {
                let mut fields = line
                    .strip_prefix("; clust.service.v1 ")?
                    .split_ascii_whitespace();
                let policy = fields.next()?;
                let entry = fields.next()?.strip_prefix('@')?;
                (entry.split_once('(')?.0 == symbol).then_some((policy, entry, fields))
            });
            let Some(("indexed-fused", actual, mut calls)) = matching.next() else {
                return false;
            };
            actual == *export
                && matching.next().is_none()
                && calls.all(|s| {
                    s.strip_prefix('@')
                        .is_some_and(|c| self.callbacks.contains(&c))
                })
        })
    }
}

/// A foreign store must be private, with point operations only. Its layout,
/// capacity, allocation trace, iteration order and element addresses must not
/// be observable. Encoders finish before the next mutation or suspension.
pub struct Points<'a> {
    pub observer: &'a str,
    pub key_argument: u32,
    pub private_points: bool,
    pub synchronous_reply: bool,
}

impl Owner<'_> {
    pub fn bind_points(&self, ir: &str, exports: &[&str], points: Points<'_>) -> bool {
        if !points.private_points
            || !points.synchronous_reply
            || !exports.contains(&points.observer)
            || !self.bind(ir, exports)
            || points.key_argument >= 12
        {
            return false;
        }
        let Some((_, tail)) = points.observer.split_once('(') else {
            return false;
        };
        let Some((args, _)) = tail.split_once(")->") else {
            return false;
        };
        if args.split(',').nth(points.key_argument as usize) != Some("i32") {
            return false;
        }
        let prefix = format!("; clust.points.v1 adaptive-pages @{} ", points.observer);
        let mut offers = ir.lines().filter_map(|line| line.strip_prefix(&prefix));
        let Some(mask) = offers.next().and_then(|s| s.parse::<u16>().ok()) else {
            return false;
        };
        offers.next().is_none() && mask & (1 << points.key_argument) != 0
    }
}

/// Extra host guarantees for the conditional byte ABI. The producer
/// initializes the whole requested length and returns zero. Each consumer
/// synchronously appends its complete argument and returns zero. Callback
/// effects must be private and replayable until the final commit, and
/// removing a scratch allocation (including its failure) must be allowed.
pub struct Buffers<'a> {
    pub fill: &'a str,
    pub append: Option<&'a str>,
    pub outputs: usize,
    pub total_input: bool,
    pub private_commit: bool,
    pub replay_safe: bool,
    pub scratch_unobservable: bool,
}

impl Owner<'_> {
    /// An owner without a run-time selector may only bind an unconditional offer.
    pub fn bind_buffers(&self, ir: &str, export: &str, b: Buffers<'_>) -> bool {
        self.buffer_limits(ir, export, b) == Some((0, 0))
    }

    /// Minimum input bytes for (isolated, buffered) calls. The v2 prices
    /// affect profitability only. Both versions require the full SEAL contract.
    pub fn buffer_limits(&self, ir: &str, export: &str, b: Buffers<'_>) -> Option<(usize, usize)> {
        if !cfg!(target_pointer_width = "64")
            || !self.bind(ir, &[export])
            || !b.total_input
            || !b.private_commit
            || !b.replay_safe
            || !b.scratch_unobservable
            || b.outputs > 2
            || b.append.is_some() != (b.outputs > 0)
            || b.append == Some(b.fill)
        {
            return None;
        }
        let (symbol, _) = export.split_once('(')?;
        let mut lines = ir.lines().filter_map(|s| {
            let tail = s.strip_prefix("; clust.buffers.")?;
            let (version, tail) = tail.split_once(" @")?;
            let (entry, rest) = tail.split_once(' ')?;
            (entry.split_once('(')?.0 == symbol).then_some((version, entry, rest))
        });
        let (version, entry, rest) = lines.next()?;
        if lines.next().is_some() || entry != export {
            return None;
        }
        let expected = match b.append {
            Some(commit) => format!("@{} @{commit} {}", b.fill, b.outputs),
            None => format!("@{} 0", b.fill),
        };
        let prices = match version {
            "v1" if rest == expected => (0, 0),
            "v2" => {
                let tail = rest.strip_prefix(&expected)?.strip_prefix(' ')?;
                let (a, b) = tail.split_once(' ')?;
                let single = a.parse::<usize>().ok()?;
                let buffered = b.parse::<usize>().ok()?;
                if buffered > single
                    || buffered > self.input_limit
                    || format!("{single} {buffered}") != tail
                {
                    return None;
                }
                (single, buffered)
            }
            _ => return None,
        };
        let fill = format!("{}(i64,write)->i32", b.fill);
        let sink = b.append.map(|s| format!("{s}(i64,read)->i32"));
        let entry = format!(" @{symbol}.clust.f2(");
        let mut definitions = ir
            .lines()
            .filter(|s| s.starts_with("define ") && s.contains(&entry));
        (self.callbacks.contains(&fill.as_str())
            && sink
                .as_ref()
                .is_none_or(|s| self.callbacks.contains(&s.as_str()))
            && definitions.next().is_some()
            && definitions.next().is_none())
        .then_some(prices)
    }
}
