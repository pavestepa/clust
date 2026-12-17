//! Synchronous boundary to the Clust compiler linked into the CLI.
use std::ffi::{c_char, c_int, CString, OsString};
use std::os::unix::ffi::OsStrExt;
use std::sync::Mutex;

unsafe extern "C" {
    fn clust_native_main(argc: c_int, argv: *const *const c_char, coli_only: c_int) -> c_int;
}

/// The POSIX adapter borrows the argument strings until the compiler returns.
pub fn run(args: &[OsString], coli_only: bool) -> Result<u8, String> {
    static INVOCATION: Mutex<()> = Mutex::new(());
    let exe = std::env::current_exe().map_err(|err| err.to_string())?;
    let strings = std::iter::once(exe.as_os_str())
        .chain(args.iter().map(|arg| arg.as_os_str()))
        .map(|arg| CString::new(arg.as_bytes()).map_err(|err| err.to_string()))
        .collect::<Result<Vec<_>, _>>()?;
    let count = c_int::try_from(strings.len()).map_err(|_| "too many arguments")?;
    let mut argv: Vec<_> = strings.iter().map(|s| s.as_ptr()).collect();
    argv.push(std::ptr::null());
    let _guard = INVOCATION
        .lock()
        .map_err(|_| "compiler invocation failed")?;
    // SAFETY: argv is null-terminated, all strings outlive the call, and only
    // this invocation can access the adapter's process-local argument state.
    let code = unsafe { clust_native_main(count, argv.as_ptr(), coli_only.into()) };
    Ok(u8::try_from(code).unwrap_or(1))
}

/// Compiler-build optimizations active in this binary.
pub const PLAN: &str = env!("CLUST_NATIVE_PLAN");
