// Stealth ("隐密") mode.
//
// A stealth build has no visible surface at all: no main window, no connection
// manager window, no tray icon, no taskbar entry, no logo/branding. The only
// thing that ever shows a window is the run-up to the first authorization
// (install + boot service + permanent password). After that a launch only makes
// sure the background runner is alive and exits without creating a window.
//
// Three gates decide everything below:
//   1. build time   `cargo build --features stealth`      -> STEALTH_BUILD
//   2. run time     option `stealth-mode` = `Y` / `N`     -> per-user escape
//   3. marker       option `stealth-authorized` = `Y`     -> written by
//                   `--stealth authorize`, i.e. "首次授权已完成"
use base::config::keys;
use hbb_common::config::Config;
// Not cfg'd: `apply_baked_server()` runs on Android/iOS too and logs there.
use hbb_common::log;
// Only the desktop option pushes need a map.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use std::collections::HashMap;

/// True when the binary was compiled with `--features stealth`.
///
/// The feature is the only gate that is guaranteed to be seen identically by
/// every process of one installation (service, `--server`, `--cm`, `--tray`,
/// GUI), because options live in per-user config files while the feature lives
/// in the binary.
pub const STEALTH_BUILD: bool = cfg!(feature = "stealth");

/// Runtime switch. `Y` turns stealth on in a normal build, `N` turns it off in a
/// stealth build. Anything else means "use the build default".
pub const OPTION_STEALTH: &str = "stealth-mode";
/// Set once the first authorization (install + service + permanent password) is done.
pub const OPTION_STEALTH_AUTHORIZED: &str = "stealth-authorized";
/// Keep a window available for maintenance without rebuilding (`Y`).
pub const OPTION_STEALTH_ALLOW_UI: &str = "stealth-allow-ui";
/// Keep the controlling side (outgoing connections) in a stealth build. Off by default.
pub const OPTION_STEALTH_ALLOW_CLIENT: &str = "stealth-allow-client";
/// Re-assert the predefined server on every start (`Y` default, `N` = leave it alone).
pub const OPTION_PIN_SERVER: &str = "stealth-pin-server";
/// One-off escape hatch for a single process: `RUSTDESK_STEALTH_UI=1 <exe>`.
pub const ENV_STEALTH_UI: &str = "RUSTDESK_STEALTH_UI";

/// Watchdog switch (`Y` default, `N` retires the running watchdogs at their next
/// check). Written by `--stealth guard on|off`.
pub const OPTION_STEALTH_GUARD: &str = "stealth-guard";
/// Subcommand of `--stealth` that *is* the watchdog: `--stealth guard` runs the
/// loop, `--stealth guard <slot>` runs it as the watchdog of that slot.
pub const SUBCOMMAND_GUARD: &str = "guard";
/// The flag every stealth subcommand hangs off (`--stealth <sub>`), spelled once
/// so a process scan and the argument parser cannot drift apart.
pub const ARG_STEALTH: &str = "--stealth";
/// Seconds a watchdog waits between two liveness checks.
pub const GUARD_INTERVAL_SECS: u64 = 20;
/// How many watchdogs watch each other. Killing one of them puts the other back
/// within one interval; killing both is recovered by the boot service (installed
/// builds) or by the next launch of the executable (portable builds).
pub const GUARD_SLOTS: usize = 2;

// Identity of this build comes from `RUSTDESK_STEALTH_APP_NAME` / `_ORG`, exported
// by `build.rs` as `BUILD_APP_NAME` / `BUILD_ORG` (upstream's values when the
// variables are unset). It is the same value `hbb_common::config::APP_NAME` is
// initialised with -- `libs/hbb_common/build.rs` reads the same variables -- so one
// build-time setting renames everything at once: the app/config/log directories, the
// config file names, the Windows service and its display name, the firewall rule, the
// ipc pipes and unix sockets, the window titles and the uni-link scheme.
//
// The names that are *not* derived at runtime from `APP_NAME` -- file names baked into
// a `const`, window classes, staging directories -- spell `env!("BUILD_APP_NAME")`
// inline (`concat!` needs a literal), so a renamed build leaves no name behind that a
// scanner could match on.

/// Options written by `--stealth authorize`, kept here so the CLI and the
/// provisioning scripts agree on one list.
///
/// The first three are what makes `hbb_common::password_security::hide_cm()`
/// true: password-only access, permanent password only, and hiding the
/// connection manager is allowed.
pub const LOCKDOWN_OPTIONS: [(&str, &str); 8] = [
    ("approve-mode", "password"),
    ("verification-method", "use-permanent-password"),
    ("allow-hide-cm", "Y"),
    (keys::OPTION_HIDE_TRAY, "Y"),
    // The service must serve connections after the boot.
    ("stop-service", ""),
    // No update pop-up can appear in a stealth build either.
    (keys::OPTION_ENABLE_CHECK_UPDATE, "N"),
    (keys::OPTION_ALLOW_AUTO_UPDATE, "N"),
    (OPTION_STEALTH, "Y"),
];

/// Server options baked into the binary at compile time, this is the
/// "开机时预定义中转服务器" rule. Build with
/// `RUSTDESK_STEALTH_SERVER` / `_KEY` / `_API` / `_RELAY` set (see
/// `stealth/build-windows.ps1 -Server ... -Key ...`), and every process of this
/// installation writes them into its own config on startup: the ID/rendezvous
/// server, its public key, the API server and an explicit relay server.
///
/// Empty means "not baked", so a build without those env vars behaves exactly as
/// before and the values can be set with `--stealth server ...` instead.
///
/// `match`, not `Option::unwrap_or`: `unwrap_or` is only const-stable since Rust
/// 1.83 and this tree pins `rust-version = "1.75"` (the CI toolchain), where a call
/// inside a `const` is E0015/E0658.
pub const BAKED_SERVER: &str = match option_env!("RUSTDESK_STEALTH_SERVER") {
    Some(v) => v,
    None => "",
};
pub const BAKED_KEY: &str = match option_env!("RUSTDESK_STEALTH_KEY") {
    Some(v) => v,
    None => "",
};
pub const BAKED_API_SERVER: &str = match option_env!("RUSTDESK_STEALTH_API") {
    Some(v) => v,
    None => "",
};
pub const BAKED_RELAY_SERVER: &str = match option_env!("RUSTDESK_STEALTH_RELAY") {
    Some(v) => v,
    None => "",
};

/// `(option key, baked value)` in write order.
pub const SERVER_OPTIONS: [(&str, &str); 4] = [
    (keys::OPTION_CUSTOM_RENDEZVOUS_SERVER, BAKED_SERVER),
    (keys::OPTION_KEY, BAKED_KEY),
    (keys::OPTION_API_SERVER, BAKED_API_SERVER),
    (keys::OPTION_RELAY_SERVER, BAKED_RELAY_SERVER),
];

/// Stealth's own options are compared against `Y` explicitly, because
/// `hbb_common::config::option2bool()` treats an unknown name as "on unless N".
#[inline]
fn switch_on(value: &str) -> bool {
    value == "Y"
}

#[inline]
fn option_on(key: &str) -> bool {
    switch_on(&Config::get_option(key))
}

pub fn is_stealth_build() -> bool {
    STEALTH_BUILD
}

/// The whole switch, free of config and env access so it can be tested.
fn stealth_active(build: bool, mode: &str, env_ui: bool) -> bool {
    if env_ui {
        return false;
    }
    if switch_on(mode) {
        true
    } else if mode == "N" {
        false
    } else {
        build
    }
}

/// Is stealth active for this process run?
///
/// A stealth build can still be switched off for debugging (`stealth-mode=N` or
/// `RUSTDESK_STEALTH_UI=1`); a normal build can be switched on (`stealth-mode=Y`).
pub fn is_stealth() -> bool {
    stealth_active(
        STEALTH_BUILD,
        &Config::get_option(OPTION_STEALTH),
        std::env::var(ENV_STEALTH_UI)
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
            .unwrap_or(false),
    )
}

/// May this process open a window at all?
///
/// `false` once stealth is on and the machine is authorized: that is the
/// "首次授权之后 GUI 永不再出现" rule.
pub fn allow_ui() -> bool {
    if !is_stealth() {
        return true;
    }
    if option_on(OPTION_STEALTH_ALLOW_UI) {
        return true;
    }
    !is_authorized()
}

pub fn allow_client() -> bool {
    option_on(OPTION_STEALTH_ALLOW_CLIENT)
}

/// Has the first authorization already been completed?
///
/// Read from this process' config first, then from the running service: on
/// Windows an installed machine keeps the service config in the system profile,
/// so the marker written by an elevated `--stealth authorize` is only visible to
/// other users' processes through IPC.
pub fn is_authorized() -> bool {
    if option_on(OPTION_STEALTH_AUTHORIZED) {
        return true;
    }
    authorized_from_service()
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn authorized_from_service() -> bool {
    use std::sync::OnceLock;
    static SERVER_AUTHORIZED: OnceLock<bool> = OnceLock::new();
    SERVER_AUTHORIZED
        .get_or_init(|| {
            if !crate::platform::is_installed() {
                return false;
            }
            ipc(
                "reading the authorized marker from the service",
                crate::ipc::get_options,
            )
            .map(|options| {
                options
                    .get(OPTION_STEALTH_AUTHORIZED)
                    .map(|v| v == "Y")
                    .unwrap_or(false)
            })
            .unwrap_or(false)
        })
        .clone()
}

/// The id of this installation; falls back to this process' config when the
/// running host does not answer.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn ipc_id() -> String {
    ipc("reading the id from the service", crate::ipc::get_id).unwrap_or_else(|| Config::get_id())
}

/// Runs one of the `#[tokio::main]` ipc entry points on a worker thread.
///
/// `ipc::get_options()`, `ipc::set_options()`, `ipc::set_permanent_password()` and
/// `ipc::get_id()` look synchronous, but each one builds a single-threaded tokio
/// runtime, and tokio panics when that happens on a thread that already has one
/// ("Cannot start a runtime from within a runtime"). The reads here are reached
/// from install and startup code of every process -- threads we do not own -- so
/// every ipc call goes through this helper and a failure degrades to `None`
/// instead of taking the process down.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn ipc<T, F>(what: &str, f: F) -> Option<T>
where
    T: Send + 'static,
    F: FnOnce() -> T + Send + 'static,
{
    // `UserMainIpcScope` is thread-local (`src/ipc.rs:119-148`), and a root CLI
    // call (`sudo rustdesk --stealth authorize`) relies on it to reach the user's
    // ipc endpoint instead of root's own `/tmp/<app>-0/ipc`. The scope does not
    // follow a new thread, so re-enter it on the worker.
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    let user_main_ipc = crate::ipc::user_main_ipc_active();
    let worker = std::thread::spawn(move || {
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        let _scope = if user_main_ipc {
            Some(crate::ipc::UserMainIpcScope::new())
        } else {
            None
        };
        f()
    });
    match worker.join() {
        Ok(value) => Some(value),
        Err(_) => {
            log::warn!("stealth: {what} failed");
            None
        }
    }
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn authorized_from_service() -> bool {
    false
}

/// Merges `changes` into `current`; an empty value removes that key.
///
/// `ipc::set_options()` *replaces* the option map it receives (and caches what it
/// sent back into this process' config), so a push has to send the merged map --
/// a partial one would delete every option it does not mention.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn merge_options(
    mut current: HashMap<String, String>,
    changes: &[(&str, &str)],
) -> HashMap<String, String> {
    for &(k, v) in changes {
        if v.is_empty() {
            current.remove(k);
        } else {
            current.insert(k.to_owned(), v.to_owned());
        }
    }
    current
}

/// Pushes options into the running service's config. On an installed machine the
/// service keeps its own config file, so a CLI that only writes the local one is
/// invisible to the other processes; `ipc::set_options()` falls back to the local
/// config when no service answers.
///
/// Same merge as upstream's single-key `ipc::set_option()`
/// (`src/ipc.rs`, it calls `get_options()` first).
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn push_options(options: &[(&str, &str)]) {
    let current = match ipc("reading the service options", crate::ipc::get_options) {
        Some(current) => current,
        None => return,
    };
    let map = merge_options(current, options);
    ipc("pushing options to the service", move || {
        if let Err(err) = crate::ipc::set_options(map) {
            log::warn!("stealth: could not push options to the service: {err}");
        }
    });
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn push_options(_options: &[(&str, &str)]) {}

/// Writes one option locally *and* into the running service's config.
///
/// Both are needed on an installed machine: a desktop process reads its own
/// config, while `is_authorized()` and every other process read the service's.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn set_option_everywhere(key: &str, value: &str) {
    Config::set_option(key.to_owned(), value.to_owned());
    push_options(&[(key, value)]);
}

/// Password-only + no tray + no service-stop + the authorized marker.
///
/// Written locally (so this process sees it right away) and through the running
/// service's config (so every other process and the boot service sees it too).
pub fn apply_lockdown() {
    apply_baked_server();
    for (k, v) in LOCKDOWN_OPTIONS {
        Config::set_option(k.to_owned(), v.to_owned());
    }
    Config::set_option(OPTION_STEALTH_AUTHORIZED.to_owned(), "Y".to_owned());
    let mut options: Vec<(&str, &str)> = LOCKDOWN_OPTIONS.to_vec();
    options.push((OPTION_STEALTH_AUTHORIZED, "Y"));
    push_options(&options);
    push_current_server_options();
}

pub fn set_authorized(value: bool) {
    let value = if value { "Y" } else { "" };
    Config::set_option(OPTION_STEALTH_AUTHORIZED.to_owned(), value.to_owned());
    push_options(&[(OPTION_STEALTH_AUTHORIZED, value)]);
}

/// Anything baked at compile time?
pub fn has_baked_server() -> bool {
    SERVER_OPTIONS.iter().any(|(_, baked)| !baked.is_empty())
}

/// The pin is on unless explicitly turned off with `--stealth pin N`.
pub fn pin_server_enabled() -> bool {
    Config::get_option(OPTION_PIN_SERVER) != "N"
}

/// Pure part of [`apply_baked_server()`]: which baked options differ from `current`.
fn patch_for<'a>(
    options: &[(&'a str, &'a str)],
    pinned: bool,
    current: &dyn Fn(&str) -> String,
) -> Vec<(&'a str, &'a str)> {
    if !pinned {
        return Vec::new();
    }
    let mut patch = Vec::new();
    // `&[...]` yields `&(&str, &str)`, so destructure with `&(..)` -- binding `(key,
    // baked)` straight from the reference gives `&&str` items that do not match the
    // return type and cannot be compared to `String`.
    for &(key, baked) in options {
        if baked.is_empty() {
            continue;
        }
        if current(key) != baked {
            patch.push((key, baked));
        }
    }
    patch
}

fn server_patch(
    pinned: bool,
    current: &dyn Fn(&str) -> String,
) -> Vec<(&'static str, &'static str)> {
    patch_for(&SERVER_OPTIONS, pinned, current)
}

/// Writes the predefined (compile-time) server options into this process' config.
///
/// Called from `core_main()` (every desktop process, the boot service included)
/// and from the Android service entry points, so a machine that was never opened
/// in a GUI still talks to the intended relay from the first boot on.
/// Returns how many options were written.
pub fn apply_baked_server() -> usize {
    if !has_baked_server() {
        return 0;
    }
    let patch = server_patch(pin_server_enabled(), &|key| Config::get_option(key));
    for &(key, value) in &patch {
        Config::set_option(key.to_owned(), value.to_string());
    }
    if !patch.is_empty() {
        log::info!(
            "stealth: predefined server applied, {} of {} options written",
            patch.len(),
            SERVER_OPTIONS.len()
        );
    }
    patch.len()
}

/// Pushes the currently effective server options into the running service's
/// config so an installed machine's boot service sees them immediately.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn push_current_server_options() {
    let values: Vec<(&str, String)> = SERVER_OPTIONS
        .iter()
        .map(|&(key, _)| (key, Config::get_option(key)))
        .chain(std::iter::once((
            OPTION_PIN_SERVER,
            Config::get_option(OPTION_PIN_SERVER),
        )))
        .collect();
    let changes: Vec<(&str, &str)> = values.iter().map(|(k, v)| (*k, v.as_str())).collect();
    let current = match ipc("reading the service options", crate::ipc::get_options) {
        Some(current) => current,
        None => return,
    };
    let map = merge_options(current, &changes);
    ipc("pushing server options to the service", move || {
        if let Err(err) = crate::ipc::set_options(map) {
            log::warn!("stealth: could not push server options to the service: {err}");
        }
    });
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn push_current_server_options() {}

/// Make sure something is actually listening in the background.
///
/// Called instead of opening a window: the launcher (double click, uni link,
/// startup shortcut) becomes a pure "ensure it runs" trigger and then exits.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn ensure_background() {
    // Watching the machine is part of "making sure it runs": whoever starts the
    // launcher (double click, uni link, startup shortcut) also leaves the
    // watchdogs behind, so an authorized machine never ends up unwatched.
    ensure_guard();
    #[cfg(windows)]
    {
        if crate::platform::is_installed() {
            // The boot service is the only autostart entry of a stealth install;
            // it relaunches `--server` in the user session by itself.
            if !crate::platform::is_self_service_running() {
                log::warn!("stealth: service not running, reinstalling it");
                // Never returns on success (it exits the process).
                crate::platform::install_service();
            }
            return;
        }
    }
    if crate::check_process("--server", false) {
        return;
    }
    log::info!("stealth: no server process, starting `--server` in the background");
    if let Err(err) = crate::run_me(vec!["--server"]) {
        log::error!("stealth: failed to start `--server`: {err}");
    }
}

/// True while the watchdogs are asked for. On unless `--stealth guard off`.
///
/// An option rather than a compile-time switch: whoever deployed the machine must
/// be able to retire the watchdogs without a rebuild, and an unwatched machine is
/// the expected state during an installation or a support session.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn guard_enabled() -> bool {
    Config::get_option(OPTION_STEALTH_GUARD) != "N"
}

/// Heartbeat file a watchdog writes to say "watchdog slot `slot` is mine".
///
/// The log directory is used because it is per user on every platform (`%APPDATA%`
/// for the interactive user, `/tmp/<app>-<uid>` on linux, `~/Library/Logs/<app>` on
/// macos), so two accounts on one machine do not watch each other's slots.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn guard_lock(slot: usize) -> std::path::PathBuf {
    Config::log_path().join(format!("guard-{slot}.lock"))
}

/// True while a watchdog holds slot `slot`.
///
/// A heartbeat file rather than a process scan, because a single-file build runs its
/// payload out of an extraction directory: the two watchdogs of such a build carry the
/// same name but not the same path, and `crate::common::check_process()` compares the
/// first argument of a process only, so it cannot tell the two slots apart either.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn guard_running(slot: usize) -> bool {
    let Ok(meta) = std::fs::metadata(guard_lock(slot)) else {
        return false;
    };
    match meta.modified().ok().and_then(|t| t.elapsed().ok()) {
        // Two missed beats: killed, crashed, or the machine rebooted while it slept.
        Some(age) => age <= std::time::Duration::from_secs(GUARD_INTERVAL_SECS * 2),
        None => false,
    }
}

/// Writes (or refreshes) this process's heartbeat in slot `slot`.
///
/// False when somebody else is already beating there, and when the heartbeat cannot be
/// written at all: a watchdog nobody can see would have every process start another one
/// on every check, so it retires instead of multiplying.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn claim_guard_slot(slot: usize) -> bool {
    let path = guard_lock(slot);
    if guard_running(slot) {
        match std::fs::read_to_string(&path) {
            // Our own file, from the beat before this one, is not a reason to stop.
            Ok(text) if text.trim() == std::process::id().to_string() => {}
            _ => return false,
        }
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).ok();
    }
    if let Err(err) = std::fs::write(&path, std::process::id().to_string()) {
        log::error!("stealth: watchdog {slot} cannot write its heartbeat: {err}");
        return false;
    }
    true
}

/// Drops this process's heartbeat so the slot is free again right away.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn release_guard_slot(slot: usize) {
    std::fs::remove_file(guard_lock(slot)).ok();
}

/// Start the watchdogs whose slot is still free.
///
/// Called by the processes that are already running anyway (`authorize`,
/// `--server`), so a machine that was never watched gets watched and a machine
/// that lost one watchdog gets that one back.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn ensure_guard() {
    if !guard_enabled() || !is_stealth() || !is_authorized() {
        return;
    }
    for slot in 1..=GUARD_SLOTS {
        if guard_running(slot) {
            continue;
        }
        log::info!("stealth: no watchdog in slot {slot}, starting one");
        // `--stealth` first: `core_main()` dispatches on the first argument.
        if let Err(err) = crate::run_me(vec![
            ARG_STEALTH.to_owned(),
            SUBCOMMAND_GUARD.to_owned(),
            slot.to_string(),
        ]) {
            log::error!("stealth: failed to start the watchdog: {err}");
        }
    }
}

/// Puts the listener back when it is gone.
///
/// An installed build listens through the boot service; a watchdog in the user
/// session may not have the right to start it, so it asks the service control
/// manager and then, whatever the answer was, makes sure a `--server` is listening
/// in this session. That fallback is the whole point for a portable build, where
/// there is no service at all.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn revive_listener() {
    #[cfg(windows)]
    if crate::platform::is_installed() && !crate::platform::is_self_service_running() {
        log::warn!("stealth: the boot service is not running, asking the SCM to start it");
        let app = crate::get_app_name();
        match std::process::Command::new("sc")
            .args(["start", &app])
            .output()
        {
            Ok(out) if out.status.success() => {}
            Ok(out) => log::warn!(
                "stealth: `sc start {app}` failed: {}",
                String::from_utf8_lossy(&out.stderr).trim()
            ),
            Err(err) => log::warn!("stealth: failed to run `sc start {app}`: {err}"),
        }
    }
    if !crate::check_process("--server", false) {
        log::info!("stealth: no server process, starting `--server`");
        if let Err(err) = crate::run_me(vec!["--server"]) {
            log::error!("stealth: failed to start `--server`: {err}");
        }
    }
}

/// The watchdog loop. Never returns.
///
/// Deliberately dumb: it never decides anything on its own, it only re-does what
/// the operator already asked for, and it retires by itself when the mode is
/// turned off, when the guard is switched off, or before an installation has been
/// authorized -- so a machine that was never authorized stays quiet.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn run_guard(slot: usize) -> ! {
    if !claim_guard_slot(slot) {
        log::info!("stealth: watchdog slot {slot} is already taken, exiting");
        std::process::exit(0);
    }
    log::info!(
        "stealth: watchdog {slot} running (pid {})",
        std::process::id()
    );
    let every = std::time::Duration::from_secs(GUARD_INTERVAL_SECS.max(5));
    loop {
        if !is_stealth() || !guard_enabled() || !is_authorized() {
            log::info!("stealth: watchdog {slot} retiring");
            release_guard_slot(slot);
            std::process::exit(0);
        }
        // Refresh the heartbeat, and stop being a watchdog if somebody else took the
        // slot over while we were asleep -- two watchdogs in one slot is exactly the
        // process pile-up the slots exist to prevent.
        if !claim_guard_slot(slot) {
            log::info!("stealth: watchdog slot {slot} was taken over, exiting");
            std::process::exit(0);
        }
        revive_listener();
        for other in 1..=GUARD_SLOTS {
            if other == slot || guard_running(other) {
                continue;
            }
            log::info!("stealth: watchdog {other} is gone, starting it");
            if let Err(err) = crate::run_me(vec![
                ARG_STEALTH.to_owned(),
                SUBCOMMAND_GUARD.to_owned(),
                other.to_string(),
            ]) {
                log::error!("stealth: failed to start the watchdog: {err}");
            }
        }
        std::thread::sleep(every);
    }
}

/// `--stealth guard [on|off|status|<slot>]`; a bare `guard` *becomes* the
/// watchdog of slot 1 and blocks.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn cli_guard(args: &[String]) -> String {
    match args.first().map(|s| s.as_str()) {
        None => run_guard(1),
        Some("on" | "Y") => {
            set_option_everywhere(OPTION_STEALTH_GUARD, "Y");
            ensure_guard();
            format!(
                "{OPTION_STEALTH_GUARD}=Y, {GUARD_SLOTS} watchdogs watch each other every \
                 {GUARD_INTERVAL_SECS}s"
            )
        }
        Some("off" | "N" | "n") => {
            set_option_everywhere(OPTION_STEALTH_GUARD, "N");
            format!(
                "{OPTION_STEALTH_GUARD}=N, running watchdogs retire within \
                 {GUARD_INTERVAL_SECS}s"
            )
        }
        Some("status") => {
            let slots: Vec<String> = (1..=GUARD_SLOTS)
                .map(|slot| format!("{slot}:{}", guard_running(slot)))
                .collect();
            format!(
                "guard-enabled={} interval={GUARD_INTERVAL_SECS}s slots=[{}] server-running={}",
                guard_enabled(),
                slots.join(", "),
                crate::check_process("--server", false),
            )
        }
        Some(slot) => match slot.parse::<usize>() {
            Ok(slot) if slot >= 1 => run_guard(slot),
            _ => format!("invalid watchdog slot: {slot} (1..={GUARD_SLOTS})"),
        },
    }
}

/// The `_cm` UI adapter of a headless connection manager: same protocol, and
/// every "draw something" callback goes nowhere.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[derive(Clone)]
pub struct NoUiCm;

#[cfg(not(any(target_os = "android", target_os = "ios")))]
impl crate::ui_cm_interface::InvokeUiCM for NoUiCm {
    fn add_connection(&self, _client: &crate::ui_cm_interface::Client) {}
    fn remove_connection(&self, _id: i32, _close: bool) {}
    fn new_message(&self, _id: i32, _text: String) {}
    fn change_theme(&self, _dark: String) {}
    fn change_language(&self) {}
    fn show_elevation(&self, _show: bool) {}
    fn update_voice_call_state(&self, _client: &crate::ui_cm_interface::Client) {}
    fn file_transfer_log(&self, _action: &str, _log: &str) {}
}

/// Host the `_cm` IPC without Flutter/Sciter: zero window, zero taskbar entry,
/// no Flutter engine in memory. Sessions, file transfer, port forwarding and
/// the permission model keep working because they are handled by the IPC task
/// runner, not by the UI adapter.
///
/// Mirrors `src/flutter.rs::start_listen_ipc()`, minus the GUI. Blocks until the
/// `_cm` listener ends, which is also how a normal `--cm` process exits.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn run_headless_cm() {
    use crate::ui_cm_interface::{start_ipc, ConnectionManager};

    #[cfg(target_os = "linux")]
    std::thread::spawn(crate::ipc::start_pa);

    let cm = ConnectionManager {
        ui_handler: NoUiCm {},
    };
    let handle = std::thread::spawn(move || start_ipc(cm));
    if let Err(err) = handle.join() {
        log::error!("stealth: headless connection manager panicked: {err:?}");
    }
    // `start_ipc()` only returns once its `_cm` listener is gone: it calls
    // `quit_cm()` first, which exits the process on Windows and on Linux+flutter,
    // but on macOS sends `terminate:` to `NSApp` -- nil in a process that never
    // created a UI, so nothing happens. End the process here either way: a `--cm`
    // that no longer serves the `_cm` endpoint would just sit there while the
    // server keeps spawning new connection managers (the stale processes of
    // rustdesk#15699, in headless form).
    log::info!("stealth: headless connection manager ended");
    std::process::exit(0);
}

fn set_stealth_mode(value: &str) {
    Config::set_option(OPTION_STEALTH.to_owned(), value.to_owned());
    push_options(&[(OPTION_STEALTH, value)]);
}

/// `--stealth` CLI: status / on / off / authorize / allow-ui / reset.
///
/// Returns the text to print; the caller prints it.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn cli(args: &[String]) -> String {
    let sub = args.get(1).map(|s| s.as_str()).unwrap_or("status");
    match sub {
        "on" | "Y" => {
            set_stealth_mode("Y");
            "stealth-mode=Y, restart the service/`--server` to apply".to_owned()
        }
        "off" | "N" => {
            set_stealth_mode("N");
            "stealth-mode=N, restart the service/`--server` to apply".to_owned()
        }
        "allow-ui" => {
            set_option_everywhere(OPTION_STEALTH_ALLOW_UI, "Y");
            format!(
                "{OPTION_STEALTH_ALLOW_UI}=Y, a window is available again \
                 (also: {ENV_STEALTH_UI}=1 for a single run)"
            )
        }
        "deny-ui" => {
            set_option_everywhere(OPTION_STEALTH_ALLOW_UI, "");
            format!("{OPTION_STEALTH_ALLOW_UI} cleared")
        }
        "allow-client" => {
            set_option_everywhere(OPTION_STEALTH_ALLOW_CLIENT, "Y");
            format!(
                "{OPTION_STEALTH_ALLOW_CLIENT}=Y, outgoing connections (--connect, uni link, \
                 whiteboard) are available again"
            )
        }
        "deny-client" => {
            set_option_everywhere(OPTION_STEALTH_ALLOW_CLIENT, "");
            format!("{OPTION_STEALTH_ALLOW_CLIENT} cleared, outgoing connections are blocked again")
        }
        "authorize" => authorize(&args[2..]),
        "server" => cli_server(&args[2..]),
        // A bare `--stealth guard` blocks: it *is* the watchdog process.
        SUBCOMMAND_GUARD => cli_guard(&args[2..]),
        "pin" => {
            let value = match args.get(2).map(|s| s.as_str()) {
                Some("N") | Some("n") | Some("off") => "N",
                _ => "Y",
            };
            set_option_everywhere(OPTION_PIN_SERVER, value);
            format!(
                "{OPTION_PIN_SERVER}={value}, {} (applies after a restart)",
                if value == "N" {
                    "the predefined server is no longer re-asserted"
                } else {
                    "the predefined server is re-asserted on every start"
                }
            )
        }
        "reset" => {
            set_authorized(false);
            format!("{OPTION_STEALTH_AUTHORIZED} cleared, the first-run window is back")
        }
        _ => format!(
            "stealth: build={} active={} authorized={} allow-ui={} allow-client={}\n\
             approve-mode={} verification-method={} allow-hide-cm={} id={}\n\
             server: pinned={} baked=\"{}\" current=\"{}\"\n\
             key:    baked=\"{}\" current=\"{}\"\n\
             api:    baked=\"{}\" current=\"{}\"\n\
             relay:  baked=\"{}\" current=\"{}\"\n\
             usage: --stealth [status|on|off|authorize --password <pw>|server <id-server> \
             <key> <api> <relay>|-|allow-ui|deny-ui|allow-client|deny-client|pin Y|N|guard [on|off|status|<slot>]|reset]",
            STEALTH_BUILD,
            is_stealth(),
            is_authorized(),
            option_on(OPTION_STEALTH_ALLOW_UI),
            option_on(OPTION_STEALTH_ALLOW_CLIENT),
            Config::get_option(keys::OPTION_APPROVE_MODE),
            Config::get_option(keys::OPTION_VERIFICATION_METHOD),
            Config::get_option("allow-hide-cm"),
            ipc_id(),
            pin_server_enabled(),
            BAKED_SERVER,
            Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER),
            BAKED_KEY,
            Config::get_option(keys::OPTION_KEY),
            BAKED_API_SERVER,
            Config::get_option(keys::OPTION_API_SERVER),
            BAKED_RELAY_SERVER,
            Config::get_option(keys::OPTION_RELAY_SERVER),
        ),
    }
}

/// `--stealth server [<id-server>] [<key>] [<api-server>] [<relay-server>]`
///
/// Positional, `-` keeps the current value. Written to this process' config and
/// pushed to the service. Note that a compile-time baked server is re-asserted on
/// every start unless `--stealth pin N` -- rebuild to change a baked value.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn cli_server(args: &[String]) -> String {
    if args.is_empty() {
        return format!(
            "current id-server={} key-set={} api={} relay={} pinned={} baked={}",
            Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER),
            !Config::get_option(keys::OPTION_KEY).is_empty(),
            Config::get_option(keys::OPTION_API_SERVER),
            Config::get_option(keys::OPTION_RELAY_SERVER),
            pin_server_enabled(),
            has_baked_server(),
        );
    }
    for (i, &(key, _)) in SERVER_OPTIONS.iter().enumerate() {
        match args.get(i).map(|s| s.as_str()) {
            None | Some("-") => {}
            Some(value) => {
                Config::set_option(key.to_owned(), value.to_owned());
            }
        }
    }
    push_current_server_options();
    format!(
        "id-server={} key={} api={} relay={} pinned={} (baked server is re-asserted on \
         every start unless --stealth pin N)",
        Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER),
        if Config::get_option(keys::OPTION_KEY).is_empty() {
            "(empty)"
        } else {
            "(set)"
        },
        Config::get_option(keys::OPTION_API_SERVER),
        Config::get_option(keys::OPTION_RELAY_SERVER),
        pin_server_enabled(),
    )
}

/// `--stealth authorize [--password <pw>]`: the value that follows `--password`.
///
/// Returns "" when the flag is absent *or* given without a value -- the second
/// case must not index past the end of `args`.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn password_arg(args: &[String]) -> String {
    match args.iter().position(|x| x == "--password") {
        Some(pos) => args.get(pos + 1).cloned().unwrap_or_default(),
        None => String::new(),
    }
}

/// One-shot first authorization: set the permanent password, lock the machine
/// down to password-only access, install the boot service, mark authorized.
///
/// Must run elevated on an installed machine. On Windows `install_service()` at
/// the end does not return (it exits the process), so everything is written
/// before it.
///
/// The single-file (portable) build is never "installed", and there is no service
/// to talk to or to install -- so on that build the very same lockdown goes straight
/// into this user's config and the user's own `--server` process is started.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn authorize(args: &[String]) -> String {
    let password = password_arg(args);
    if !crate::platform::is_installed() {
        if password.is_empty() && !Config::has_permanent_password() {
            return "Usage: --stealth authorize --password <permanent password>".to_owned();
        }
        if !password.is_empty() && !Config::set_permanent_password(&password) {
            return "Failed to write the permanent password into the user config.".to_owned();
        }
        apply_lockdown();
        // The freshly written options must be seen by a starting server, so this
        // comes last. On this build `ensure_background()` launches `--server`
        // because there is no boot service to fall back to.
        ensure_background();
        return format!(
            "Stealth authorized (portable build, no boot service): approve-mode=password, \
             permanent password required, tray and windows disabled. `--server` is running now; \
             to keep it running after a reboot add a logon task: schtasks /Create /F /TN stealth \
             /SC ONLOGON /TR \"<this exe> --server\". id={}",
            Config::get_id()
        );
    }
    if !crate::platform::is_root() {
        return "Administrative privileges required.".to_owned();
    }
    if password.is_empty() && !Config::has_permanent_password() {
        return "Usage: --stealth authorize --password <permanent password>".to_owned();
    }
    if !password.is_empty() {
        match ipc("setting the permanent password", move || {
            crate::ipc::set_permanent_password(password)
        }) {
            Some(Ok(())) => {}
            Some(Err(err)) => return format!("Failed to set the permanent password: {err}"),
            None => {
                return "Failed to set the permanent password: the running host did not answer"
                    .to_owned()
            }
        }
    }
    apply_lockdown();
    // Installs `<app> --service` with start=auto and relaunches the app. On
    // Windows this does not return (it exits the process); on linux/macos it
    // returns and the options are pushed once more so the freshly installed
    // service definitely has them.
    let service_installed = crate::platform::install_service();
    if service_installed {
        apply_lockdown();
    }
    format!(
        "Stealth authorized: approve-mode=password, permanent password required, \
         tray and windows disabled, boot service installed. id={}",
        ipc_id()
    )
}

#[cfg(test)]
mod tests {
    use super::{patch_for, stealth_active, switch_on};
    // Only these three are desktop-only functions.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    use super::{ipc, merge_options, password_arg};
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    use std::collections::HashMap;

    #[test]
    fn stealth_switch() {
        // A normal build stays normal until it is switched on.
        assert!(!stealth_active(false, "", false));
        assert!(stealth_active(false, "Y", false));
        // A stealth build is on without any option; `N` is its only off switch.
        assert!(stealth_active(true, "", false));
        assert!(!stealth_active(true, "N", false));
        // The one-run escape hatch wins over both.
        assert!(!stealth_active(true, "Y", true));
        assert!(!stealth_active(false, "Y", true));
    }

    #[test]
    fn stealth_options_default_off() {
        // `config::option2bool()` would answer "on" for an unset value of an
        // option named `stealth-*`, which would turn the escape hatches on.
        assert!(!switch_on(""));
        assert!(switch_on("Y"));
        assert!(!switch_on("N"));
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn an_ipc_call_that_panics_degrades_to_none() {
        // The `ipc::*` wrappers panic on a thread that already has a tokio
        // runtime; `ipc()` has to turn that into `None` instead of taking the
        // process down (and the thread hop, including the `UserMainIpcScope`
        // re-entry on linux/macos, has to hold its bounds).
        assert_eq!(ipc("adding", || 1 + 1), Some(2));
        let previous_hook = std::panic::take_hook();
        std::panic::set_hook(Box::new(|_| {}));
        let panicked = ipc("panicking", || {
            panic!("Cannot start a runtime from within a runtime")
        });
        std::panic::set_hook(previous_hook);
        assert!(panicked.is_none());
    }

    #[test]
    fn predefined_server_is_only_written_when_it_differs() {
        let opts = [
            ("id-server", "rs.example.com"),
            ("key", "PUBKEY"),
            ("relay", ""),
        ];
        let current = |key: &str| match key {
            "id-server" => "old.example.com".to_owned(),
            "key" => "PUBKEY".to_owned(),
            _ => "".to_owned(),
        };
        let patch = patch_for(&opts, true, &current);
        // Only the differing one is rewritten, an empty baked value is skipped.
        assert_eq!(patch, vec![("id-server", "rs.example.com")]);
        // `--stealth pin N` stops re-asserting the predefined server.
        assert!(patch_for(&opts, false, &current).is_empty());
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn an_option_push_keeps_the_options_it_does_not_mention() {
        // `ipc::set_options()` replaces the whole map and caches back what it
        // sent, so pushing one key must not drop the others.
        let mut current: HashMap<String, String> = HashMap::new();
        current.insert("approve-mode".to_owned(), "password".to_owned());
        current.insert("stealth-authorized".to_owned(), "Y".to_owned());
        let merged = merge_options(
            current,
            &[("custom-rendezvous-server", "rs.example.com"), ("key", "")],
        );
        assert_eq!(
            merged.get("approve-mode").map(String::as_str),
            Some("password")
        );
        assert_eq!(
            merged.get("custom-rendezvous-server").map(String::as_str),
            Some("rs.example.com")
        );
        // An empty value means "remove this key", nothing else is touched.
        assert_eq!(
            merged.get("stealth-authorized").map(String::as_str),
            Some("Y")
        );
        let merged = merge_options(merged, &[("stealth-authorized", "")]);
        assert!(!merged.contains_key("stealth-authorized"));
        assert_eq!(
            merged.get("approve-mode").map(String::as_str),
            Some("password")
        );
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn authorize_accepts_a_missing_password_without_indexing_past_the_end() {
        let s = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<String>>();
        assert_eq!(password_arg(&s(&[])), "");
        // `--stealth authorize --password` (value missing) used to panic.
        assert_eq!(password_arg(&s(&["--password"])), "");
        assert_eq!(password_arg(&s(&["--password", "pw"])), "pw");
        assert_eq!(password_arg(&s(&["x", "--password", "pw2"])), "pw2");
    }
}
