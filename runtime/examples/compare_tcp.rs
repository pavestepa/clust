//! End-to-end TCP loopback echo comparison using a single runtime worker.
//! Clients are identical blocking threads in all measured configurations.
#[cfg(any(target_os = "linux", target_os = "macos"))]
mod tcp_bench;

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn main() -> std::io::Result<()> {
    tcp_bench::run(&std::env::args().skip(1).collect::<Vec<_>>())
}

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
fn main() {
    eprintln!("TCP comparison requires Linux or macOS");
    std::process::exit(2);
}
