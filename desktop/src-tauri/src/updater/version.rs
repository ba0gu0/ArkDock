pub(crate) use super::url_http::*;

/// 检查从 `-` 起始的后缀是否属于预发布版本标签（如 `-beta.1`、`-alpha.2`、`-rc1`），
/// 避免把 `-ohos`、`-unsigned`、`-arm64` 等平台/构建后缀误识别为预发布版本号。
fn match_prerelease_suffix_len(rest: &str) -> usize {
    if !rest.starts_with('-') || rest.len() < 2 {
        return 0;
    }
    let after_dash = &rest[1..];
    let lower = after_dash.to_ascii_lowercase();
    const PRE_PREFIXES: &[&str] = &[
        "alpha", "beta", "rc", "preview", "pre", "dev", "nightly", "snapshot", "canary", "test",
    ];
    let matched_prefix = PRE_PREFIXES.iter().find(|&&p| {
        if !lower.starts_with(p) {
            return false;
        }
        match lower.as_bytes().get(p.len()) {
            None => true,
            Some(&b) => b == b'.' || b == b'-' || b == b'_' || b.is_ascii_digit(),
        }
    });
    let Some(&prefix) = matched_prefix else {
        return 0;
    };
    let mut end = 1 + prefix.len();
    let bytes = rest.as_bytes();
    while end < bytes.len() {
        let b = bytes[end];
        if b.is_ascii_digit() {
            end += 1;
            continue;
        }
        if (b == b'.' || b == b'-' || b == b'_') && end + 1 < bytes.len() {
            let next_start = end + 1;
            let mut seg_end = next_start;
            while seg_end < bytes.len() && bytes[seg_end].is_ascii_alphanumeric() {
                seg_end += 1;
            }
            let seg = &rest[next_start..seg_end];
            let seg_lower = seg.to_ascii_lowercase();
            let is_numeric_seg = !seg.is_empty() && seg.bytes().all(|c| c.is_ascii_digit());
            let is_pre_word = PRE_PREFIXES.iter().any(|&p| seg_lower == p);
            if is_numeric_seg || is_pre_word {
                end = seg_end;
                continue;
            }
        }
        break;
    }
    end
}

/// 从文件名中提取版本号并用 `*` 生成通配符骨架，例如：
/// - `dsh-go-1.8.2-ohos-unsigned.hap` -> `dsh-go-*-ohos-unsigned.hap`
/// - `RokBot-v0.1.0-beta.1-unsigned.hap` -> `RokBot-*-unsigned.hap`
pub fn derive_asset_pattern(filename: &str, tag_hint: Option<&str>) -> String {
    let pat = filename.to_string();
    if let Some(tag) = tag_hint {
        if !tag.is_empty() && pat.contains(tag) {
            return pat.replace(tag, "*");
        }
        let bare = tag.trim_start_matches(['v', 'V']);
        if !bare.is_empty() && pat.contains(bare) {
            return pat.replace(bare, "*");
        }
    }
    let bytes = pat.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_digit() {
            let start = if i > 0 && (bytes[i - 1] == b'v' || bytes[i - 1] == b'V') {
                i - 1
            } else {
                i
            };
            let mut j = i;
            let mut dots = 0;
            while j < bytes.len() && (bytes[j].is_ascii_digit() || bytes[j] == b'.') {
                if bytes[j] == b'.' {
                    dots += 1;
                }
                j += 1;
            }
            if dots >= 1 && j - i >= 3 {
                let pre_len = match_prerelease_suffix_len(&pat[j..]);
                let end = j + pre_len;
                let mut out = String::new();
                out.push_str(&pat[..start]);
                out.push('*');
                out.push_str(&pat[end..]);
                return out;
            }
            i = j;
        } else {
            i += 1;
        }
    }
    pat
}

fn wildcard_matches(pattern: &str, text: &str) -> bool {
    let p = pattern.to_ascii_lowercase();
    let t = text.to_ascii_lowercase();
    let parts: Vec<&str> = p.split('*').collect();
    if parts.len() == 1 {
        return p == t;
    }
    let mut pos = 0usize;
    for (idx, part) in parts.iter().enumerate() {
        if part.is_empty() {
            continue;
        }
        if idx == 0 {
            if !t.starts_with(part) {
                return false;
            }
            pos = part.len();
        } else if idx == parts.len() - 1 {
            if !t[pos..].ends_with(part) {
                return false;
            }
            pos = t.len();
        } else if let Some(found) = t[pos..].find(part) {
            pos += found + part.len();
        } else {
            return false;
        }
    }
    true
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum PreIdent {
    Num(u64),
    Text(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ParsedVersion {
    core: Vec<u64>,
    prerelease: Vec<PreIdent>,
    has_digits: bool,
}

fn prerelease_stage_rank(word: &str) -> Option<u8> {
    match word {
        "dev" | "nightly" | "snapshot" | "canary" => Some(0),
        "alpha" | "a" => Some(1),
        "beta" | "b" => Some(2),
        "pre" | "preview" => Some(3),
        "rc" => Some(4),
        _ => None,
    }
}

fn push_prerelease_tokens(raw: &str, out: &mut Vec<PreIdent>) {
    for part in raw.split(['.', '-', '_']) {
        if part.is_empty() {
            continue;
        }
        let mut cur = String::new();
        let mut cur_is_digit: Option<bool> = None;
        for ch in part.chars() {
            let is_d = ch.is_ascii_digit();
            if let Some(prev_d) = cur_is_digit {
                if prev_d != is_d && !cur.is_empty() {
                    if prev_d {
                        out.push(PreIdent::Num(cur.parse::<u64>().unwrap_or(0)));
                    } else {
                        out.push(PreIdent::Text(cur.to_ascii_lowercase()));
                    }
                    cur.clear();
                }
            }
            cur.push(ch);
            cur_is_digit = Some(is_d);
        }
        if !cur.is_empty() {
            if cur_is_digit == Some(true) {
                out.push(PreIdent::Num(cur.parse::<u64>().unwrap_or(0)));
            } else {
                out.push(PreIdent::Text(cur.to_ascii_lowercase()));
            }
        }
    }
}

fn parse_semver(v: &str) -> ParsedVersion {
    let trimmed = v.trim().trim_start_matches(['v', 'V']);
    let without_build = trimmed.split('+').next().unwrap_or(trimmed).trim();
    let (main_part, dash_pre) = match without_build.split_once('-') {
        Some((m, p)) => (m, Some(p)),
        None => (without_build, None),
    };

    let mut core = Vec::new();
    let mut inline_pre = String::new();
    let mut has_digits = false;
    for seg in main_part.split('.') {
        let digits: String = seg.chars().take_while(|c| c.is_ascii_digit()).collect();
        let rest = &seg[digits.len()..];
        if !digits.is_empty() {
            has_digits = true;
            core.push(digits.parse::<u64>().unwrap_or(0));
        } else if !seg.is_empty() && core.is_empty() {
            continue;
        }
        if !rest.is_empty() {
            if !inline_pre.is_empty() {
                inline_pre.push('.');
            }
            inline_pre.push_str(rest);
        }
    }

    let mut prerelease = Vec::new();
    if !inline_pre.is_empty() {
        push_prerelease_tokens(&inline_pre, &mut prerelease);
    }
    if let Some(pre) = dash_pre {
        push_prerelease_tokens(pre, &mut prerelease);
    }

    ParsedVersion { core, prerelease, has_digits }
}

fn compare_pre_ident(a: &PreIdent, b: &PreIdent) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    match (a, b) {
        (PreIdent::Num(x), PreIdent::Num(y)) => x.cmp(y),
        (PreIdent::Num(_), PreIdent::Text(_)) => Ordering::Less,
        (PreIdent::Text(_), PreIdent::Num(_)) => Ordering::Greater,
        (PreIdent::Text(x), PreIdent::Text(y)) => {
            if let (Some(rx), Some(ry)) = (prerelease_stage_rank(x), prerelease_stage_rank(y)) {
                if rx != ry {
                    return rx.cmp(&ry);
                }
            }
            x.cmp(y)
        }
    }
}

pub fn is_prerelease_version(v: &str) -> bool {
    let parsed = parse_semver(v);
    parsed.has_digits && !parsed.prerelease.is_empty()
}

pub fn compare_versions(a: &str, b: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    let pa = parse_semver(a);
    let pb = parse_semver(b);
    let max_len = pa.core.len().max(pb.core.len());
    for i in 0..max_len {
        let va = *pa.core.get(i).unwrap_or(&0);
        let vb = *pb.core.get(i).unwrap_or(&0);
        if va != vb {
            return va.cmp(&vb);
        }
    }
    match (pa.prerelease.is_empty(), pb.prerelease.is_empty()) {
        (true, true) => Ordering::Equal,
        (true, false) => Ordering::Greater,
        (false, true) => Ordering::Less,
        (false, false) => {
            let min_len = pa.prerelease.len().min(pb.prerelease.len());
            for i in 0..min_len {
                let ord = compare_pre_ident(&pa.prerelease[i], &pb.prerelease[i]);
                if ord != Ordering::Equal {
                    return ord;
                }
            }
            pa.prerelease.len().cmp(&pb.prerelease.len())
        }
    }
}

pub fn matches_expected_hap_version(hap_ver: &str, expected_ver: &str) -> bool {
    if compare_versions(hap_ver, expected_ver) == std::cmp::Ordering::Equal {
        return true;
    }
    let p_hap = parse_semver(hap_ver);
    let p_exp = parse_semver(expected_ver);
    if p_exp.has_digits && !p_exp.prerelease.is_empty() && p_hap.has_digits && p_hap.prerelease.is_empty() {
        let max_len = p_hap.core.len().max(p_exp.core.len());
        return (0..max_len).all(|i| p_hap.core.get(i).copied().unwrap_or(0) == p_exp.core.get(i).copied().unwrap_or(0));
    }
    false
}

pub fn is_newer_version(latest: &str, current: &str) -> bool {
    let l = latest.trim();
    let c = current.trim();
    if l.is_empty() || l.eq_ignore_ascii_case("latest") || l.eq_ignore_ascii_case("rolling") {
        return false;
    }
    if c.is_empty() || c == "未安装" || c == "0.0.0" {
        return true;
    }
    if l.eq_ignore_ascii_case(c)
        || l.trim_start_matches(['v', 'V'])
            .eq_ignore_ascii_case(c.trim_start_matches(['v', 'V']))
    {
        return false;
    }
    let pl = parse_semver(l);
    let pc = parse_semver(c);
    if !pl.has_digits || !pc.has_digits {
        return false;
    }
    compare_versions(l, c) == std::cmp::Ordering::Greater
}

pub(crate) fn extract_semver_from_text(s: &str) -> Option<String> {
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_digit() {
            let start = if i > 0 && (bytes[i - 1] == b'v' || bytes[i - 1] == b'V') { i - 1 } else { i };
            let mut j = i;
            let mut dots = 0;
            while j < bytes.len() && (bytes[j].is_ascii_digit() || bytes[j] == b'.') {
                if bytes[j] == b'.' {
                    dots += 1;
                }
                j += 1;
            }
            if dots >= 1 && j - i >= 3 {
                let core_end = s[start..j].trim_end_matches('.').len() + start;
                let pre_len = match_prerelease_suffix_len(&s[core_end..]);
                let candidate = &s[start..core_end + pre_len];
                if candidate.contains('.') {
                    return Some(candidate.to_string());
                }
            }
            i = j;
        } else {
            i += 1;
        }
    }
    None
}

pub(crate) fn is_harmony_package_ext(name_or_path: &str) -> bool {
    let lower = name_or_path.to_ascii_lowercase();
    lower.ends_with(".hap")
        || lower.ends_with(".hsp")
        || lower.ends_with(".har")
        || lower.ends_with(".app")
}

pub(crate) fn score_asset(name: &str, pattern: Option<&str>) -> i32 {
    let lower = name.to_ascii_lowercase();
    if !is_harmony_package_ext(&lower) {
        return -1000;
    }
    let mut score = 10;
    if let Some(pat) = pattern {
        if !pat.is_empty() && wildcard_matches(pat, name) {
            score += 100;
        }
    }
    if lower.ends_with(".hap") {
        score += 20;
    } else if lower.ends_with(".hsp") {
        score += 14;
    } else if lower.ends_with(".har") {
        score += 12;
    }
    if lower.contains("ohos") || lower.contains("harmony") {
        score += 40;
    }
    if lower.contains("unsigned") {
        score += 20;
    }
    if lower.contains("arm64") || lower.contains("aarch64") {
        score += 10;
    }
    score
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prerelease_version_comparisons() {
        // 预发布版本低于同主版本号的正式版
        assert!(!is_newer_version("v0.1.0-beta.1", "0.1.0"));
        assert!(!is_newer_version("0.1.0-beta.1", "v0.1.0"));
        assert!(!is_newer_version("v0.1.0-rc.1", "0.1.0"));
        assert!(is_newer_version("0.1.0", "v0.1.0-beta.1"));
        assert!(is_newer_version("v0.1.0", "0.1.0-rc.2"));

        // 相同版本不提示更新
        assert!(!is_newer_version("v0.1.0-beta.1", "0.1.0-beta.1"));
        assert!(!is_newer_version("0.1.0-beta.1+build.12", "v0.1.0-beta.1"));

        // 预发布同主版本号内部递进比较
        assert!(is_newer_version("v0.1.0-beta.2", "v0.1.0-beta.1"));
        assert!(!is_newer_version("v0.1.0-beta.1", "v0.1.0-beta.2"));
        assert!(is_newer_version("v0.1.0-beta.10", "v0.1.0-beta.2"));
        assert!(is_newer_version("v0.1.0-beta.1", "v0.1.0-alpha.9"));
        assert!(is_newer_version("v0.1.0-rc.1", "v0.1.0-beta.9"));
        assert!(is_newer_version("v0.1.0-beta2", "v0.1.0-beta1"));
        assert!(is_newer_version("v0.1.0-beta10", "v0.1.0-beta2"));
        assert!(is_newer_version("v0.1.0-beta.1", "v0.1.0-beta"));

        // 跨主版本号比较
        assert!(is_newer_version("v0.2.0-alpha.1", "0.1.0"));
        assert!(is_newer_version("v0.1.1-beta.1", "0.1.0"));
        assert!(!is_newer_version("latest", "0.1.0"));

        // v2.0.0-rc1 / rc.2 预发布号递进与正式版比较
        assert!(is_prerelease_version("v2.0.0-rc1"));
        assert!(is_prerelease_version("v2.0.0-rc.2"));
        assert!(!is_prerelease_version("v2.0.0"));
        assert!(!is_prerelease_version("2.3.3+12231739"));
        assert!(is_newer_version("v2.0.0-rc2", "v2.0.0-rc1"));
        assert!(is_newer_version("v2.0.0-rc.2", "v2.0.0-rc1"));
        assert!(is_newer_version("v2.0.0-rc2", "2.0.0-rc.1"));
        assert!(!is_newer_version("v2.0.0-rc1", "v2.0.0-rc.1"));
        assert!(is_newer_version("v2.0.0-rc10", "v2.0.0-rc2"));
        assert!(is_newer_version("v2.0.0", "v2.0.0-rc.2"));
        assert!(!is_newer_version("v2.0.0-rc.2", "v2.0.0"));
        assert!(is_newer_version("2.3.3+12231739", "2.3.0+12230027"));
    }

    #[test]
    fn extract_and_pattern_preserve_prerelease() {
        assert_eq!(
            extract_semver_from_text("RokBot-v0.1.0-beta.1-unsigned.hap").as_deref(),
            Some("v0.1.0-beta.1")
        );
        assert_eq!(
            extract_semver_from_text("ArkDock_v2.0.0-rc.2_unsigned.hap").as_deref(),
            Some("v2.0.0-rc.2")
        );
        assert_eq!(
            extract_semver_from_text("app-v2.0.0-rc1-ohos.hap").as_deref(),
            Some("v2.0.0-rc1")
        );
        assert_eq!(
            extract_semver_from_text("dsh-go-1.8.2-ohos-unsigned.hap").as_deref(),
            Some("1.8.2")
        );
        assert_eq!(
            derive_asset_pattern("RokBot-v0.1.0-beta.1-unsigned.hap", None),
            "RokBot-*-unsigned.hap"
        );
        assert_eq!(
            derive_asset_pattern("dsh-go-1.8.2-ohos-unsigned.hap", None),
            "dsh-go-*-ohos-unsigned.hap"
        );
    }
}
