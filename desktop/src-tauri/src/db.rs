use rusqlite::{params_from_iter, types::Value, Connection, OpenFlags, Row};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

pub enum SqlParam<'a> {
    Text(&'a str),
    OptText(Option<&'a str>),
    Int(i64),
    OptInt(Option<i64>),
    Real(f64),
}

impl<'a> SqlParam<'a> {
    fn to_value(&self) -> Value {
        match self {
            SqlParam::Text(s) => Value::Text((*s).to_string()),
            SqlParam::OptText(Some(s)) => Value::Text((*s).to_string()),
            SqlParam::OptText(None) => Value::Null,
            SqlParam::Int(v) => Value::Integer(*v),
            SqlParam::OptInt(Some(v)) => Value::Integer(*v),
            SqlParam::OptInt(None) => Value::Null,
            SqlParam::Real(v) => Value::Real(*v),
        }
    }
}

pub struct SqlRow<'a> {
    row: &'a Row<'a>,
}

impl<'a> SqlRow<'a> {
    pub fn get_text(&self, col: i32) -> String {
        self.row
            .get::<_, Option<String>>(col as usize)
            .ok()
            .flatten()
            .unwrap_or_default()
    }

    pub fn get_opt_text(&self, col: i32) -> Option<String> {
        self.row
            .get::<_, Option<String>>(col as usize)
            .ok()
            .flatten()
            .filter(|s| !s.is_empty())
    }

    pub fn get_i64(&self, col: i32) -> i64 {
        self.row
            .get::<_, Option<i64>>(col as usize)
            .ok()
            .flatten()
            .unwrap_or(0)
    }

    pub fn get_opt_u64(&self, col: i32) -> Option<u64> {
        self.row
            .get::<_, Option<i64>>(col as usize)
            .ok()
            .flatten()
            .map(|v| v.max(0) as u64)
    }

    pub fn get_f64(&self, col: i32) -> f64 {
        self.row
            .get::<_, Option<f64>>(col as usize)
            .ok()
            .flatten()
            .unwrap_or(0.0)
    }
}

pub struct DbConn {
    conn: Connection,
    pub path: PathBuf,
}

impl DbConn {
    pub fn open(path: PathBuf) -> Result<Self, String> {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let flags = OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let conn = Connection::open_with_flags(&path, flags)
            .map_err(|e| format!("打开 SQLite 数据库失败: {e}"))?;
        let _ = conn.busy_timeout(Duration::from_secs(5));

        let db = Self { conn, path };
        db.exec_batch(
            "PRAGMA journal_mode = WAL;\n\
             PRAGMA synchronous = NORMAL;\n\
             PRAGMA foreign_keys = ON;\n\
             CREATE TABLE IF NOT EXISTS schema_meta (\n\
               key TEXT PRIMARY KEY,\n\
               value TEXT NOT NULL\n\
             );\n\
             CREATE TABLE IF NOT EXISTS app_preferences (\n\
               key TEXT PRIMARY KEY,\n\
               value TEXT NOT NULL\n\
             );\n\
             CREATE TABLE IF NOT EXISTS known_devices (\n\
               udid TEXT PRIMARY KEY,\n\
               short_udid TEXT NOT NULL,\n\
               model TEXT NOT NULL,\n\
               api_version TEXT NOT NULL,\n\
               bootstrapped INTEGER NOT NULL DEFAULT 0,\n\
               first_transport TEXT,\n\
               last_transport TEXT NOT NULL,\n\
               last_wireless_addr TEXT,\n\
               last_synced_at INTEGER,\n\
               last_seen_at INTEGER NOT NULL DEFAULT 0\n\
             );\n\
             CREATE TABLE IF NOT EXISTS repo_subscriptions (\n\
               url TEXT PRIMARY KEY,\n\
               name TEXT NOT NULL,\n\
               apps INTEGER NOT NULL DEFAULT 0,\n\
               updated TEXT NOT NULL DEFAULT '',\n\
               builtin INTEGER NOT NULL DEFAULT 0,\n\
               sort_order INTEGER NOT NULL DEFAULT 0\n\
             );\n\
             CREATE TABLE IF NOT EXISTS managed_apps (\n\
               device_key TEXT NOT NULL,\n\
               bundle_name TEXT NOT NULL,\n\
               display_name TEXT NOT NULL,\n\
               version_name TEXT NOT NULL,\n\
               source_type TEXT NOT NULL,\n\
               days_left INTEGER NOT NULL DEFAULT 365,\n\
               status TEXT NOT NULL DEFAULT 'ok',\n\
               auto_renew INTEGER NOT NULL DEFAULT 1,\n\
               cache_mb REAL NOT NULL DEFAULT 0.0,\n\
               PRIMARY KEY (device_key, bundle_name)\n\
             );\n\
             CREATE TABLE IF NOT EXISTS local_sign_history (\n\
               signed_bundle_name TEXT PRIMARY KEY,\n\
               original_bundle_name TEXT NOT NULL,\n\
               display_name TEXT NOT NULL,\n\
               version_name TEXT NOT NULL,\n\
               version_code INTEGER NOT NULL DEFAULT 0,\n\
               file_size_mb REAL NOT NULL DEFAULT 0.0,\n\
               has_native_so INTEGER NOT NULL DEFAULT 0,\n\
               auto_acl_count INTEGER NOT NULL DEFAULT 0,\n\
               manual_acl_count INTEGER NOT NULL DEFAULT 0,\n\
               source_path TEXT NOT NULL DEFAULT '',\n\
               cached_hap_path TEXT NOT NULL DEFAULT '',\n\
               keep_original_bundle INTEGER NOT NULL DEFAULT 1,\n\
               last_signed_at INTEGER NOT NULL DEFAULT 0\n\
             );\n\
             CREATE TABLE IF NOT EXISTS local_sign_installs (\n\
               signed_bundle_name TEXT NOT NULL,\n\
               device_udid TEXT NOT NULL,\n\
               device_model TEXT NOT NULL DEFAULT '',\n\
               installed_version TEXT NOT NULL DEFAULT '',\n\
               installed_at INTEGER NOT NULL DEFAULT 0,\n\
               PRIMARY KEY (signed_bundle_name, device_udid)\n\
             );\n\
             CREATE TABLE IF NOT EXISTS tracked_updates (\n\
               id TEXT PRIMARY KEY,\n\
               payload_json TEXT NOT NULL,\n\
               updated_at INTEGER NOT NULL DEFAULT 0\n\
             );\n\
             CREATE TABLE IF NOT EXISTS local_cert_mappings (\n\
               cert_id TEXT PRIMARY KEY,\n\
               cert_name TEXT NOT NULL DEFAULT '',\n\
               cert_sha256 TEXT NOT NULL DEFAULT '',\n\
               pub_key_sha256 TEXT NOT NULL DEFAULT '',\n\
               p12_path TEXT NOT NULL DEFAULT '',\n\
               cer_path TEXT NOT NULL DEFAULT '',\n\
               key_alias TEXT NOT NULL DEFAULT 'debugkey',\n\
               keystore_pwd TEXT NOT NULL DEFAULT '',\n\
               source TEXT NOT NULL DEFAULT 'arkdock_created',\n\
               updated_at INTEGER NOT NULL DEFAULT 0\n\
             );\n\
             CREATE INDEX IF NOT EXISTS idx_local_sign_history_ts ON local_sign_history(last_signed_at DESC);\n\
             CREATE INDEX IF NOT EXISTS idx_managed_apps_device ON managed_apps(device_key);",
        )?;
        let _ = db
            .conn
            .execute("ALTER TABLE known_devices ADD COLUMN lan_pair_key TEXT", []);
        Ok(db)
    }

    pub fn exec_batch(&self, sql: &str) -> Result<(), String> {
        self.conn
            .execute_batch(sql)
            .map_err(|e| format!("执行 SQL 失败: {e}"))
    }

    pub fn execute(&self, sql: &str, params: &[SqlParam<'_>]) -> Result<(), String> {
        let values: Vec<Value> = params.iter().map(SqlParam::to_value).collect();
        self.conn
            .execute(sql, params_from_iter(values))
            .map_err(|e| format!("SQL 写入失败: {e}"))?;
        Ok(())
    }

    pub fn query_map<T, F>(
        &self,
        sql: &str,
        params: &[SqlParam<'_>],
        mut f: F,
    ) -> Result<Vec<T>, String>
    where
        F: FnMut(&SqlRow<'_>) -> T,
    {
        let values: Vec<Value> = params.iter().map(SqlParam::to_value).collect();
        let mut stmt = self
            .conn
            .prepare(sql)
            .map_err(|e| format!("SQL 预处理失败: {e}"))?;
        let mut rows = stmt
            .query(params_from_iter(values))
            .map_err(|e| format!("SQL 查询失败: {e}"))?;
        let mut out = Vec::new();
        while let Some(row) = rows.next().map_err(|e| format!("读取查询行失败: {e}"))? {
            let wrapped = SqlRow { row };
            out.push(f(&wrapped));
        }
        Ok(out)
    }

    pub fn query_scalar_i64(&self, sql: &str, params: &[SqlParam<'_>]) -> i64 {
        self.query_map(sql, params, |r| r.get_i64(0))
            .ok()
            .and_then(|v| v.into_iter().next())
            .unwrap_or(0)
    }

    pub fn query_scalar_text(&self, sql: &str, params: &[SqlParam<'_>]) -> Option<String> {
        self.query_map(sql, params, |r| r.get_text(0))
            .ok()
            .and_then(|v| v.into_iter().next())
            .filter(|s| !s.is_empty())
    }
}

static DB_INSTANCE: OnceLock<Result<Mutex<DbConn>, String>> = OnceLock::new();

pub fn sqlite_version() -> String {
    rusqlite::version().to_string()
}

pub fn with_db<T, F>(f: F) -> Result<T, String>
where
    F: FnOnce(&DbConn) -> Result<T, String>,
{
    let db_res = DB_INSTANCE.get_or_init(|| {
        let primary = crate::storage::arkdock_data_dir().join("arkdock.db");
        let opened = DbConn::open(primary).or_else(|primary_err| {
            let fallback = std::env::temp_dir().join("arkdock").join("arkdock.db");
            DbConn::open(fallback)
                .map_err(|fb_err| format!("{primary_err}；临时回退库也失败: {fb_err}"))
        })?;
        crate::db_migrate::migrate_legacy_json_if_needed(&opened);
        Ok(Mutex::new(opened))
    });
    let mutex = db_res.as_ref().map_err(Clone::clone)?;
    let guard = mutex
        .lock()
        .map_err(|_| "获取 SQLite 数据库锁失败".to_string())?;
    f(&guard)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DatabaseInfo {
    pub path: String,
    pub sqlite_version: String,
    pub schema_version: String,
    pub size_kb: f64,
    pub known_devices_count: i64,
    pub repos_count: i64,
    pub managed_apps_count: i64,
    pub local_sign_history_count: i64,
    pub migrated_files: Vec<String>,
}

pub fn get_database_info() -> Result<DatabaseInfo, String> {
    with_db(|conn| {
        let size_kb = std::fs::metadata(&conn.path)
            .map(|m| ((m.len() as f64 / 1024.0) * 10.0).round() / 10.0)
            .unwrap_or(0.0);
        let schema_version = conn
            .query_scalar_text(
                "SELECT value FROM schema_meta WHERE key = 'schema_version'",
                &[],
            )
            .unwrap_or_else(|| "1".to_string());
        let migrated_raw = conn
            .query_scalar_text(
                "SELECT value FROM schema_meta WHERE key = 'migrated_files'",
                &[],
            )
            .unwrap_or_default();
        let migrated_files = migrated_raw
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .collect();
        Ok(DatabaseInfo {
            path: conn.path.to_string_lossy().to_string(),
            sqlite_version: sqlite_version(),
            schema_version,
            size_kb,
            known_devices_count: conn.query_scalar_i64("SELECT COUNT(*) FROM known_devices", &[]),
            repos_count: conn.query_scalar_i64("SELECT COUNT(*) FROM repo_subscriptions", &[]),
            managed_apps_count: conn.query_scalar_i64("SELECT COUNT(*) FROM managed_apps", &[]),
            local_sign_history_count: conn
                .query_scalar_i64("SELECT COUNT(*) FROM local_sign_history", &[]),
            migrated_files,
        })
    })
}
