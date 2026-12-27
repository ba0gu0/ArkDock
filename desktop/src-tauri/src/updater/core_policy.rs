use super::version::{compare_versions, is_newer_version, is_prerelease_version, score_asset};
use crate::{hdc, storage};
use serde::{Deserialize, Serialize};
use std::cmp::Ordering;
use std::sync::atomic::{AtomicU64, Ordering as AtomicOrd};
use std::time::Duration;

static EVAL_SEQ: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CoreAssetInput {
    pub name: String,
    pub url: String,
    pub size_bytes: i64,
    pub key_hint: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CoreReleaseInput {
    pub tag: String,
    pub prerelease: bool,
    pub draft: bool,
    pub assets: Vec<CoreAssetInput>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CoreReleaseRequest {
    pub installed_version: String,
    pub catalog_version: String,
    pub tag_hint: String,
    pub pattern_hint: String,
    pub upstream_latest_hint: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub allow_prerelease: Option<bool>,
    pub reject_ambiguous_tie: bool,
    pub releases: Vec<CoreReleaseInput>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CoreReleaseDecision {
    pub ok: bool,
    pub allow_prerelease: bool,
    pub latest_version: String,
    pub download_url: String,
    pub asset_name: String,
    pub size_bytes: i64,
    pub best_score: i32,
    pub has_update: bool,
    pub upstream_version_no_hap: String,
    pub status: String,
    pub error: String,
}

pub fn should_allow_prerelease(
    installed_ver: Option<&str>,
    catalog_ver: Option<&str>,
    tag_hint: Option<&str>,
) -> bool {
    installed_ver.map(is_prerelease_version).unwrap_or(false)
        || catalog_ver.map(is_prerelease_version).unwrap_or(false)
        || tag_hint.map(is_prerelease_version).unwrap_or(false)
}

/// 优先调用与移动端 N-API 共享的 C++17 `arkdock-core-cli eval-release` 决策内核，
/// 确保桌面端与手机端在预发布通道、资产评分、可更新判定及上游无鸿蒙包提示上 100% 一致。
pub fn evaluate_release_unified(req: &CoreReleaseRequest) -> CoreReleaseDecision {
    if let Some(cli) = storage::resolve_core_cli() {
        if let Ok(json_str) = serde_json::to_string(req) {
            let seq = EVAL_SEQ.fetch_add(1, AtomicOrd::Relaxed);
            let tmp = std::env::temp_dir()
                .join(format!("arkdock_eval_{}_{}.json", std::process::id(), seq));
            if std::fs::write(&tmp, json_str.as_bytes()).is_ok() {
                let tmp_str = tmp.to_string_lossy().to_string();
                let run_res = hdc::run_cmd_with_timeout(
                    &cli,
                    &["eval-release", &tmp_str],
                    Duration::from_secs(5),
                );
                let _ = std::fs::remove_file(&tmp);
                if let Ok(out) = run_res {
                    if out.status.success() {
                        if let Ok(dec) = serde_json::from_slice::<CoreReleaseDecision>(&out.stdout) {
                            return dec;
                        }
                    }
                }
            }
        }
    }
    evaluate_release_fallback(req)
}

fn evaluate_release_fallback(req: &CoreReleaseRequest) -> CoreReleaseDecision {
    let allow_pre = req.allow_prerelease.unwrap_or_else(|| {
        should_allow_prerelease(
            Some(&req.installed_version),
            Some(&req.catalog_version),
            Some(&req.tag_hint),
        )
    });
    let pat = (!req.pattern_hint.is_empty()).then_some(req.pattern_hint.as_str());
    let mut highest_upstream = String::new();
    let mut consider_up = |ver: &str, is_pre: bool| {
        let nv = ver.trim().trim_start_matches(['v', 'V']);
        if nv.is_empty() || !nv.as_bytes()[0].is_ascii_digit() { return; }
        if !allow_pre && (is_pre || is_prerelease_version(nv)) { return; }
        if highest_upstream.is_empty() || compare_versions(nv, &highest_upstream) == Ordering::Greater {
            highest_upstream = nv.to_string();
        }
    };
    if !req.upstream_latest_hint.is_empty() {
        consider_up(&req.upstream_latest_hint, is_prerelease_version(&req.upstream_latest_hint));
    }
    let mut best_stable: Option<(String, CoreAssetInput, i32)> = None;
    let mut best_any: Option<(String, CoreAssetInput, i32)> = None;
    for rel in &req.releases {
        if rel.draft { continue; }
        let nv = rel.tag.trim().trim_start_matches(['v', 'V']);
        if nv.is_empty() || !nv.as_bytes()[0].is_ascii_digit() { continue; }
        let is_pre = rel.prerelease || is_prerelease_version(nv);
        consider_up(nv, is_pre);
        let top = rel.assets.iter()
            .filter(|a| !a.name.is_empty() && !a.url.is_empty())
            .map(|a| {
                let mut sc = score_asset(&a.name, pat);
                let kl = a.key_hint.to_ascii_lowercase();
                if sc > 0 && (kl.contains("ohos") || kl.contains("harmony") || kl == "mobile") { sc += 50; }
                (a, sc)
            })
            .filter(|(_, sc)| *sc > 0)
            .max_by_key(|(_, sc)| *sc);
        if let Some((asset, sc)) = top {
            let upd = |slot: &mut Option<(String, CoreAssetInput, i32)>| {
                if slot.as_ref().map(|(v, _, _)| compare_versions(nv, v) == Ordering::Greater).unwrap_or(true) {
                    *slot = Some((nv.to_string(), asset.clone(), sc));
                }
            };
            if !is_pre { upd(&mut best_stable); }
            upd(&mut best_any);
        }
    }
    let chosen = if allow_pre { best_any } else { best_stable.or(best_any) };
    let Some((ver, asset, sc)) = chosen else {
        return CoreReleaseDecision {
            ok: false, allow_prerelease: allow_pre, latest_version: String::new(),
            download_url: String::new(), asset_name: String::new(), size_bytes: 0, best_score: 0,
            has_update: false, upstream_version_no_hap: highest_upstream,
            status: "unavailable".to_string(), error: "最近发布中未提供适用的 HAP".to_string(),
        };
    };
    let inst = req.installed_version.trim().trim_start_matches(['v', 'V']);
    let has_update = if inst.is_empty() { true } else { is_newer_version(&ver, inst) };
    let upstream_no_hap = if !highest_upstream.is_empty()
        && is_newer_version(&highest_upstream, &ver)
        && (inst.is_empty() || is_newer_version(&highest_upstream, inst))
    {
        highest_upstream
    } else {
        String::new()
    };
    let status = if has_update {
        "update_available"
    } else if !upstream_no_hap.is_empty() {
        "upstream_no_hap"
    } else if !inst.is_empty() && compare_versions(&ver, inst) == Ordering::Less {
        "local_newer"
    } else {
        "up_to_date"
    };
    CoreReleaseDecision {
        ok: true, allow_prerelease: allow_pre, latest_version: ver,
        download_url: asset.url, asset_name: asset.name, size_bytes: asset.size_bytes,
        best_score: sc, has_update, upstream_version_no_hap: upstream_no_hap,
        status: status.to_string(), error: String::new(),
    }
}
