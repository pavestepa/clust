use super::stdlib::{exercise, programs};
use super::*;

#[test]
fn patterns_records_xml_and_templates() {
    exercise(include_str!("../fixtures/stdlib/formats.cl"), b"");
}

#[test]
fn calendar_epoch_boundaries_gaps_folds_and_future_rules() {
    exercise(include_str!("../fixtures/stdlib/calendar.cl"), b"");
}

#[test]
fn bounded_compression_and_external_streams() {
    exercise(include_str!("../fixtures/stdlib/compression.cl"), b"");
}

#[test]
fn process_usage_and_monotonic_laps() {
    exercise(include_str!("../fixtures/stdlib/profile.cl"), b"");
}

#[test]
fn prepared_statements_typed_columns_and_transactions() {
    exercise(include_str!("../fixtures/stdlib/sql.cl"), b"");
}

fn app(p: &Project) -> Command {
    let mut command = Command::new(p.0.join("app"));
    command.current_dir(&p.0);
    command
}

#[test]
fn openssl_digests_macs_and_authenticated_envelopes() {
    let required = Command::new("pkg-config")
        .args(["--atleast-version=3.0", "openssl"])
        .status()
        .is_ok_and(|s| s.success());
    programs(include_str!("../fixtures/stdlib/crypto.cl"), |p| {
        let output = app(p).output().unwrap();
        if !required && output.status.code() == Some(77) {
            eprintln!("OpenSSL 3 unavailable, checked explicit provider failure");
            return;
        }
        assert!(output.status.success(), "{output:?}");
    });
}

#[test]
fn report_groups_csv_escapes_text_and_writes_valid_gzip() {
    programs(
        include_str!("../../../examples/data_report/report.cl"),
        |p| {
            let csv = p.0.join("events.csv");
            fs::write(
                &csv,
                include_bytes!("../../../examples/data_report/events.csv"),
            )
            .unwrap();
            let out = app(p).args(["events.csv", "report.gz"]).output().unwrap();
            assert!(out.status.success(), "{out:?}");
            let report = String::from_utf8(out.stdout).unwrap();
            for lap in ["import", "render", "write"] {
                assert!(report.contains(&format!("\"name\":\"{lap}\"")), "{report}");
            }
            let html = Command::new("gzip")
                .current_dir(&p.0)
                .args(["-cd", "report.gz"])
                .output()
                .unwrap();
            assert!(html.status.success());
            let body = String::from_utf8(html.stdout).unwrap();
            assert!(body.contains("<li>Books &amp; prints (read) &times; 2</li>"));
            assert!(body.contains("<li>Music, film (write) &times; 1</li>"));
            fs::write(csv, "invalid,read,Books\n").unwrap();
            let bad = app(p).args(["events.csv", "bad.gz"]).output().unwrap();
            assert_eq!(bad.status.code(), Some(1));
            assert_eq!(bad.stderr, b"Cannot import event records\n");
            assert!(!p.0.join("bad.gz").exists());
        },
    );
}
