use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager};

pub const OPEN_HAP_EVENT: &str = "open-hap-file";

#[derive(Default)]
struct OpenHapInner {
    frontend_ready: bool,
    pending_path: Option<String>,
}

/// Coordinates `.hap` file open requests across cold start (CLI args / early macOS
/// `RunEvent::Opened`) and warm start (macOS `RunEvent::Opened` after webview boot).
#[derive(Default)]
pub struct OpenHapState {
    inner: Mutex<OpenHapInner>,
}

impl OpenHapState {
    /// Queues a `.hap` path before frontend listeners are mounted, or returns `Some(path)`
    /// to emit immediately once the frontend has called `take_pending_open_hap`.
    pub fn record_or_should_emit(&self, path: String) -> Option<String> {
        let Ok(mut guard) = self.inner.lock() else {
            return None;
        };
        if guard.frontend_ready {
            Some(path)
        } else {
            guard.pending_path = Some(path);
            None
        }
    }

    /// Marks the frontend listener ready and drains any cold-start `.hap` path once.
    pub fn mark_ready_and_take(&self) -> Option<String> {
        let Ok(mut guard) = self.inner.lock() else {
            return None;
        };
        guard.frontend_ready = true;
        guard.pending_path.take()
    }
}

fn is_hap_extension(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("hap"))
}

/// Parses a single OS argument (raw filesystem path or `file://` URI) into a candidate
/// `.hap` path without touching the filesystem.
pub fn parse_hap_candidate_str(raw: &str) -> Option<PathBuf> {
    let trimmed = raw.trim().trim_matches('"').trim_matches('\'').trim();
    if trimmed.is_empty()
        || trimmed.starts_with('-')
        || trimmed.chars().any(|c| c.is_control())
    {
        return None;
    }

    let path = if trimmed.len() >= 7 && trimmed[..7].eq_ignore_ascii_case("file://") {
        let url = tauri::Url::parse(trimmed).ok()?;
        url.to_file_path().ok()?
    } else if trimmed.contains("://") {
        return None;
    } else {
        PathBuf::from(trimmed)
    };

    if is_hap_extension(&path) {
        Some(path)
    } else {
        None
    }
}

/// Extracts the first existing `.hap` file path from process arguments (skipping argv[0]).
pub fn extract_first_existing_hap_from_args<I>(args: I) -> Option<String>
where
    I: IntoIterator<Item = OsString>,
{
    for arg in args.into_iter().skip(1) {
        let raw = arg.to_string_lossy();
        let Some(path) = parse_hap_candidate_str(&raw) else {
            continue;
        };
        if path.is_file() {
            return Some(path.to_string_lossy().to_string());
        }
    }
    None
}

/// Extracts the first existing `.hap` file path from `RunEvent::Opened` URLs.
#[cfg(any(target_os = "macos", target_os = "ios", test))]
pub fn extract_first_existing_hap_from_urls(urls: &[tauri::Url]) -> Option<String> {
    for url in urls {
        let Ok(path) = url.to_file_path() else {
            continue;
        };
        if is_hap_extension(&path) && path.is_file() {
            return Some(path.to_string_lossy().to_string());
        }
    }
    None
}

pub fn focus_main_window(app: &AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.unminimize();
        let _ = win.show();
        let _ = win.set_focus();
    }
}

pub fn dispatch_open_hap(app: &AppHandle, path: String) {
    focus_main_window(app);
    let state = app.state::<OpenHapState>();
    if let Some(live_path) = state.record_or_should_emit(path) {
        let _ = app.emit(OPEN_HAP_EVENT, live_path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn parses_raw_paths_and_file_urls_for_hap_only() {
        assert_eq!(
            parse_hap_candidate_str("/tmp/demo.hap"),
            Some(PathBuf::from("/tmp/demo.hap"))
        );
        assert_eq!(
            parse_hap_candidate_str("  \"/tmp/Upper.HAP\"  "),
            Some(PathBuf::from("/tmp/Upper.HAP"))
        );
        #[cfg(unix)]
        assert_eq!(
            parse_hap_candidate_str("file:///tmp/my%20app%20%E6%B5%8B%E8%AF%95.hap"),
            Some(PathBuf::from("/tmp/my app 测试.hap"))
        );
        #[cfg(windows)]
        assert_eq!(
            parse_hap_candidate_str("file:///C:/tmp/my%20app%20%E6%B5%8B%E8%AF%95.hap"),
            Some(PathBuf::from(r"C:\tmp\my app 测试.hap"))
        );
        assert_eq!(parse_hap_candidate_str("--inspect"), None);
        assert_eq!(parse_hap_candidate_str("/tmp/readme.txt"), None);
        assert_eq!(parse_hap_candidate_str("https://example.com/a.hap"), None);
        assert_eq!(parse_hap_candidate_str(""), None);
    }

    #[test]
    fn extracts_existing_hap_from_args_and_urls() {
        let dir = std::env::temp_dir().join(format!(
            "arkdock_open_hap_test_{}",
            std::process::id()
        ));
        let _ = fs::create_dir_all(&dir);
        let hap = dir.join("sample app.hap");
        let txt = dir.join("notes.txt");
        fs::write(&hap, b"PK\x03\x04").expect("write temp hap");
        fs::write(&txt, b"hello").expect("write temp txt");

        let found_arg = extract_first_existing_hap_from_args(vec![
            OsString::from("arkdock-desktop"),
            OsString::from("--flag"),
            txt.as_os_str().to_os_string(),
            hap.as_os_str().to_os_string(),
        ]);
        assert_eq!(found_arg, Some(hap.to_string_lossy().to_string()));

        let url = tauri::Url::from_file_path(&hap).expect("file url");
        let txt_url = tauri::Url::from_file_path(&txt).expect("txt url");
        let found_url = extract_first_existing_hap_from_urls(&[txt_url, url]);
        assert_eq!(found_url, Some(hap.to_string_lossy().to_string()));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn state_queues_cold_start_and_emits_warm_start_without_duplicates() {
        let state = OpenHapState::default();
        assert_eq!(state.record_or_should_emit("/a.hap".to_string()), None);
        assert_eq!(state.record_or_should_emit("/b.hap".to_string()), None);
        assert_eq!(state.mark_ready_and_take(), Some("/b.hap".to_string()));
        assert_eq!(state.mark_ready_and_take(), None);
        assert_eq!(
            state.record_or_should_emit("/c.hap".to_string()),
            Some("/c.hap".to_string())
        );
    }
}
