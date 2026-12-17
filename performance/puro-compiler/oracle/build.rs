// Expose the private parser only to this adapter. Copy the pinned source
// verbatim into Cargo's build directory, preserving Rust module discovery.
use std::{
    env, fs,
    path::{Path, PathBuf},
};
fn copy_modules(src: &Path, dest: &Path) {
    fs::create_dir_all(dest).unwrap();
    for entry in fs::read_dir(src).unwrap() {
        let entry = entry.unwrap();
        let path = entry.path();
        let target = dest.join(entry.file_name());
        if path.is_dir() {
            copy_modules(&path, &target);
        } else if path
            .extension()
            .is_some_and(|ext| ext == "rs" || ext == "ll")
        {
            fs::copy(path, target).unwrap();
        }
    }
}
fn main() {
    let manifest = fs::read_to_string("Cargo.toml").unwrap();
    let src = PathBuf::from(
        manifest
            .split("clust-frontend = { path = \"")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap(),
    )
    .join("src");
    let dest = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("internal");
    println!("cargo:rerun-if-changed={}", src.display());
    copy_modules(&src.join("parser"), &dest);
    fs::copy(src.join("parser.rs"), dest.join("mod.rs")).unwrap();
    fs::copy(
        src.join("modules/visibility.rs"),
        dest.join("visibility.rs"),
    )
    .unwrap();
    println!("cargo:rustc-check-cfg=cfg(matched)");
    if env::var("CARGO_PKG_NAME").unwrap() == "puro-project-oracle" {
        println!("cargo:rustc-cfg=matched");
        let root = src.join("../../core/src").canonicalize().unwrap();
        println!("cargo:rerun-if-changed={}", root.display());
        println!("cargo:rerun-if-changed=probe.rs");
        let runtime = root.join("../../../../runtime/src");
        println!("cargo:rerun-if-changed={}", runtime.display());
        let out = dest.parent().unwrap();
        let core = out.join("compiler/rust/core/src");
        copy_modules(&root, &core);
        copy_modules(&runtime, &out.join("runtime/src"));
        let mut source = fs::read_to_string(root.join("check.rs")).unwrap();
        source.push_str(&fs::read_to_string("probe.rs").unwrap());
        println!("cargo:rerun-if-changed=bodies.rs");
        source.push_str(&fs::read_to_string("bodies.rs").unwrap());
        println!("cargo:rerun-if-changed=flow.rs");
        source.push_str(&fs::read_to_string("flow.rs").unwrap());
        fs::write(core.join("check.rs"), source).unwrap();
        // Keep the original lowerer intact. The second entry exposes
        // all emitted blocks before the separate reachability analysis.
        let lower = core.join("mir/lower.rs");
        let mut code = fs::read_to_string(&lower).unwrap();
        let body = &code[code.find("pub fn lower(").unwrap()..code.find("struct Builder").unwrap()];
        assert_eq!(body.matches("reachability::prune(").count(), 1);
        let raw = body
            .replace("fn lower(", "fn raw_lower(")
            .replace("function(", "raw_function(")
            .replace("reachability::prune(&mut builder.function);", "");
        code.push_str(&raw);
        fs::write(lower, code).unwrap();
        let mir = core.join("mir.rs");
        let code = fs::read_to_string(&mir).unwrap();
        fs::write(mir, format!("{code}\npub(crate) use lower::raw_lower;\n")).unwrap();
        println!("cargo:rerun-if-changed=signatures.rs");
        let pipeline = core.join("check/pipeline.rs");
        let mut source = fs::read_to_string(&pipeline).unwrap();
        // Preserve the actual queue, retries and audits from the matched
        // host. Stop the additional test entry just before MIR inference.
        let (_, pass) = source.split_once("pub(super) fn check_pass(").unwrap();
        let (body, _) = pass
            .split_once("    let pass = contracts::verify(")
            .unwrap();
        assert_eq!(body.matches("Pass::Retry(").count(), 2);
        assert!(body.contains("Result<Pass, Vec<Diagnostic>>"));
        let test = body
            .replace(
                "Result<Pass, Vec<Diagnostic>>",
                "Result<std::result::Result<Vec<TypedNode>,ReturnContracts>, Vec<Diagnostic>>",
            )
            .replace("Pass::Retry(", "Err(")
            .replace("    info: Option", "    _info: Option");
        source.push_str(&format!("\npub(super) fn body_pass({test}Ok(Ok(program.functions.iter().map(|f| TypedNode::function(f,&nominals)).collect()))\n}}\n"));
        let flow = test.replace("Vec<TypedNode>", "Vec<u8>");
        source.push_str(&format!(
            "\npub(super) fn flow_pass(phase: u8, {flow}Ok(Ok(FlowBytes::program(&program,&nominals,phase)))\n}}\n"
        ));
        source.push_str(&fs::read_to_string("signatures.rs").unwrap());
        fs::write(pipeline, source).unwrap();
    }
    let contracts = src.join("../../core/src/check/construction_contracts");
    println!("cargo:rerun-if-changed={}", contracts.display());
    println!(
        "cargo:rerun-if-changed={}",
        contracts.with_extension("rs").display()
    );
    copy_modules(&contracts, &dest.join("contracts"));
    fs::copy(
        contracts.with_extension("rs"),
        dest.join("contracts/mod.rs"),
    )
    .unwrap();
    let check = src.join("../../core/src/check");
    println!("cargo:rerun-if-changed={}", check.display());
    copy_modules(&check.join("closures"), &dest.join("closures"));
    fs::copy(check.join("closures.rs"), dest.join("closures/mod.rs")).unwrap();
    let uses = fs::read_to_string(check.join("uses.rs")).unwrap();
    fs::write(
        dest.join("uses.rs"),
        uses.split("impl Checker").next().unwrap(),
    )
    .unwrap();
    fs::write(
        dest.join("adapter.rs"),
        format!(
            "#[allow(dead_code,unused_imports)] #[path={:?}] mod internal; #[allow(dead_code)] #[path={:?}] mod visibility; #[path={:?}] mod contracts; #[allow(dead_code,unused_imports)] #[path={:?}] mod closures; #[allow(dead_code)] #[path={:?}] mod uses;",
            dest.join("mod.rs"), dest.join("visibility.rs"), dest.join("contracts/mod.rs"), dest.join("closures/mod.rs"), dest.join("uses.rs")
        ),
    )
    .unwrap();
}
