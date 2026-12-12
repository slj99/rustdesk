fn main() {
    // Identity of this build, the same `RUSTDESK_STEALTH_APP_NAME` the main crate and
    // `libs/hbb_common` read. The packer needs it because it has to agree with the
    // payload about names that cannot be passed at run time: the prefix of the
    // verified-update files it deletes, the fallback name of its extraction
    // directory and the process name it kills on extraction.
    //
    // `cargo:rustc-env` rather than `option_env!()` in the sources, so that cargo
    // notices the change and rebuilds instead of reusing a stale packer.
    println!("cargo:rerun-if-env-changed=RUSTDESK_STEALTH_APP_NAME");
    println!("cargo:rerun-if-env-changed=RUSTDESK_STEALTH_ORG");
    println!("cargo:rerun-if-env-changed=RUSTDESK_ICON");
    let app_name =
        std::env::var("RUSTDESK_STEALTH_APP_NAME").unwrap_or_else(|_| "RustDesk".to_owned());
    println!("cargo:rustc-env=BUILD_APP_NAME={app_name}");

    #[cfg(windows)]
    {
        use std::io::Write;
        // The version resource is the first thing a file-properties dialog, an
        // antivirus report or a curious user reads, so the upstream values that
        // `winres` picks up from `[package.metadata.winres]` ("RustDesk Remote
        // Desktop", "Purslane Tech Pte. Ltd.") are replaced with this build's
        // identity. `WindowsResource::new()` reads Cargo.toml first, so these
        // `set()` calls win, and an empty value drops the entry from the resource.
        let org = std::env::var("RUSTDESK_STEALTH_ORG")
            .unwrap_or_else(|_| "Purslane Tech Pte. Ltd.".to_owned());
        let mut res = winres::WindowsResource::new();
        res.set("ProductName", &app_name)
            .set("FileDescription", &app_name)
            .set("InternalName", &app_name)
            .set("OriginalFilename", &format!("{app_name}.exe"))
            .set("CompanyName", &org)
            .set("LegalCopyright", "");
        // A stealth build ships a neutral (blank) icon instead of the product logo,
        // both for the packer and for the payload it carries.
        let icon =
            std::env::var("RUSTDESK_ICON").unwrap_or_else(|_| "../../res/icon.ico".to_owned());
        res.set_icon(icon.as_str())
            .set_language(winapi::um::winnt::MAKELANGID(
                winapi::um::winnt::LANG_ENGLISH,
                winapi::um::winnt::SUBLANG_ENGLISH_US,
            ))
            .set_manifest_file("../../res/manifest.xml");
        match res.compile() {
            Err(e) => {
                write!(std::io::stderr(), "{}", e).unwrap();
                std::process::exit(1);
            }
            Ok(_) => {}
        }
    }
}
