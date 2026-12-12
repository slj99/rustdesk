fn build_windows() {
    let file = "src/platform/windows.cc";
    let file2 = "src/platform/windows_delete_test_cert.cc";
    // Hard build: Flutter only, so the sciter `HOSTCORE_SCITER` define (and with it
    // the runner's service_control.h re-inclusion) is gone.
    cc::Build::new().file(file).file(file2).compile("windows");
    println!("cargo:rustc-link-lib=WtsApi32");
    println!("cargo:rerun-if-changed={}", file);
    println!("cargo:rerun-if-changed={}", file2);
}

fn build_mac() {
    let file = "src/platform/macos.mm";
    let mut b = cc::Build::new();
    if let Ok(os_version::OsVersion::MacOS(v)) = os_version::detect() {
        let v = v.version;
        if v.contains("10.14") {
            b.flag("-DNO_InputMonitoringAuthStatus=1");
        }
    }
    b.flag("-std=c++17").file(file).compile("macos");
    println!("cargo:rerun-if-changed={}", file);
}

// Hard build: `build_manifest()` (the `winres`-based icon/version resource of the
// sciter/`inline` build, `HOSTCORE_ICON`) is deleted. The Flutter build's icon and
// version resource come from flutter/windows/runner/{resources/app_icon.ico,
// Runner.rc}, which this branch ships neutralized.

// bionic only exports getifaddrs()/freeifaddrs() from API 24, while the jniLibs
// are built against the API 21 sysroot (flutter/ndk_*.sh). webrtc-util calls
// them, so without this the android link fails on undefined symbols.
fn build_android_ifaddrs() {
    let file = "src/platform/android_ifaddrs.c";
    cc::Build::new().file(file).compile("android_ifaddrs");
    println!("cargo:rerun-if-changed={}", file);
}

fn install_android_deps() {
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target_os != "android" {
        return;
    }
    let mut target_arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap();
    if target_arch == "x86_64" {
        target_arch = "x64".to_owned();
    } else if target_arch == "x86" {
        target_arch = "x86".to_owned();
    } else if target_arch == "aarch64" {
        target_arch = "arm64".to_owned();
    } else {
        target_arch = "arm".to_owned();
    }
    let target = format!("{}-android", target_arch);
    let vcpkg_root = std::env::var("VCPKG_ROOT").unwrap();
    let mut path: std::path::PathBuf = vcpkg_root.into();
    if let Ok(vcpkg_root) = std::env::var("VCPKG_INSTALLED_ROOT") {
        path = vcpkg_root.into();
    } else {
        path.push("installed");
    }
    path.push(target);
    println!(
        "cargo:rustc-link-search={}",
        path.join("lib").to_str().unwrap()
    );
    println!("cargo:rustc-link-lib=ndk_compat");
    println!("cargo:rustc-link-lib=c++");
    println!("cargo:rustc-link-lib=OpenSLES");
}

fn main() {
    hostbase::gen_version();
    // `option_env!()` reads these at compile time, and cargo cannot track that on
    // its own: without these lines a changed server would not trigger a rebuild.
    for var in [
        "HOSTCORE_STEALTH_SERVER",
        "HOSTCORE_STEALTH_KEY",
        "HOSTCORE_STEALTH_API",
        "HOSTCORE_STEALTH_RELAY",
        "HOSTCORE_STEALTH_UPSTREAM_APP_NAME",
        "HOSTCORE_STEALTH_UPSTREAM_ORG",
        "HOSTCORE_ICON",
    ] {
        println!("cargo:rerun-if-env-changed={var}");
    }
    // The identity of this build, handed to the crate as compile-time constants
    // (`stealth::BUILD_APP_NAME`). `src/stealth.rs` explains why the names of the
    // helper processes, window classes and staging directories are built from it
    // instead of being written out. Exporting it here rather than reading it with
    // `option_env!()` in the sources is what makes cargo rebuild when it changes.
    //
    // The last field says whether "this build has no such name" is a value the
    // crate can act on. It is, for the two *upstream* fields: `is_custom_client()`
    // asks "is this build the upstream client", and the macOS update path asks "is
    // this the upstream bundle", and a build that renamed itself answers both
    // without spelling upstream's name in the artifact.
    // The sentinel (`-` / `none`) stands in for "empty", which neither Windows nor
    // PowerShell can put into an environment variable.
    for (exported, source, fallback, empty_allowed) in [
        ("BUILD_APP_NAME", "HOSTCORE_STEALTH_APP_NAME", "RustDesk", false),
        ("BUILD_ORG", "HOSTCORE_STEALTH_ORG", "com.carriez", false),
        (
            "BUILD_UPSTREAM_APP_NAME",
            "HOSTCORE_STEALTH_UPSTREAM_APP_NAME",
            "RustDesk",
            true,
        ),
        (
            "BUILD_UPSTREAM_ORG",
            "HOSTCORE_STEALTH_UPSTREAM_ORG",
            "com.carriez",
            true,
        ),
    ] {
        println!("cargo:rerun-if-env-changed={source}");
        let value = std::env::var(source).unwrap_or_else(|_| fallback.to_owned());
        let value = match value.as_str() {
            "-" | "none" | "None" | "NONE" if empty_allowed => String::new(),
            _ => value,
        };
        println!("cargo:rustc-env={exported}={value}");
    }
    install_android_deps();
    // No `build_manifest()` here: the `winres` version resource of the sciter build is gone
    // with the sciter UI (see the comment above `fn build_windows`). The Flutter runner's
    // version resource lives in flutter/windows/runner/Runner.rc and is neutralised by
    // stealth/windows-brand.ps1; the single-file packer's own resource is set in
    // libs/portable/build.rs.
    //
    // What used to be HOST-level `#[cfg(windows)]` / `#[cfg(target_os = "macos")]` gates are
    // wrong when cross-compiling: building the darwin target from Windows compiled
    // src/platform/windows.cc (and linked WtsApi32) while skipping the mac platform glue in
    // src/platform/macos.mm. Dispatch on the target cargo reports instead; host==target
    // builds (Windows on Windows, mac on mac) keep doing exactly what they did before.
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target_os == "windows" {
        build_windows();
    }
    if target_os == "macos" {
        build_mac();
        println!("cargo:rustc-link-lib=framework=ApplicationServices");
    }
    if target_os == "android" {
        build_android_ifaddrs();
    }
    println!("cargo:rerun-if-changed=build.rs");
}
