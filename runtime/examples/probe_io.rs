//! Print the actual platform backend without starting network traffic.
#[cfg(any(target_os = "linux", target_os = "macos"))]
fn main() -> std::io::Result<()> {
    let driver = clust_runtime::io::IoDriver::new(clust_runtime::io::Backend::Auto, 8)?;
    if let Some(reason) = driver.fallback_reason() {
        eprintln!("preferred backend unavailable: {reason}");
    }
    println!("{:?}", driver.backend());
    Ok(())
}
#[cfg(not(any(target_os = "linux", target_os = "macos")))]
fn main() {
    eprintln!("no native I/O backend for this platform");
    std::process::exit(2);
}
