#![cfg_attr(
    all(not(debug_assertions), target_os = "windows"),
    windows_subsystem = "windows"
)]

use librustdesk::*;

// Hard-deleted in this branch: the sciter UI (`src/ui*`) and with it the
// non-Flutter `main()` / `ui::start` path. This build is Flutter-only (the
// `flutter` feature is in `default` now): the desktop entry points are the
// platform runners, which call `rustdesk_core_main[_args]` (src/flutter.rs) and
// get a null/false return in a stealth build, i.e. no window and no Flutter
// engine at all. Windows `--service-control` never reaches Rust here, the C++
// runner handles it (flutter/windows/runner/service_control.h:159).
#[cfg(any(target_os = "android", target_os = "ios", feature = "flutter"))]
fn main() {
    if !common::global_init() {
        eprintln!("Global initialization failed.");
        return;
    }
    common::test_rendezvous_server();
    common::test_nat_type();
    common::global_clean();
}

// Fallback for `--no-default-features` (no `flutter`): without this there is no
// `main` at all in this bin and cargo fails with "main function not found"
// (E0601) -- which also breaks `cargo test`, since it builds the bins first.
// What is left here is a headless CLI: everything that does not need a window
// still runs through `core_main()` (`--stealth`, `--get-id`, `--option`,
// `--install`, `--service`, ...); only a command that would open the UI stops.
#[cfg(not(any(target_os = "android", target_os = "ios", feature = "flutter")))]
fn main() -> std::process::ExitCode {
    let exit_code = match core_main::core_main() {
        Some(core_main::CoreMainAction::StartUi(_)) => {
            eprintln!(
                "This build has no built-in UI: run the Flutter runner \
                 (flutter/build/.../rustdesk.exe) or build with `--features flutter`."
            );
            std::process::ExitCode::FAILURE
        }
        Some(core_main::CoreMainAction::ExitFailure(err)) => {
            eprintln!("Command failed: {err}");
            hbb_common::log::error!("Command failed: {err}");
            std::process::ExitCode::FAILURE
        }
        None => std::process::ExitCode::SUCCESS,
    };
    common::global_clean();
    exit_code
}
