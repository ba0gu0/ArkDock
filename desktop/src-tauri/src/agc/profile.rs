use crate::hdc;
use crate::storage::{self, LocalSessionSummary};
use crate::updater;
use std::time::Duration;

fn is_masked_name(name: &str) -> bool {
    let t = name.trim();
    t.is_empty() || t.contains("****") || t.contains("***")
}

fn is_http_url(url: &str) -> bool {
    let t = url.trim();
    t.starts_with("http://") || t.starts_with("https://")
}

fn curl_json(args: &[String]) -> Option<serde_json::Value> {
    let curl = updater::curl_path();
    let refs: Vec<&str> = args.iter().map(String::as_str).collect();
    let out = hdc::run_cmd_with_timeout(&curl, &refs, Duration::from_secs(12)).ok()?;
    if !out.status.success() {
        return None;
    }
    serde_json::from_slice::<serde_json::Value>(&out.stdout).ok()
}

struct JwCheckInfo {
    name: String,
    nick_name: String,
    head_pic_url: String,
    user_id: String,
    access_token: String,
}

fn query_jw_token_check(login_host: &str, jwt: &str) -> Option<JwCheckInfo> {
    let url = format!(
        "{}/authrouter/auth/api/jwToken/check",
        login_host.trim_end_matches('/')
    );
    let args = vec![
        "-sS".to_string(),
        "-L".to_string(),
        "--connect-timeout".to_string(),
        "8".to_string(),
        "--max-time".to_string(),
        "10".to_string(),
        "-H".to_string(),
        format!("jwtToken: {jwt}"),
        "-H".to_string(),
        "refresh: true".to_string(),
        "-H".to_string(),
        "accept-language: zh-CN".to_string(),
        "-H".to_string(),
        "User-Agent: Chrome/49.0.2623.75".to_string(),
        url,
    ];
    let v = curl_json(&args)?;
    if !v.get("status").and_then(|x| x.as_bool()).unwrap_or(false) {
        return None;
    }
    let u = v.get("userInfo")?;
    Some(JwCheckInfo {
        name: u.get("name").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
        nick_name: u.get("nickName").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
        head_pic_url: u.get("headPicUrl").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
        user_id: u.get("userId").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
        access_token: u.get("accessToken").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
    })
}

fn query_huawei_account_get_info(access_token: &str) -> Option<(String, String)> {
    let args = vec![
        "-sS".to_string(),
        "-L".to_string(),
        "--connect-timeout".to_string(),
        "8".to_string(),
        "--max-time".to_string(),
        "10".to_string(),
        "-X".to_string(),
        "POST".to_string(),
        "-H".to_string(),
        "Content-Type: application/x-www-form-urlencoded".to_string(),
        "-H".to_string(),
        "User-Agent: Chrome/49.0.2623.75".to_string(),
        "--data-urlencode".to_string(),
        format!("access_token={access_token}"),
        "--data-urlencode".to_string(),
        "getNickName=1".to_string(),
        "https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo".to_string(),
    ];
    let v = curl_json(&args)?;
    if v.get("error").and_then(|x| x.as_str()).map(|s| !s.is_empty()).unwrap_or(false) {
        return None;
    }
    let display = v
        .get("displayName")
        .and_then(|x| x.as_str())
        .or_else(|| v.get("nickName").and_then(|x| x.as_str()))
        .unwrap_or("")
        .trim()
        .to_string();
    let pic = v
        .get("headPictureURL")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    Some((display, pic))
}

fn query_ups_team_name(agc_ups_host: &str, user_id: &str, access_token: &str) -> String {
    let url = format!(
        "{}/api/ups/user-permission-service/v1/user-team-list",
        agc_ups_host.trim_end_matches('/')
    );
    let args = vec![
        "-sS".to_string(),
        "-L".to_string(),
        "--connect-timeout".to_string(),
        "8".to_string(),
        "--max-time".to_string(),
        "10".to_string(),
        "-H".to_string(),
        format!("uid: {user_id}"),
        "-H".to_string(),
        format!("oauth2Token: {access_token}"),
        "-H".to_string(),
        "accept-language: zh-CN".to_string(),
        "-H".to_string(),
        "User-Agent: Chrome/49.0.2623.75".to_string(),
        url,
    ];
    let Some(v) = curl_json(&args) else {
        return String::new();
    };
    v.get("teams")
        .and_then(|x| x.as_array())
        .and_then(|arr| arr.first())
        .and_then(|item| item.get("name"))
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string()
}

/// 参考移动端 CloudAccountService：通过 jwToken/check -> GOpen.User.getInfo -> AGC user-team-list
/// 解析华为开发者真实未脱敏昵称与头像 URL，并回写缓存至 deveco_session.json。
pub fn refresh_session_profile(force: bool) -> LocalSessionSummary {
    let (session_path, _) = storage::active_session_and_autosign_dir();
    let Ok(raw) = std::fs::read_to_string(&session_path) else {
        return storage::load_local_session();
    };
    let Ok(mut doc) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return storage::load_local_session();
    };

    let existing_name = doc
        .get("userName")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let existing_avatar = doc
        .get("avatarUrl")
        .and_then(|x| x.as_str())
        .or_else(|| doc.get("headPicUrl").and_then(|x| x.as_str()))
        .or_else(|| doc.get("headPictureURL").and_then(|x| x.as_str()))
        .unwrap_or("")
        .trim()
        .to_string();

    if !force && !is_masked_name(&existing_name) && is_http_url(&existing_avatar) {
        return storage::load_local_session();
    }

    let jwt = doc
        .get("jwtToken")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let login_host = doc
        .get("loginHost")
        .and_then(|x| x.as_str())
        .filter(|s| !s.trim().is_empty())
        .unwrap_or("https://cn.devecostudio.huawei.com")
        .trim()
        .to_string();
    let agc_ups_host = doc
        .get("agcUpsHost")
        .and_then(|x| x.as_str())
        .filter(|s| !s.trim().is_empty())
        .unwrap_or("https://connect-api.cloud.huawei.com")
        .trim()
        .to_string();

    let mut display_name = if !is_masked_name(&existing_name) {
        existing_name.clone()
    } else {
        String::new()
    };
    let mut avatar_url = if is_http_url(&existing_avatar) {
        existing_avatar.clone()
    } else {
        String::new()
    };
    let mut access_token = doc
        .get("accessToken")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let mut user_id = doc
        .get("userId")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .trim()
        .to_string();

    if !jwt.is_empty() {
        if let Some(info) = query_jw_token_check(&login_host, &jwt) {
            if !is_masked_name(&info.nick_name) {
                display_name = info.nick_name;
            } else if display_name.is_empty() && !info.nick_name.is_empty() {
                display_name = info.nick_name;
            } else if display_name.is_empty() && !info.name.is_empty() {
                display_name = info.name;
            }
            if is_http_url(&info.head_pic_url) {
                avatar_url = info.head_pic_url;
            }
            if !info.user_id.is_empty() {
                user_id = info.user_id;
            }
            if !info.access_token.is_empty() {
                access_token = info.access_token;
            }
        }
    }

    if !access_token.is_empty() && (is_masked_name(&display_name) || avatar_url.is_empty()) {
        if let Some((hw_name, hw_pic)) = query_huawei_account_get_info(&access_token) {
            if !is_masked_name(&hw_name) {
                display_name = hw_name;
            }
            if is_http_url(&hw_pic) {
                avatar_url = hw_pic;
            }
        }
    }

    if is_masked_name(&display_name) && !access_token.is_empty() && !user_id.is_empty() {
        let team_name = query_ups_team_name(&agc_ups_host, &user_id, &access_token);
        if !is_masked_name(&team_name) {
            display_name = team_name;
        }
    }

    let mut changed = false;
    if let Some(obj) = doc.as_object_mut() {
        if !display_name.is_empty()
            && (!is_masked_name(&display_name) || existing_name.is_empty())
            && display_name != existing_name
        {
            obj.insert("userName".to_string(), serde_json::Value::String(display_name));
            changed = true;
        }
        if is_http_url(&avatar_url) && avatar_url != existing_avatar {
            obj.insert("avatarUrl".to_string(), serde_json::Value::String(avatar_url));
            changed = true;
        }
        if !access_token.is_empty()
            && obj.get("accessToken").and_then(|x| x.as_str()).unwrap_or("") != access_token
        {
            obj.insert("accessToken".to_string(), serde_json::Value::String(access_token));
            changed = true;
        }
    }

    if changed {
        if let Ok(text) = serde_json::to_string_pretty(&doc) {
            let _ = std::fs::write(&session_path, text);
        }
    }

    storage::load_local_session()
}
