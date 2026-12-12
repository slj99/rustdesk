fn main() {
    let out_dir = format!("{}/protos", std::env::var("OUT_DIR").unwrap());

    std::fs::create_dir_all(&out_dir).unwrap();

    // Identity of this build; `src/config.rs` and `src/lib.rs` read these names.
    //
    // Reading the variables here instead of with `option_env!()` in the sources is
    // what makes a rename actually happen: cargo hashes the `cargo:rustc-env` values
    // into the crate's fingerprint, while an `option_env!()` in a source file is
    // invisible to cargo and a renamed build would silently reuse stale objects.
    //
    // The last field says whether "this build has no such name" is a value the crate
    // can act on. It is, for the documentation host (a build that shows no help link
    // at all), for the predefined relay server (a build that dials no server until one
    // is configured) and for the update-check names. It is not a value for the app
    // name, the organisation or the port base, which always need something.
    //
    // An empty value has to be spelled with a sentinel: neither Windows nor PowerShell
    // can carry an environment variable that is set to nothing -- `$env:X = ''` deletes
    // the variable -- so an unset variable and an intentionally empty one cannot be
    // told apart. `-` and `none` mean empty; leaving the variable unset keeps the
    // upstream name in the binary.
    const NO_VALUE: [&str; 3] = ["", "-", "none"];
    for (exported, source, fallback, empty_allowed) in [
        (
            "HBB_IDENTITY_APP_NAME",
            "RUSTDESK_STEALTH_APP_NAME",
            "RustDesk",
            false,
        ),
        (
            "HBB_IDENTITY_ORG",
            "RUSTDESK_STEALTH_ORG",
            "com.carriez",
            false,
        ),
        (
            "HBB_IDENTITY_DOCS",
            "RUSTDESK_STEALTH_DOCS",
            "https://rustdesk.com/docs/en/",
            true,
        ),
        (
            "HBB_IDENTITY_SERVER",
            "RUSTDESK_STEALTH_SERVER",
            "rs-ny.rustdesk.com",
            true,
        ),
        (
            "HBB_IDENTITY_KEY",
            "RUSTDESK_STEALTH_KEY",
            "OeVuKk5nlHiXp+APNn0Y3pC1Iwpwn44JGqrQCsWqmBw=",
            true,
        ),
        (
            "HBB_IDENTITY_UPDATE_HOST",
            "RUSTDESK_STEALTH_UPDATE_HOST",
            "https://api.rustdesk.com/version/latest",
            true,
        ),
        (
            "HBB_IDENTITY_PORT_BASE",
            "RUSTDESK_STEALTH_PORT_BASE",
            "21116",
            false,
        ),
        (
            "HBB_IDENTITY_VER_TYPE_CLIENT",
            "RUSTDESK_STEALTH_VER_TYPE",
            "rustdesk-client",
            true,
        ),
        (
            "HBB_IDENTITY_VER_TYPE_SERVER",
            "RUSTDESK_STEALTH_VER_TYPE",
            "rustdesk-server",
            true,
        ),
    ] {
        println!("cargo:rerun-if-env-changed={source}");
        let value = match std::env::var(source) {
            Ok(v)
                if empty_allowed && NO_VALUE.contains(&v.trim().to_ascii_lowercase().as_str()) =>
            {
                String::new()
            }
            Ok(v) => v,
            Err(_) => fallback.to_owned(),
        };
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
