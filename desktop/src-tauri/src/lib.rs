mod agc;
mod commands;
mod db;
mod db_migrate;
mod deveco;
mod deveco_kdbx;
mod deveco_kdbx_crypto;
mod deveco_oauth;
mod hap_transfer;
mod hdc;
mod lan_net;
mod lan_pair;
mod lan_pair_poll;
mod open_hap;
mod storage;
mod sync_ack;
mod sync_pull;
mod sync_server;
mod updater;

use tauri::Manager;

fn is_valid_updater_config(val: Option<&serde_json::Value>) -> bool {
    let Some(obj) = val.and_then(|v| v.as_object()) else {
        return false;
    };
    let has_pubkey = obj
        .get("pubkey")
        .and_then(|v| v.as_str())
        .map(|s| !s.trim().is_empty())
        .unwrap_or(false);
    let has_endpoint = obj
        .get("endpoints")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .any(|e| e.as_str().map(|s| !s.trim().is_empty()).unwrap_or(false))
        })
        .unwrap_or(false);
    has_pubkey && has_endpoint
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let app = tauri::Builder::default()
        .manage(open_hap::OpenHapState::default())
        .plugin(tauri_plugin_process::init())
        .setup(|app| {
            let _ = hdc::RESOURCE_DIR.set(app.path().resource_dir()?);
            sync_server::set_app_handle(app.handle().clone());
            if let Some(hap_path) =
                open_hap::extract_first_existing_hap_from_args(std::env::args_os())
            {
                open_hap::dispatch_open_hap(app.handle(), hap_path);
            }
            if is_valid_updater_config(app.config().plugins.0.get("updater")) {
                app.handle()
                    .plugin(tauri_plugin_updater::Builder::new().build())?;
            }
            if let Ok(icon) = tauri::image::Image::from_bytes(include_bytes!("../icons/icon.png")) {
                if let Some(win) = app.get_webview_window("main") {
                    let _ = win.set_icon(icon);
                }
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::device::detect_hdc_devices,
            commands::device::list_known_devices,
            commands::device::remove_known_device,
            commands::device::connect_wireless_device,
            commands::device::disconnect_wireless_device,
            commands::device::discover_wireless_hdc,
            commands::device::auto_reconnect_known_wireless,
            commands::device::background_discover_wireless,
            commands::store::load_default_source,
            commands::store::refresh_store_sources,
            commands::store::sync_store_sources,
            commands::store::fetch_repo_readme,
            commands::system::open_external_url,
            commands::store::list_repos,
            commands::store::add_repo,
            commands::store::remove_repo,
            commands::renew::list_managed_apps,
            commands::renew::sync_device_debug_apps,
            commands::renew::toggle_auto_renew,
            commands::renew::batch_renew_apps,
            commands::renew::renew_single_app,
            commands::renew::remove_managed_app,
            commands::hap::inspect_local_hap,
            commands::arksync::export_arksync,
            commands::arksync::import_arksync,
            commands::hap::check_collision,
            commands::sync::start_bootstrap_sync,
            commands::install::run_app_install_pipeline,
            commands::device::launch_installed_app,
            commands::store::probe_update_source,
            commands::store::list_tracked_updates,
            commands::store::save_tracked_update,
            commands::store::remove_tracked_update,
            commands::store::check_all_tracked_updates,
            commands::account::get_local_session,
            commands::account::oauth_login,
            commands::account::oauth_refresh,
            commands::account::sign_out_account,
            commands::account::list_agc_certs,
            commands::account::delete_agc_cert,
            commands::account::pair_p12_with_agc,
            commands::account::refresh_account_profile,
            commands::account::list_agc_devices,
            commands::account::scan_deveco_studio,
            commands::account::import_deveco_oauth,
            commands::account::import_deveco_cert,
            commands::system::get_cache_stats,
            commands::system::clear_install_cache,
            commands::system::reveal_in_finder,
            commands::system::open_data_dir,
            commands::system::pick_local_file,
            commands::system::take_pending_open_hap,
            commands::device::get_hdc_toolchain_info,
            commands::device::get_bundled_mobile_info,
            commands::device::sync_latest_mobile_hap,
            commands::updater::check_desktop_update,
            commands::updater::install_desktop_update,
            commands::system::get_app_preferences,
            commands::system::save_app_preferences,
            commands::account::get_p12_path,
            commands::account::import_p12_file,
            commands::hap::list_local_sign_history,
            commands::hap::remove_local_sign_history,
            commands::system::get_database_info,
            commands::system::export_diagnostic_report,
            commands::sync::get_lan_sync_status,
            commands::sync::scan_lan_peers,
            commands::sync::sync_via_lan,
            commands::sync::start_lan_pin_pair,
            commands::sync::confirm_lan_pin_pair,
            commands::sync::create_lan_qr_token
        ])
        .build(tauri::generate_context!())
        .expect("error while building ArkDock Desktop");

    app.run(|_app_handle, _event| {
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        if let tauri::RunEvent::Opened { urls } = _event {
            if let Some(hap_path) = open_hap::extract_first_existing_hap_from_urls(&urls) {
                open_hap::dispatch_open_hap(_app_handle, hap_path);
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::is_valid_updater_config;

    #[test]
    fn updater_config_requires_non_empty_pubkey_and_endpoints() {
        assert!(!is_valid_updater_config(None));
        assert!(!is_valid_updater_config(Some(&serde_json::Value::Null)));
        assert!(!is_valid_updater_config(Some(&serde_json::json!({}))));
        assert!(!is_valid_updater_config(Some(&serde_json::json!({
            "pubkey": "",
            "endpoints": ["https://example.com/latest.json"]
        }))));
        assert!(!is_valid_updater_config(Some(&serde_json::json!({
            "pubkey": "dW50cnVzdGVk",
            "endpoints": []
        }))));
        assert!(is_valid_updater_config(Some(&serde_json::json!({
            "pubkey": "dW50cnVzdGVk",
            "endpoints": ["https://github.com/org/repo/releases/latest/download/latest.json"]
        }))));
    }
}
