use crate::db::{DbConn, SqlParam};

pub(crate) fn migrate_legacy_json_if_needed(conn: &DbConn) {
    if conn
        .query_scalar_text(
            "SELECT value FROM schema_meta WHERE key = 'migrated_json_v1'",
            &[],
        )
        .is_some()
    {
        return;
    }

    let dir = crate::storage::arkdock_data_dir();
    let backup_dir = dir.join("migrated_json_backup");
    let mut migrated_files: Vec<String> = Vec::new();

    // 1. config.json -> app_preferences
    let cfg_path = dir.join("config.json");
    if let Ok(raw) = std::fs::read_to_string(&cfg_path) {
        if let Ok(prefs) = serde_json::from_str::<crate::storage::AppPreferences>(&raw) {
            let pairs = [
                ("dual_transport_pref", prefs.dual_transport_pref),
                ("auto_reconnect_wireless", prefs.auto_reconnect_wireless.to_string()),
                ("local_keep_original_bundle", prefs.local_keep_original_bundle.to_string()),
                ("use_install_cache", prefs.use_install_cache.to_string()),
            ];
            for (k, v) in pairs {
                let _ = conn.execute(
                    "INSERT OR IGNORE INTO app_preferences (key, value) VALUES (?1, ?2)",
                    &[SqlParam::Text(k), SqlParam::Text(&v)],
                );
            }
            migrated_files.push("config.json".to_string());
        }
    }

    // 2. known_devices.json -> known_devices
    let dev_path = dir.join("known_devices.json");
    if let Ok(raw) = std::fs::read_to_string(&dev_path) {
        if let Ok(list) = serde_json::from_str::<Vec<crate::storage::KnownDeviceRecord>>(&raw) {
            for d in list {
                let model = crate::hdc::resolve_huawei_market_name("", "", &d.model);
                let _ = conn.execute(
                    "INSERT OR IGNORE INTO known_devices \
                     (udid, short_udid, model, api_version, bootstrapped, first_transport, last_transport, last_wireless_addr, last_synced_at, last_seen_at) \
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                    &[
                        SqlParam::Text(&d.udid),
                        SqlParam::Text(&d.short_udid),
                        SqlParam::Text(&model),
                        SqlParam::Text(&d.api_version),
                        SqlParam::Int(if d.bootstrapped { 1 } else { 0 }),
                        SqlParam::OptText(d.first_transport.as_deref()),
                        SqlParam::Text(&d.last_transport),
                        SqlParam::OptText(d.last_wireless_addr.as_deref()),
                        SqlParam::OptInt(d.last_synced_at.map(|v| v as i64)),
                        SqlParam::Int(d.last_seen_at as i64),
                    ],
                );
            }
            migrated_files.push("known_devices.json".to_string());
        }
    }

    // 3. repos.json -> repo_subscriptions
    let repos_path = dir.join("repos.json");
    if let Ok(raw) = std::fs::read_to_string(&repos_path) {
        if let Ok(list) = serde_json::from_str::<Vec<crate::storage::RepoSubscription>>(&raw) {
            for (idx, r) in list.into_iter().enumerate() {
                if r.url == "local://repo/community-source.json" {
                    continue;
                }
                let _ = conn.execute(
                    "INSERT OR IGNORE INTO repo_subscriptions (url, name, apps, updated, builtin, sort_order) \
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                    &[
                        SqlParam::Text(&r.url),
                        SqlParam::Text(&r.name),
                        SqlParam::Int(r.apps as i64),
                        SqlParam::Text(&r.updated),
                        SqlParam::Int(if r.builtin { 1 } else { 0 }),
                        SqlParam::Int(idx as i64),
                    ],
                );
            }
            migrated_files.push("repos.json".to_string());
        }
    }

    // 4. registry_*.json -> managed_apps
    if let Ok(entries) = std::fs::read_dir(&dir) {
        for entry in entries.flatten() {
            let fname = entry.file_name().to_string_lossy().to_string();
            if fname.starts_with("registry_") && fname.ends_with(".json") {
                let device_key = fname
                    .trim_start_matches("registry_")
                    .trim_end_matches(".json")
                    .to_string();
                if let Ok(raw) = std::fs::read_to_string(entry.path()) {
                    if let Ok(list) = serde_json::from_str::<Vec<crate::storage::ManagedAppRecord>>(&raw) {
                        for m in list {
                            let _ = conn.execute(
                                "INSERT OR IGNORE INTO managed_apps \
                                 (device_key, bundle_name, display_name, version_name, source_type, days_left, status, auto_renew, cache_mb) \
                                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                                &[
                                    SqlParam::Text(&device_key),
                                    SqlParam::Text(&m.bundle_name),
                                    SqlParam::Text(&m.display_name),
                                    SqlParam::Text(&m.version_name),
                                    SqlParam::Text(&m.source_type),
                                    SqlParam::Int(m.days_left as i64),
                                    SqlParam::Text(&m.status),
                                    SqlParam::Int(if m.auto_renew { 1 } else { 0 }),
                                    SqlParam::Real(m.cache_mb),
                                ],
                            );
                        }
                        migrated_files.push(fname);
                    }
                }
            }
        }
    }

    // 5. tracked_updates.json -> tracked_updates
    let tracked_path = dir.join("tracked_updates.json");
    if let Ok(raw) = std::fs::read_to_string(&tracked_path) {
        if let Ok(items) = serde_json::from_str::<Vec<serde_json::Value>>(&raw) {
            let ts = crate::storage::now_unix_secs() as i64;
            for item in items {
                if let Some(id) = item.get("id").and_then(|v| v.as_str()) {
                    if let Ok(s) = serde_json::to_string(&item) {
                        let _ = conn.execute(
                            "INSERT OR IGNORE INTO tracked_updates (id, payload_json, updated_at) VALUES (?1, ?2, ?3)",
                            &[SqlParam::Text(id), SqlParam::Text(&s), SqlParam::Int(ts)],
                        );
                    }
                }
            }
            migrated_files.push("tracked_updates.json".to_string());
        }
    }

    if !migrated_files.is_empty() {
        let _ = std::fs::create_dir_all(&backup_dir);
        for fname in &migrated_files {
            let src = dir.join(fname);
            let dst = backup_dir.join(fname);
            if src.exists() && !dst.exists() {
                let _ = std::fs::copy(&src, &dst);
            }
        }
    }

    let now_s = crate::storage::now_unix_secs().to_string();
    let migrated_summary = migrated_files.join(",");
    let _ = conn.execute("INSERT OR REPLACE INTO schema_meta (key, value) VALUES ('schema_version', '1')", &[]);
    let _ = conn.execute(
        "INSERT OR REPLACE INTO schema_meta (key, value) VALUES ('migrated_json_v1', ?1)",
        &[SqlParam::Text(&now_s)],
    );
    let _ = conn.execute(
        "INSERT OR REPLACE INTO schema_meta (key, value) VALUES ('migrated_files', ?1)",
        &[SqlParam::Text(&migrated_summary)],
    );
}
