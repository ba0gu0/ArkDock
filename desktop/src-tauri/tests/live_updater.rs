#![cfg(feature = "preview-smoke")]

use tauri::test::{mock_builder, mock_context, noop_assets, MockRuntime};
use tauri_plugin_updater::UpdaterExt;

fn preview_app(version: &str) -> tauri::App<MockRuntime> {
    let mut context = mock_context(noop_assets());
    context.package_info_mut().version = version.parse().unwrap();
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
    context.config_mut().plugins.0.insert(
        "updater".to_string(),
        config["plugins"]["updater"].clone(),
    );
    mock_builder()
        .plugin(tauri_plugin_updater::Builder::new().build())
        .build(context)
        .unwrap()
}

#[test]
#[ignore = "reads GitHub and downloads the signed macOS preview without installing"]
fn live_desktop_preview() {
    let version = env!("CARGO_PKG_VERSION");
    let current = preview_app(version);
    let older = preview_app("2.0.0-rc.1");
    tauri::async_runtime::block_on(async {
        let client = current.updater_builder().target("darwin-aarch64").build().unwrap();
        assert!(client.check().await.unwrap().is_none());
        let previous = older.updater_builder().target("darwin-aarch64").build().unwrap();
        let available = previous.check().await.unwrap().expect("expected a newer release");
        assert_eq!(available.version, version);
        let bytes = available.download(|_, _| {}, || {}).await.unwrap();
        assert!(!bytes.is_empty());
        available.verify(&bytes).unwrap();
    });
}
