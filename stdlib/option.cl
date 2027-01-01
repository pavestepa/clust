// Absence is explicit; Some owns its payload subject to ordinary inference.
pub enum Option<T> {
    None,
    Some(T),
}

pub fn is_some<T>(value: Option<T>): bool {
    return match value {
        Option.Some(_) => true,
        Option.None => false,
    };
}

pub fn unwrap_or<T>(value: Option<T>, fallback: T): T {
    return match value {
        Option.Some(value) => value,
        Option.None => fallback,
    };
}

pub fn is_none<T>(value: Option<T>): bool {
    return !is_some(value);
}

pub fn map<T, U>(value: Option<T>, transform: (T) => U): Option<U> {
    return match value {
        Option.Some(item) => Option.Some(transform(item)),
        Option.None => Option.None,
    };
}

pub fn and_then<T, U>(value: Option<T>, next: (T) => Option<U>): Option<U> {
    return match value {
        Option.Some(item) => next(item),
        Option.None => Option.None,
    };
}

pub fn unwrap_or_else<T>(value: Option<T>, fallback: () => T): T {
    return match value {
        Option.Some(item) => item,
        Option.None => fallback(),
    };
}

pub fn filter<T: Copy>(value: Option<T>, keep: (T) => bool): Option<T> {
    return match value {
        Option.Some(item) => if keep(item) { Option<T>.Some(item) } else { Option<T>.None },
        Option.None => Option.None,
    };
}
