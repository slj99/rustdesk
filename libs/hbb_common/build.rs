fn main() {
    let out_dir = format!("{}/protos", std::env::var("OUT_DIR").unwrap());

    std::fs::create_dir_all(&out_dir).unwrap();

    // Identity of this build; `src/config.rs` and `src/lib.rs` read these names.
    //
    // Reading the variables here instead of with `option_env!()` in the sources is
    // what makes a rename actually happen: cargo hashes the `cargo:rustc-env` values
    // into the crate's fingerprint, while an `option_env!()` in a source file is
    // invisible to cargo and a renamed build would silently reuse stale objects.
    for (exported, source, fallback) in [
        (
            "HBB_IDENTITY_APP_NAME",
            "RUSTDESK_STEALTH_APP_NAME",
            "RustDesk",
        ),
        ("HBB_IDENTITY_ORG", "RUSTDESK_STEALTH_ORG", "com.carriez"),
        (
            "HBB_IDENTITY_DOCS",
            "RUSTDESK_STEALTH_DOCS",
            "https://rustdesk.com/docs/en/",
        ),
        (
            "HBB_IDENTITY_SERVER",
            "RUSTDESK_STEALTH_SERVER",
            "rs-ny.rustdesk.com",
        ),
        (
            "HBB_IDENTITY_KEY",
            "RUSTDESK_STEALTH_KEY",
            "OeVuKk5nlHiXp+APNn0Y3pC1Iwpwn44JGqrQCsWqmBw=",
        ),
        (
            "HBB_IDENTITY_UPDATE_HOST",
            "RUSTDESK_STEALTH_UPDATE_HOST",
            "https://api.rustdesk.com/version/latest",
        ),
        (
            "HBB_IDENTITY_PORT_BASE",
            "RUSTDESK_STEALTH_PORT_BASE",
            "21116",
        ),
        (
            "HBB_IDENTITY_VER_TYPE_CLIENT",
            "RUSTDESK_STEALTH_VER_TYPE",
            "rustdesk-client",
        ),
        (
            "HBB_IDENTITY_VER_TYPE_SERVER",
            "RUSTDESK_STEALTH_VER_TYPE",
            "rustdesk-server",
        ),
    ] {
        println!("cargo:rerun-if-env-changed={source}");
        let value = std::env::var(source).unwrap_or_else(|_| fallback.to_owned());
        println!("cargo:rustc-env={exported}={value}");
    }

    protobuf_codegen::Codegen::new()
        .pure()
        .out_dir(out_dir)
        .inputs(["protos/rendezvous.proto"])
        .include("protos")
        .customize(protobuf_codegen::Customize::default().tokio_bytes(true))
        .run()
        .expect("Codegen failed.");
}
