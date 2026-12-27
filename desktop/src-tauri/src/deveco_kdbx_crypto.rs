use aes::cipher::{generic_array::GenericArray, BlockDecrypt, KeyInit};
use aes::{Aes128, Aes256};
use base64::Engine;
use sha2::{Digest, Sha256, Sha512};

/// IntelliJ Platform `EncryptionSupportKt.builtInEncryptionKey` (open-source community constant,
/// verified in DevEco Studio `intellij.platform.credentialStore.impl.jar`).
pub const INTELLIJ_BUILT_IN_AES_KEY: [u8; 16] = *b"Proxy Config Sec";
const SALSA20_KDBX_IV: [u8; 8] = [0xE8, 0x30, 0x09, 0x4B, 0x97, 0x20, 0x5D, 0x2A];

/// Parses IntelliJ `c.pwd` YAML (or legacy `pdb.pwd`) and decrypts the KeePass master key bytes.
pub fn decrypt_main_key_file(raw: &[u8]) -> Result<Vec<u8>, String> {
    let text = String::from_utf8_lossy(raw);
    if text.contains("value:") {
        let mut enc_type = String::new();
        let mut value_b64 = String::new();
        let mut in_value = false;
        for line in text.lines() {
            let trimmed = line.trim();
            if let Some(rest) = trimmed.strip_prefix("encryption:") {
                enc_type = rest.trim().to_ascii_uppercase();
                in_value = false;
            } else if let Some(rest) = trimmed.strip_prefix("value:") {
                let v = rest.trim().strip_prefix("!!binary").unwrap_or(rest.trim()).trim();
                value_b64.push_str(v);
                in_value = true;
            } else if in_value && !trimmed.is_empty() && !trimmed.contains(':') {
                value_b64.push_str(trimmed);
            } else if trimmed.contains(':') {
                in_value = false;
            }
        }
        let cleaned_b64: String = value_b64.chars().filter(|c| !c.is_whitespace()).collect();
        if cleaned_b64.is_empty() {
            return Err("DevEco c.pwd 缺少 value 字段".to_string());
        }
        let blob = base64::engine::general_purpose::STANDARD
            .decode(cleaned_b64.as_bytes())
            .map_err(|e| format!("解码 c.pwd Base64 失败: {e}"))?;
        return decrypt_main_key_blob(&enc_type, &blob);
    }

    let default_type = if cfg!(target_os = "windows") { "CRYPT_32" } else { "BUILT_IN" };
    decrypt_main_key_blob(default_type, raw)
}

fn decrypt_main_key_blob(enc_type: &str, blob: &[u8]) -> Result<Vec<u8>, String> {
    match enc_type {
        "CRYPT_32" => {
            #[cfg(target_os = "windows")]
            {
                let unwrapped = win32_dpapi_unprotect(blob)?;
                decrypt_intellij_aes_cbc(&unwrapped)
            }
            #[cfg(not(target_os = "windows"))]
            {
                let _ = blob;
                Err("c.pwd 使用了 Windows CRYPT_32 加密，仅可在原 Windows 系统解密".to_string())
            }
        }
        "" | "BUILT_IN" => decrypt_intellij_aes_cbc(blob),
        other => Err(format!("暂不支持的 DevEco c.pwd 加密类型: {other}")),
    }
}

/// Decrypts IntelliJ `AesEncryptionSupport` format: `[4B BE iv_len][iv][AES-128-CBC PKCS#7 ct]`.
pub fn decrypt_intellij_aes_cbc(data: &[u8]) -> Result<Vec<u8>, String> {
    if data.len() < 4 + 16 + 16 {
        return Err("IntelliJ AES 密文长度不足".to_string());
    }
    let iv_len = u32::from_be_bytes([data[0], data[1], data[2], data[3]]) as usize;
    if iv_len != 16 || data.len() < 4 + iv_len + 16 {
        return Err(format!("IntelliJ AES IV 长度异常: {iv_len}"));
    }
    let iv: [u8; 16] = data[4..20].try_into().map_err(|_| "IV 切片异常".to_string())?;
    aes128_cbc_decrypt(&INTELLIJ_BUILT_IN_AES_KEY, &iv, &data[20..])
}

fn aes128_cbc_decrypt(key: &[u8; 16], iv: &[u8; 16], ct: &[u8]) -> Result<Vec<u8>, String> {
    if ct.is_empty() || ct.len() % 16 != 0 {
        return Err("AES-128-CBC 密文未按 16 字节对齐".to_string());
    }
    let cipher = Aes128::new(GenericArray::from_slice(key));
    let mut out = Vec::with_capacity(ct.len());
    let mut prev = *iv;
    for chunk in ct.chunks_exact(16) {
        let mut block = *GenericArray::from_slice(chunk);
        cipher.decrypt_block(&mut block);
        for i in 0..16 {
            out.push(block[i] ^ prev[i]);
        }
        prev.copy_from_slice(chunk);
    }
    pkcs7_unpad(out)
}

pub fn aes256_cbc_decrypt(key: &[u8; 32], iv: &[u8; 16], ct: &[u8]) -> Result<Vec<u8>, String> {
    if ct.is_empty() || ct.len() % 16 != 0 {
        return Err("AES-256-CBC 密文未按 16 字节对齐".to_string());
    }
    let cipher = Aes256::new(GenericArray::from_slice(key));
    let mut out = Vec::with_capacity(ct.len());
    let mut prev = *iv;
    for chunk in ct.chunks_exact(16) {
        let mut block = *GenericArray::from_slice(chunk);
        cipher.decrypt_block(&mut block);
        for i in 0..16 {
            out.push(block[i] ^ prev[i]);
        }
        prev.copy_from_slice(chunk);
    }
    pkcs7_unpad(out)
}

fn pkcs7_unpad(mut data: Vec<u8>) -> Result<Vec<u8>, String> {
    let pad = *data.last().ok_or_else(|| "明文为空".to_string())? as usize;
    if pad == 0 || pad > 16 || pad > data.len() {
        return Err("PKCS#7 填充校验失败（密钥不匹配或密文损坏）".to_string());
    }
    if !data[data.len() - pad..].iter().all(|&b| b as usize == pad) {
        return Err("PKCS#7 填充字节无效".to_string());
    }
    data.truncate(data.len() - pad);
    Ok(data)
}

pub enum InnerStreamCipher {
    Salsa20 { key: [u8; 32], nonce: [u8; 8], counter: u64, buf: [u8; 64], pos: usize },
    ChaCha20 { key: [u8; 32], nonce: [u8; 12], counter: u32, buf: [u8; 64], pos: usize },
}

impl InnerStreamCipher {
    pub fn new(algo_id: u32, protected_key: &[u8]) -> Result<Self, String> {
        match algo_id {
            2 => {
                let key: [u8; 32] = Sha256::digest(protected_key).into();
                Ok(Self::Salsa20 { key, nonce: SALSA20_KDBX_IV, counter: 0, buf: [0; 64], pos: 64 })
            }
            3 => {
                let hash = Sha512::digest(protected_key);
                let mut key = [0u8; 32];
                let mut nonce = [0u8; 12];
                key.copy_from_slice(&hash[..32]);
                nonce.copy_from_slice(&hash[32..44]);
                Ok(Self::ChaCha20 { key, nonce, counter: 0, buf: [0; 64], pos: 64 })
            }
            other => Err(format!("不支持的 KDBX 内层流密码 ID: {other}")),
        }
    }

    pub fn apply_keystream(&mut self, data: &mut [u8]) {
        for b in data.iter_mut() {
            match self {
                Self::Salsa20 { key, nonce, counter, buf, pos } => {
                    if *pos >= 64 {
                        *buf = salsa20_block(key, nonce, *counter);
                        *counter = counter.wrapping_add(1);
                        *pos = 0;
                    }
                    *b ^= buf[*pos];
                    *pos += 1;
                }
                Self::ChaCha20 { key, nonce, counter, buf, pos } => {
                    if *pos >= 64 {
                        *buf = chacha20_block(key, nonce, *counter);
                        *counter = counter.wrapping_add(1);
                        *pos = 0;
                    }
                    *b ^= buf[*pos];
                    *pos += 1;
                }
            }
        }
    }
}

fn salsa20_block(key: &[u8; 32], nonce: &[u8; 8], counter: u64) -> [u8; 64] {
    let w = |b: &[u8]| u32::from_le_bytes(b.try_into().unwrap());
    let init = [
        0x6170_7865, w(&key[0..4]), w(&key[4..8]), w(&key[8..12]),
        w(&key[12..16]), 0x3320_646e, w(&nonce[0..4]), w(&nonce[4..8]),
        counter as u32, (counter >> 32) as u32, 0x7962_2d32, w(&key[16..20]),
        w(&key[20..24]), w(&key[24..28]), w(&key[28..32]), 0x6b20_6574,
    ];
    let mut x = init;
    for _ in 0..10 {
        x[4] ^= x[0].wrapping_add(x[12]).rotate_left(7);
        x[8] ^= x[4].wrapping_add(x[0]).rotate_left(9);
        x[12] ^= x[8].wrapping_add(x[4]).rotate_left(13);
        x[0] ^= x[12].wrapping_add(x[8]).rotate_left(18);
        x[9] ^= x[5].wrapping_add(x[1]).rotate_left(7);
        x[13] ^= x[9].wrapping_add(x[5]).rotate_left(9);
        x[1] ^= x[13].wrapping_add(x[9]).rotate_left(13);
        x[5] ^= x[1].wrapping_add(x[13]).rotate_left(18);
        x[14] ^= x[10].wrapping_add(x[6]).rotate_left(7);
        x[2] ^= x[14].wrapping_add(x[10]).rotate_left(9);
        x[6] ^= x[2].wrapping_add(x[14]).rotate_left(13);
        x[10] ^= x[6].wrapping_add(x[2]).rotate_left(18);
        x[3] ^= x[15].wrapping_add(x[11]).rotate_left(7);
        x[7] ^= x[3].wrapping_add(x[15]).rotate_left(9);
        x[11] ^= x[7].wrapping_add(x[3]).rotate_left(13);
        x[15] ^= x[11].wrapping_add(x[7]).rotate_left(18);
        x[1] ^= x[0].wrapping_add(x[3]).rotate_left(7);
        x[2] ^= x[1].wrapping_add(x[0]).rotate_left(9);
        x[3] ^= x[2].wrapping_add(x[1]).rotate_left(13);
        x[0] ^= x[3].wrapping_add(x[2]).rotate_left(18);
        x[6] ^= x[5].wrapping_add(x[4]).rotate_left(7);
        x[7] ^= x[6].wrapping_add(x[5]).rotate_left(9);
        x[4] ^= x[7].wrapping_add(x[6]).rotate_left(13);
        x[5] ^= x[4].wrapping_add(x[7]).rotate_left(18);
        x[11] ^= x[10].wrapping_add(x[9]).rotate_left(7);
        x[8] ^= x[11].wrapping_add(x[10]).rotate_left(9);
        x[9] ^= x[8].wrapping_add(x[11]).rotate_left(13);
        x[10] ^= x[9].wrapping_add(x[8]).rotate_left(18);
        x[12] ^= x[15].wrapping_add(x[14]).rotate_left(7);
        x[13] ^= x[12].wrapping_add(x[15]).rotate_left(9);
        x[14] ^= x[13].wrapping_add(x[12]).rotate_left(13);
        x[15] ^= x[14].wrapping_add(x[13]).rotate_left(18);
    }
    let mut out = [0u8; 64];
    for i in 0..16 {
        out[i * 4..(i + 1) * 4].copy_from_slice(&x[i].wrapping_add(init[i]).to_le_bytes());
    }
    out
}

fn chacha20_block(key: &[u8; 32], nonce: &[u8; 12], counter: u32) -> [u8; 64] {
    let w = |b: &[u8]| u32::from_le_bytes(b.try_into().unwrap());
    let init = [
        0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574,
        w(&key[0..4]), w(&key[4..8]), w(&key[8..12]), w(&key[12..16]),
        w(&key[16..20]), w(&key[20..24]), w(&key[24..28]), w(&key[28..32]),
        counter, w(&nonce[0..4]), w(&nonce[4..8]), w(&nonce[8..12]),
    ];
    let mut x = init;
    let qr = |s: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize| {
        s[a] = s[a].wrapping_add(s[b]); s[d] ^= s[a]; s[d] = s[d].rotate_left(16);
        s[c] = s[c].wrapping_add(s[d]); s[b] ^= s[c]; s[b] = s[b].rotate_left(12);
        s[a] = s[a].wrapping_add(s[b]); s[d] ^= s[a]; s[d] = s[d].rotate_left(8);
        s[c] = s[c].wrapping_add(s[d]); s[b] ^= s[c]; s[b] = s[b].rotate_left(7);
    };
    for _ in 0..10 {
        qr(&mut x, 0, 4, 8, 12); qr(&mut x, 1, 5, 9, 13);
        qr(&mut x, 2, 6, 10, 14); qr(&mut x, 3, 7, 11, 15);
        qr(&mut x, 0, 5, 10, 15); qr(&mut x, 1, 6, 11, 12);
        qr(&mut x, 2, 7, 8, 13); qr(&mut x, 3, 4, 9, 14);
    }
    let mut out = [0u8; 64];
    for i in 0..16 {
        out[i * 4..(i + 1) * 4].copy_from_slice(&x[i].wrapping_add(init[i]).to_le_bytes());
    }
    out
}

#[cfg(target_os = "windows")]
fn win32_dpapi_unprotect(data: &[u8]) -> Result<Vec<u8>, String> {
    #[repr(C)]
    struct DataBlob {
        cb_data: u32,
        pb_data: *mut u8,
    }
    #[link(name = "crypt32")]
    extern "system" {
        fn CryptUnprotectData(
            p_data_in: *mut DataBlob,
            ppsz_data_descr: *mut *mut u16,
            p_optional_entropy: *mut DataBlob,
            pv_reserved: *mut core::ffi::c_void,
            p_prompt_struct: *mut core::ffi::c_void,
            dw_flags: u32,
            p_data_out: *mut DataBlob,
        ) -> i32;
    }
    #[link(name = "kernel32")]
    extern "system" {
        fn LocalFree(h_mem: *mut core::ffi::c_void) -> *mut core::ffi::c_void;
    }
    if data.is_empty() || data.len() > u32::MAX as usize {
        return Err("DPAPI 密文长度无效".to_string());
    }
    let mut in_buf = data.to_vec();
    let mut in_blob = DataBlob { cb_data: in_buf.len() as u32, pb_data: in_buf.as_mut_ptr() };
    let mut out_blob = DataBlob { cb_data: 0, pb_data: std::ptr::null_mut() };
    let ok = unsafe {
        CryptUnprotectData(
            &mut in_blob,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            0x1, // CRYPTPROTECT_UI_FORBIDDEN
            &mut out_blob,
        )
    };
    if ok == 0 || out_blob.pb_data.is_null() {
        return Err("Windows DPAPI CryptUnprotectData 解密 c.pwd 失败".to_string());
    }
    let plain = unsafe {
        let slice = std::slice::from_raw_parts(out_blob.pb_data, out_blob.cb_data as usize);
        let v = slice.to_vec();
        LocalFree(out_blob.pb_data as *mut core::ffi::c_void);
        v
    };
    Ok(plain)
}
