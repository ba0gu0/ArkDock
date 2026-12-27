use crate::{db, storage};

fn reveal_path_in_os(target: &str) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    {
        let status = std::process::Command::new("open")
            .args(["-R", target])
            .status()
            .map_err(|e| format!("打开文件管理器失败: {e}"))?;
        if status.success() {
            Ok(())
        } else {
            Err("无法在访达中定位该文件".to_string())
        }
    }
    #[cfg(target_os = "windows")]
    {
        let status = std::process::Command::new("explorer")
            .arg(format!("/select,{target}"))
            .status()
            .map_err(|e| format!("打开资源管理器失败: {e}"))?;
        if status.success() || status.code() == Some(1) {
            Ok(())
        } else {
            Err("无法在资源管理器中定位该文件".to_string())
        }
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let dir = std::path::Path::new(target)
            .parent()
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_else(|| target.to_string());
        let status = std::process::Command::new("xdg-open")
            .arg(&dir)
            .status()
            .map_err(|e| format!("打开文件管理器失败: {e}"))?;
        if status.success() {
            Ok(())
        } else {
            Err("无法在文件管理器中定位该目录".to_string())
        }
    }
}

fn open_dir_in_os(dir: &str) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    let mut cmd = {
        let mut c = std::process::Command::new("open");
        c.arg(dir);
        c
    };
    #[cfg(target_os = "windows")]
    let mut cmd = {
        let mut c = std::process::Command::new("explorer");
        c.arg(dir);
        c
    };
    #[cfg(all(unix, not(target_os = "macos")))]
    let mut cmd = {
        let mut c = std::process::Command::new("xdg-open");
        c.arg(dir);
        c
    };
    let status = cmd
        .status()
        .map_err(|e| format!("打开目录失败: {e}"))?;
    #[cfg(target_os = "windows")]
    if status.success() || status.code() == Some(1) {
        return Ok(());
    }
    if status.success() {
        Ok(())
    } else {
        Err("无法在系统文件管理器中打开目录".to_string())
    }
}

fn pick_file_native(title: &str, extensions: Option<Vec<String>>) -> Result<Option<String>, String> {
    let clean_exts: Vec<String> = extensions
        .unwrap_or_default()
        .into_iter()
        .map(|e| {
            e.trim()
                .trim_start_matches('.')
                .chars()
                .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
                .collect::<String>()
        })
        .filter(|e| !e.is_empty())
        .collect();

    #[cfg(target_os = "macos")]
    {
        let prompt = title.replace('\\', "\\\\").replace('"', "\\\"");
        let type_clause = if clean_exts.is_empty() {
            String::new()
        } else {
            let joined = clean_exts
                .iter()
                .map(|e| format!("\"{e}\""))
                .collect::<Vec<_>>()
                .join(", ");
            format!(" of type {{{joined}}}")
        };
        let script = format!("POSIX path of (choose file with prompt \"{prompt}\"{type_clause})");
        let out = std::process::Command::new("osascript")
            .args(["-e", &script])
            .output()
            .map_err(|e| format!("打开系统文件选择器失败: {e}"))?;
        if out.status.success() {
            let chosen = String::from_utf8_lossy(&out.stdout).trim().to_string();
            return Ok((!chosen.is_empty()).then_some(chosen));
        }
        let stderr = String::from_utf8_lossy(&out.stderr);
        if stderr.contains("-128") || stderr.to_ascii_lowercase().contains("cancel") {
            return Ok(None);
        }
        return Err(format!("文件选择失败: {}", stderr.trim()));
    }

    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        let filter = if clean_exts.is_empty() {
            "All Files (*.*)|*.*".to_string()
        } else {
            let pat = clean_exts
                .iter()
                .map(|e| format!("*.{e}"))
                .collect::<Vec<_>>()
                .join(";");
            format!("Supported Files ({pat})|{pat}|All Files (*.*)|*.*")
        };
        let safe_title = title.replace('\'', "''");
        let ps = format!(
            "Add-Type -AssemblyName System.Windows.Forms; \
             $d = New-Object System.Windows.Forms.OpenFileDialog; \
             $d.Title = '{safe_title}'; \
             $d.Filter = '{filter}'; \
             if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {{ Write-Output $d.FileName }}"
        );
        let out = std::process::Command::new("powershell")
            .args(["-NoProfile", "-STA", "-Command", &ps])
            .creation_flags(CREATE_NO_WINDOW)
            .output()
            .map_err(|e| format!("打开 Windows 文件选择器失败: {e}"))?;
        let chosen = String::from_utf8_lossy(&out.stdout).trim().to_string();
        return Ok((!chosen.is_empty()).then_some(chosen));
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let mut args = vec!["--file-selection".to_string(), format!("--title={title}")];
        if !clean_exts.is_empty() {
            let pat = clean_exts
                .iter()
                .map(|e| format!("*.{e}"))
                .collect::<Vec<_>>()
                .join(" ");
            args.push(format!("--file-filter={pat}"));
        }
        if let Ok(out) = std::process::Command::new("zenity").args(&args).output() {
            if out.status.success() {
                let chosen = String::from_utf8_lossy(&out.stdout).trim().to_string();
                return Ok((!chosen.is_empty()).then_some(chosen));
            }
            return Ok(None);
        }
        let filter_arg = if clean_exts.is_empty() {
            "*".to_string()
        } else {
            clean_exts
                .iter()
                .map(|e| format!("*.{e}"))
                .collect::<Vec<_>>()
                .join(" ")
        };
        let out = std::process::Command::new("kdialog")
            .args(["--getopenfilename", ".", &filter_arg, "--title", title])
            .output()
            .map_err(|e| format!("未检测到 zenity 或 kdialog 文件选择器: {e}"))?;
        if out.status.success() {
            let chosen = String::from_utf8_lossy(&out.stdout).trim().to_string();
            return Ok((!chosen.is_empty()).then_some(chosen));
        }
        Ok(None)
    }
}

#[tauri::command]
pub async fn get_cache_stats() -> Result<storage::CacheStats, String> {
    tauri::async_runtime::spawn_blocking(storage::get_cache_stats)
        .await
        .map_err(|e| format!("统计本地缓存失败: {e}"))
}

#[tauri::command]
pub async fn clear_install_cache() -> Result<storage::CacheStats, String> {
    tauri::async_runtime::spawn_blocking(storage::clear_install_cache)
        .await
        .map_err(|e| format!("清理本地缓存失败: {e}"))?
}

#[tauri::command]
pub async fn reveal_in_finder(path: String) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        let trimmed = path.trim();
        if trimmed.is_empty() {
            return Err("文件路径不能为空".to_string());
        }
        reveal_path_in_os(trimmed)
    })
    .await
    .map_err(|e| format!("定位文件异常: {e}"))?
}

#[tauri::command]
pub async fn open_data_dir() -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let dir = storage::arkdock_data_dir();
        let dir_str = dir.to_string_lossy().to_string();
        open_dir_in_os(&dir_str)?;
        Ok(dir_str)
    })
    .await
    .map_err(|e| format!("打开数据目录异常: {e}"))?
}

#[tauri::command]
pub async fn pick_local_file(
    title: Option<String>,
    extensions: Option<Vec<String>>,
) -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let prompt = title.unwrap_or_else(|| "选择本地文件".to_string());
        pick_file_native(&prompt, extensions)
    })
    .await
    .map_err(|e| format!("调用文件选择器异常: {e}"))?
}

#[tauri::command]
pub async fn get_app_preferences() -> Result<storage::AppPreferences, String> {
    tauri::async_runtime::spawn_blocking(storage::load_app_preferences)
        .await
        .map_err(|e| format!("读取偏好设置失败: {e}"))
}

#[tauri::command]
pub async fn save_app_preferences(
    prefs: storage::AppPreferences,
) -> Result<storage::AppPreferences, String> {
    tauri::async_runtime::spawn_blocking(move || storage::save_app_preferences(&prefs))
        .await
        .map_err(|e| format!("保存偏好设置异常: {e}"))?
}

#[tauri::command]
pub async fn get_database_info() -> Result<db::DatabaseInfo, String> {
    tauri::async_runtime::spawn_blocking(db::get_database_info)
        .await
        .map_err(|e| format!("读取 SQLite 数据库信息失败: {e}"))?
}

#[tauri::command]
pub async fn export_diagnostic_report(content: String) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let exports_dir = storage::arkdock_data_dir().join("exports");
        std::fs::create_dir_all(&exports_dir)
            .map_err(|e| format!("创建诊断导出目录失败: {e}"))?;
        let ts = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let file_path = exports_dir.join(format!("arkdock_diag_{ts}.md"));
        std::fs::write(&file_path, content.as_bytes())
            .map_err(|e| format!("写入诊断报告失败: {e}"))?;
        let path_str = file_path.to_string_lossy().to_string();
        let _ = reveal_path_in_os(&path_str);
        Ok(path_str)
    })
    .await
    .map_err(|e| format!("导出诊断报告线程异常: {e}"))?
}

#[tauri::command]
pub fn take_pending_open_hap(
    state: tauri::State<'_, crate::open_hap::OpenHapState>,
) -> Option<String> {
    state.mark_ready_and_take()
}

#[tauri::command]
pub async fn open_external_url(url: String) -> Result<(), String> {
    let trimmed = url.trim().to_string();
    if !(trimmed.starts_with("https://") || trimmed.starts_with("http://"))
        || trimmed.chars().any(|c| c.is_control())
    {
        return Err("仅支持打开 http/https 外部链接".to_string());
    }
    tauri::async_runtime::spawn_blocking(move || open_dir_in_os(&trimmed))
        .await
        .map_err(|e| format!("打开系统浏览器失败: {e}"))?
}
