use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes128Gcm, Nonce};
use hmac::{Hmac, Mac};
use sha2::Sha256;
use std::fs;
use std::path::{Path, PathBuf};

type HmacSha256 = Hmac<Sha256>;

/// Built-in 4th 16-byte root key component shared by DevEco Studio `KeyManager`
/// (`hwlib.jar`) and `hvigor-ohos-plugin` (`decipher-util.js`).
const BUILTIN_COMPONENT: [u8; 16] = [
    49, 243, 9, 115, 214, 175, 91, 184, 211, 190, 177, 88, 101, 131, 192, 119,
];

const PBKDF2_ITERATIONS: u32 = 10_000;
const KEY_LEN: usize = 16;
const AUTH_TAG_LEN: usize = 16;

fn is_ignored_os_entry(name: &str) -> bool {
    name == ".DS_Store" || name.eq_ignore_ascii_case("Thumbs.db")
}

/// RFC 2898 PBKDF2-HMAC-SHA256 producing a 16-byte (128-bit) derived key.
pub fn pbkdf2_hmac_sha256_16(password: &[u8], salt: &[u8], iterations: u32) -> [u8; KEY_LEN] {
    let mut mac = <HmacSha256 as Mac>::new_from_slice(password)
        .expect("HMAC accepts keys of any size");
    mac.update(salt);
    mac.update(&1u32.to_be_bytes());
    let mut u = mac.finalize().into_bytes();
    let mut acc = u;

    for _ in 1..iterations {
        let mut next = <HmacSha256 as Mac>::new_from_slice(password)
            .expect("HMAC accepts keys of any size");
        next.update(&u);
        u = next.finalize().into_bytes();
        for (a, b) in acc.iter_mut().zip(u.iter()) {
            *a ^= *b;
        }
    }

    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&acc[..KEY_LEN]);
    out
}

/// Decrypts DevEco Studio / hvigor AES-128-GCM wire format:
/// `[4B big-endian ct_and_tag_len][IV (total - 4 - ct_and_tag_len)][Ciphertext][16B Auth Tag]`.
pub fn aes_128_gcm_decrypt_ohos(key: &[u8; KEY_LEN], data: &[u8]) -> Result<Vec<u8>, String> {
    if data.len() < 32 {
        return Err(format!(
            "密文长度不足 32 字节（实际 {} 字节），无法按 DevEco AES-GCM 格式解密",
            data.len()
        ));
    }

    let ct_and_tag_len = u32::from_be_bytes([data[0], data[1], data[2], data[3]]) as usize;
    if ct_and_tag_len < AUTH_TAG_LEN || ct_and_tag_len + 4 > data.len() {
        return Err(format!(
            "密文头声明长度异常: ct_and_tag_len={ct_and_tag_len}, total={}",
            data.len()
        ));
    }

    let iv_len = data.len() - 4 - ct_and_tag_len;
    if iv_len != 12 {
        return Err(format!(
            "暂不支持非 12 字节 GCM IV（实际 {} 字节）",
            iv_len
        ));
    }

    let iv = &data[4..4 + iv_len];
    let ct_and_tag = &data[4 + iv_len..];

    let cipher = Aes128Gcm::new_from_slice(key)
        .map_err(|e| format!("初始化 AES-128-GCM 密钥失败: {e}"))?;
    let nonce = Nonce::from_slice(iv);
    cipher
        .decrypt(nonce, ct_and_tag)
        .map_err(|_| "AES-128-GCM 认证解密失败（密钥材料不匹配或密文损坏）".to_string())
}

fn read_single_file_in_dir(dir: &Path) -> Result<Vec<u8>, String> {
    let entries = fs::read_dir(dir)
        .map_err(|e| format!("无法读取材料目录 {}: {e}", dir.display()))?;

    let mut files: Vec<PathBuf> = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|e| format!("遍历目录 {} 失败: {e}", dir.display()))?;
        let name = entry.file_name();
        let name_str = name.to_string_lossy();
        if is_ignored_os_entry(&name_str) {
            continue;
        }
        let path = entry.path();
        if path.is_file() {
            files.push(path);
        }
    }

    if files.len() != 1 {
        return Err(format!(
            "目录 {} 期望包含 1 个材料文件，实际找到 {} 个",
            dir.display(),
            files.len()
        ));
    }

    fs::read(&files[0]).map_err(|e| format!("读取材料文件 {} 失败: {e}", files[0].display()))
}

fn read_fd_components(fd_dir: &Path) -> Result<Vec<[u8; KEY_LEN]>, String> {
    let entries = fs::read_dir(fd_dir)
        .map_err(|e| format!("无法读取 fd 材料目录 {}: {e}", fd_dir.display()))?;

    let mut subdirs: Vec<PathBuf> = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|e| format!("遍历 {} 失败: {e}", fd_dir.display()))?;
        let name = entry.file_name();
        if is_ignored_os_entry(&name.to_string_lossy()) {
            continue;
        }
        let path = entry.path();
        if path.is_dir() {
            subdirs.push(path);
        }
    }

    subdirs.sort();
    if subdirs.len() != 3 {
        return Err(format!(
            "目录 {} 期望包含 3 个分量目录，实际找到 {} 个",
            fd_dir.display(),
            subdirs.len()
        ));
    }

    let mut components = Vec::with_capacity(4);
    for sub in subdirs {
        let raw = read_single_file_in_dir(&sub)?;
        if raw.len() != KEY_LEN {
            return Err(format!(
                "材料分量 {} 长度应为 16 字节，实际 {} 字节",
                sub.display(),
                raw.len()
            ));
        }
        let mut arr = [0u8; KEY_LEN];
        arr.copy_from_slice(&raw);
        components.push(arr);
    }
    components.push(BUILTIN_COMPONENT);
    Ok(components)
}

/// Derives the 16-byte AES-128 work key from `<material_parent_dir>/material/`.
pub fn derive_work_key(material_parent_dir: &Path) -> Result<[u8; KEY_LEN], String> {
    let mat_dir = material_parent_dir.join("material");
    if !mat_dir.is_dir() {
        return Err(format!("未找到签名材料目录: {}", mat_dir.display()));
    }

    let components = read_fd_components(&mat_dir.join("fd"))?;
    let mut xored = [0u8; KEY_LEN];
    for comp in &components {
        for i in 0..KEY_LEN {
            xored[i] ^= comp[i];
        }
    }

    // Match Java `new String(bytes, UTF_8)` and Node `Buffer.toString("utf8")`:
    // invalid UTF-8 sequences become U+FFFD before PBKDF2.
    let lossy_pwd = String::from_utf8_lossy(&xored);
    let salt = read_single_file_in_dir(&mat_dir.join("ac"))?;
    let root_key = pbkdf2_hmac_sha256_16(lossy_pwd.as_bytes(), &salt, PBKDF2_ITERATIONS);

    let work_material = read_single_file_in_dir(&mat_dir.join("ce"))?;
    let work_key_vec = aes_128_gcm_decrypt_ohos(&root_key, &work_material)?;
    if work_key_vec.len() != KEY_LEN {
        return Err(format!(
            "解密后的工作密钥长度异常: 期望 16 字节，实际 {} 字节",
            work_key_vec.len()
        ));
    }

    let mut work_key = [0u8; KEY_LEN];
    work_key.copy_from_slice(&work_key_vec);
    Ok(work_key)
}

/// Decrypts a hex-encoded `storePassword` or `keyPassword` using `<material_parent_dir>/material/`.
pub fn decrypt_ohos_password(
    material_parent_dir: &Path,
    hex_cipher: &str,
) -> Result<String, String> {
    let trimmed = hex_cipher.trim();
    if trimmed.len() < 32 || trimmed.len() % 2 != 0 {
        return Err(format!(
            "加密密码十六进制串格式无效（长度 {}）",
            trimmed.len()
        ));
    }

    let cipher_bytes = hex::decode(trimmed)
        .map_err(|e| format!("加密密码十六进制解码失败: {e}"))?;
    let work_key = derive_work_key(material_parent_dir)?;
    let plain_bytes = aes_128_gcm_decrypt_ohos(&work_key, &cipher_bytes)?;
    String::from_utf8(plain_bytes).map_err(|e| format!("解密结果不是有效 UTF-8 文本: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_pbkdf2_rfc6070_sha256_vector() {
        let dk = pbkdf2_hmac_sha256_16(b"password", b"salt", 1);
        assert_eq!(hex::encode(dk), "120fb6cffcf8b32c43e7225256c4f837");
    }
}
