use core.result.Result;
use core.string.String;
use core.time.{Instant, Duration, instant};
use core.json.{Value, object, array, integer, text};

extern "C" fn clust_std_usage_v1(metric: i32): i64;

[Copy] pub struct Usage {
    pub pid: i64
    pub user_us: i64
    pub system_us: i64
    pub peak_bytes: i64
    pub switches: i64
    pub major_faults: i64

    new(pid: i64, user: i64, system: i64, peak: i64, switches: i64, faults: i64) {
        self.pid = pid;
        self.user_us = user;
        self.system_us = system;
        self.peak_bytes = peak;
        self.switches = switches;
        self.major_faults = faults;
    }

    pub json(self): Value {
        var doc = object();
        doc.put(String.new("pid"), integer(self.pid));
        doc.put(String.new("user_us"), integer(self.user_us));
        doc.put(String.new("system_us"), integer(self.system_us));
        doc.put(String.new("peak_bytes"), integer(self.peak_bytes));
        doc.put(String.new("context_switches"), integer(self.switches));
        doc.put(String.new("major_faults"), integer(self.major_faults));
        return doc;
    }
}

pub fn snapshot(): Result<Usage, i32> {
    unsafe* {
        let user = clust_std_usage_v1(1);
        let system = clust_std_usage_v1(2);
        let peak = clust_std_usage_v1(3);
        let switches = clust_std_usage_v1(4);
        let faults = clust_std_usage_v1(5);
        if user < 0 || system < 0 || peak < 0 || switches < 0 || faults < 0 { return Result.Err(-8); }
        return Result.Ok(Usage.new(clust_std_usage_v1(0), user, system, peak, switches, faults));
    }
}

class Sample {
    pub name: String
    pub elapsed: Duration
    pub cpu: i64
    new(name: String, elapsed: Duration, cpu: i64) {
        self.name = name;
        self.elapsed = elapsed;
        self.cpu = cpu;
    }
}

pub class Profile {
    since: Instant
    usage: Usage
    samples: Array<Sample>

    new(since: Instant, usage: Usage) {
        self.since = since;
        self.usage = usage;
        let samples: Array<Sample> = [];
        self.samples = samples;
    }

    pub len(self): usize { return self.samples.len(); }

    pub lap(var self, name: String): Result<Duration, i32> {
        let end = match instant() {
            Result.Ok(t) => t,
            Result.Err(e) => { return Result.Err(e); },
        };
        let duration = match end.duration_since(self.since) {
            Result.Ok(d) => d,
            Result.Err(e) => { return Result.Err(e); },
        };
        let after = match snapshot() {
            Result.Ok(u) => u,
            Result.Err(e) => { return Result.Err(e); },
        };
        let cpu = (after.user_us - self.usage.user_us) + (after.system_us - self.usage.system_us);
        self.samples.push(Sample.new(name.clone(), duration, cpu));
        self.usage = after;
        self.since = end;
        return Result.Ok(duration);
    }

    pub report(self): Value {
        var items = array();
        var i: usize = 0;
        while i < self.samples.len() {
            let ref sample = self.samples.at(i);
            var item = object();
            item.put(String.new("name"), text(sample.name));
            item.put(String.new("elapsed_ns"), integer(sample.elapsed.as_nanos() as i64));
            item.put(String.new("cpu_us"), integer(sample.cpu));
            items.push(item);
            i += 1;
        }
        var doc = self.usage.json();
        doc.put(String.new("laps"), items);
        return doc;
    }
}

pub fn start(): Result<Profile, i32> {
    let usage = match snapshot() {
        Result.Ok(value) => value,
        Result.Err(e) => { return Result.Err(e); },
    };
    return match instant() {
        Result.Ok(t) => Result.Ok(Profile.new(t, usage)),
        Result.Err(e) => Result.Err(e),
    };
}
