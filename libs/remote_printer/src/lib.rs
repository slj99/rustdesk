#[cfg(target_os = "windows")]
mod setup;
#[cfg(target_os = "windows")]
pub use setup::{
    is_rd_printer_installed,
    setup::{install_update_printer, uninstall_printer},
};

#[cfg(target_os = "windows")]
fn rd_driver_inf_path() -> String {
    // The driver package folder and the .inf inside it are named after this build's
    // application name, like every other derived name (`<app>Service`, the ipc pipe,
    // the config dir). A const here would put a product word in the binary for a path
    // a stealth build never ships: no `drivers/` folder is in our packages at all.
    let app = hostbase::config::DEFAULT_APP_NAME;
    format!("drivers/{app}PrinterDriver/{app}PrinterDriver.inf")
}

#[cfg(target_os = "windows")]
fn get_printer_name(app_name: &str) -> Vec<u16> {
    format!("{} Printer", app_name)
        .encode_utf16()
        .chain(Some(0))
        .collect()
}

#[cfg(target_os = "windows")]
fn get_driver_name() -> Vec<u16> {
    // the driver's display name follows the app name for the same reason
    format!("{} v4 Printer Driver", hostbase::config::DEFAULT_APP_NAME)
        .encode_utf16()
        .chain(Some(0))
        .collect()
}

#[cfg(target_os = "windows")]
fn get_port_name(app_name: &str) -> Vec<u16> {
    format!("{} Printer", app_name)
        .encode_utf16()
        .chain(Some(0))
        .collect()
}
