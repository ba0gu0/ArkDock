use crate::{agc, deveco, storage};
use std::path::PathBuf;

#[tauri::command]
pub async fn get_local_session() -> Result<storage::LocalSessionSummary, String> {
    tauri::async_runtime::spawn_blocking(storage::load_local_session)
        .await
        .map_err(|e| format!("读取本地会话失败: {e}"))
}

#[tauri::command]
pub async fn refresh_account_profile(
    force: Option<bool>,
) -> Result<storage::LocalSessionSummary, String> {
    let do_force = force.unwrap_or(false);
    tauri::async_runtime::spawn_blocking(move || agc::profile::refresh_session_profile(do_force))
        .await
        .map_err(|e| format!("刷新开发者头像与昵称失败: {e}"))
}

#[tauri::command]
pub async fn oauth_login(
    country_code: Option<String>,
) -> Result<storage::LocalSessionSummary, String> {
    tauri::async_runtime::spawn_blocking(move || agc::oauth_login(country_code))
        .await
        .map_err(|e| format!("华为 OAuth 登录线程异常: {e}"))?
}

#[tauri::command]
pub async fn oauth_refresh() -> Result<storage::LocalSessionSummary, String> {
    tauri::async_runtime::spawn_blocking(agc::oauth_refresh)
        .await
        .map_err(|e| format!("刷新华为 OAuth Token 线程异常: {e}"))?
}

#[tauri::command]
pub async fn sign_out_account(wipe_keys: bool) -> Result<storage::LocalSessionSummary, String> {
    tauri::async_runtime::spawn_blocking(move || storage::sign_out_local_session(wipe_keys))
        .await
        .map_err(|e| format!("注销账号线程异常: {e}"))?
}

#[tauri::command]
pub async fn list_agc_certs() -> Result<agc::AgcCertListResult, String> {
    tauri::async_runtime::spawn_blocking(agc::list_certs)
        .await
        .map_err(|e| format!("查询 AGC 云端证书线程异常: {e}"))?
}

#[tauri::command]
pub async fn delete_agc_cert(cert_id: String) -> Result<agc::AgcCertListResult, String> {
    tauri::async_runtime::spawn_blocking(move || agc::delete_cert(&cert_id))
        .await
        .map_err(|e| format!("删除 AGC 云端证书线程异常: {e}"))?
}

#[tauri::command]
pub async fn pair_p12_with_agc(
    src_path: String,
    keystore_pwd: String,
    key_alias: Option<String>,
) -> Result<agc::AgcPairP12Result, String> {
    tauri::async_runtime::spawn_blocking(move || {
        agc::pair_p12(&src_path, &keystore_pwd, key_alias)
    })
    .await
    .map_err(|e| format!("配对 .p12 私钥线程异常: {e}"))?
}

#[tauri::command]
pub async fn list_agc_devices() -> Result<Vec<agc::AgcDeviceItem>, String> {
    tauri::async_runtime::spawn_blocking(agc::list_devices)
        .await
        .map_err(|e| format!("查询 AGC 已注册设备线程异常: {e}"))?
}

#[tauri::command]
pub async fn scan_deveco_studio() -> Result<deveco::DevecoScanResult, String> {
    tauri::async_runtime::spawn_blocking(deveco::scan_deveco_studio)
        .await
        .map_err(|e| format!("扫描 DevEco Studio 线程异常: {e}"))
}

#[tauri::command]
pub async fn import_deveco_oauth() -> Result<deveco::DevecoImportOAuthResult, String> {
    tauri::async_runtime::spawn_blocking(deveco::import_deveco_oauth)
        .await
        .map_err(|e| format!("导入 DevEco OAuth 线程异常: {e}"))?
}

#[tauri::command]
pub async fn import_deveco_cert(
    project_dir: String,
    config_name: String,
) -> Result<deveco::DevecoImportCertResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        deveco::import_deveco_cert(&project_dir, &config_name)
    })
    .await
    .map_err(|e| format!("导入 DevEco 证书线程异常: {e}"))?
}

#[tauri::command]
pub async fn get_p12_path() -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(|| {
        storage::local_p12_path().to_string_lossy().to_string()
    })
    .await
    .map_err(|e| format!("读取证书路径失败: {e}"))
}

#[tauri::command]
pub async fn import_p12_file(src_path: String) -> Result<storage::LocalSessionSummary, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let src = PathBuf::from(src_path.trim());
        if !src.exists() {
            return Err("所选 .p12 证书文件不存在".to_string());
        }
        let dst = storage::local_p12_path();
        if let Some(parent) = dst.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("创建证书目录失败: {e}"))?;
        }
        std::fs::copy(&src, &dst).map_err(|e| format!("导入 .p12 证书失败: {e}"))?;
        Ok(storage::load_local_session())
    })
    .await
    .map_err(|e| format!("导入证书线程异常: {e}"))?
}
