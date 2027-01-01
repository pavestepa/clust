// Recoverable failure carries an explicit error value.
pub enum Result<T, E> {
    Ok(T),
    Err(E),
}

pub fn is_ok<T, E>(value: Result<T, E>): bool {
    return match value {
        Result.Ok(_) => true,
        Result.Err(_) => false,
    };
}

pub fn is_err<T, E>(value: Result<T, E>): bool {
    return !is_ok(value);
}

pub fn map<T, E, U>(value: Result<T, E>, transform: (T) => U): Result<U, E> {
    return match value {
        Result.Ok(item) => Result.Ok(transform(item)),
        Result.Err(error) => Result.Err(error),
    };
}

pub fn map_err<T, E, F>(value: Result<T, E>, transform: (E) => F): Result<T, F> {
    return match value {
        Result.Ok(item) => Result.Ok(item),
        Result.Err(error) => Result.Err(transform(error)),
    };
}

pub fn and_then<T, E, U>(value: Result<T, E>, next: (T) => Result<U, E>): Result<U, E> {
    return match value {
        Result.Ok(item) => next(item),
        Result.Err(error) => Result.Err(error),
    };
}

pub fn unwrap_or<T, E>(value: Result<T, E>, fallback: T): T {
    return match value {
        Result.Ok(item) => item,
        Result.Err(_) => fallback,
    };
}
