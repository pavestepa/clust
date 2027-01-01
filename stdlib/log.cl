use core.string.String;
use core.result.Result;

pub enum Level { Debug, Info, Warn, Error, Off }

fn priority(level: Level): i32 {
    return match level {
        Level.Debug => 0,
        Level.Info => 1,
        Level.Warn => 2,
        Level.Error => 3,
        Level.Off => 4,
    };
}

// Each logger has its own threshold. Logging never writes to stdout.
pub class Logger {
    threshold: i32

    new(minimum: Level) { self.threshold = priority(minimum); }

    pub enabled(self, level: Level): bool {
        let rank = priority(level);
        return rank >= self.threshold && rank < 4;
    }

    pub log(self, level: Level, message: String): Result<(), i32> {
        if !self.enabled(level) { return Result.Ok(()); }
        let prefix = match level {
            Level.Debug => "DEBUG ",
            Level.Info => "INFO ",
            Level.Warn => "WARN ",
            Level.Error => "ERROR ",
            Level.Off => "",
        };
        var line = String.new(prefix);
        line.append_string(message);
        line.append("\n");
        return core.io.stderr().write_text(line);
    }
}

pub fn error(message: String): Result<(), i32> {
    let minimum = Level.Error;
    let logger = Logger.new(minimum);
    return logger.log(Level.Error, message);
}
