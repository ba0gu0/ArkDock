use crate::deveco_kdbx_crypto::{
    aes256_cbc_decrypt, decrypt_main_key_file, InnerStreamCipher,
};
use aes::cipher::{generic_array::GenericArray, BlockEncrypt, KeyInit};
use aes::Aes256;
use base64::Engine;
use flate2::read::GzDecoder;
use sha2::{Digest, Sha256};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

const KDBX_SIG_1: u32 = 0x9AA2_D903;
const KDBX_SIG_2: u32 = 0xB54B_FB67;

pub fn locate_deveco_kdbx_files(ide_dir: &Path) -> Option<(PathBuf, PathBuf)> {
    let custom_db = read_custom_keepass_db_path(ide_dir);
    let kdbx = custom_db.unwrap_or_else(|| ide_dir.join("c.kdbx"));
    if !kdbx.is_file() {
        return None;
    }
    let parent = kdbx.parent().unwrap_or(ide_dir);
    for pwd_name in ["c.pwd", "pdb.pwd"] {
        let pwd = parent.join(pwd_name);
        if pwd.is_file() {
            return Some((kdbx, pwd));
        }
    }
    None
}

fn read_custom_keepass_db_path(ide_dir: &Path) -> Option<PathBuf> {
    let xml = fs::read_to_string(ide_dir.join("options").join("security.xml")).ok()?;
    let idx = xml.find("name=\"keepassDb\"")?;
    let rest = &xml[idx..];
    let val_idx = rest.find("value=\"")?;
    let after = &rest[val_idx + 7..];
    let end = after.find('"')?;
    let raw = after[..end].trim();
    (!raw.is_empty()).then(|| PathBuf::from(raw))
}

pub fn read_jwt_from_deveco_kdbx(ide_dir: &Path) -> Result<Option<String>, String> {
    let Some((kdbx_path, pwd_path)) = locate_deveco_kdbx_files(ide_dir) else {
        return Ok(None);
    };
    let pwd_raw = fs::read(&pwd_path)
        .map_err(|e| format!("读取 DevEco KeePass 密钥文件失败 ({}): {e}", pwd_path.display()))?;
    let master_key = decrypt_main_key_file(&pwd_raw)?;
    let kdbx_raw = fs::read(&kdbx_path)
        .map_err(|e| format!("读取 DevEco KeePass 数据库失败 ({}): {e}", kdbx_path.display()))?;
    extract_entry_password_from_kdbx(&kdbx_raw, &master_key, "LoginPlugin", "jwtToken")
}

struct KdbxHeader {
    compression: u32,
    master_seed: Vec<u8>,
    transform_seed: Vec<u8>,
    transform_rounds: u64,
    encryption_iv: Vec<u8>,
    protected_stream_key: Vec<u8>,
    stream_start_bytes: Vec<u8>,
    inner_stream_id: u32,
}

fn parse_kdbx3_header(data: &[u8]) -> Result<(KdbxHeader, usize), String> {
    if data.len() < 12 {
        return Err("KDBX 文件过短".to_string());
    }
    let sig1 = u32::from_le_bytes(data[0..4].try_into().unwrap());
    let sig2 = u32::from_le_bytes(data[4..8].try_into().unwrap());
    let ver = u32::from_le_bytes(data[8..12].try_into().unwrap());
    if sig1 != KDBX_SIG_1 || sig2 != KDBX_SIG_2 {
        return Err("无效的 KDBX 文件魔数".to_string());
    }
    if (ver & 0xFFFF_0000) != 0x0003_0000 {
        return Err(format!("不支持的 KDBX 版本: 0x{ver:08x}"));
    }
    let mut hdr = KdbxHeader {
        compression: 0,
        master_seed: Vec::new(),
        transform_seed: Vec::new(),
        transform_rounds: 0,
        encryption_iv: Vec::new(),
        protected_stream_key: Vec::new(),
        stream_start_bytes: Vec::new(),
        inner_stream_id: 2,
    };
    let mut pos = 12usize;
    while pos + 3 <= data.len() {
        let field_id = data[pos];
        let len = u16::from_le_bytes([data[pos + 1], data[pos + 2]]) as usize;
        pos += 3;
        if pos + len > data.len() {
            return Err("KDBX Header 截断".to_string());
        }
        let val = &data[pos..pos + len];
        pos += len;
        match field_id {
            0 => return Ok((hdr, pos)),
            3 if val.len() == 4 => hdr.compression = u32::from_le_bytes(val.try_into().unwrap()),
            4 => hdr.master_seed = val.to_vec(),
            5 => hdr.transform_seed = val.to_vec(),
            6 if val.len() == 8 => hdr.transform_rounds = u64::from_le_bytes(val.try_into().unwrap()),
            7 => hdr.encryption_iv = val.to_vec(),
            8 => hdr.protected_stream_key = val.to_vec(),
            9 => hdr.stream_start_bytes = val.to_vec(),
            10 if val.len() == 4 => hdr.inner_stream_id = u32::from_le_bytes(val.try_into().unwrap()),
            _ => {}
        }
    }
    Err("KDBX 缺少结束头字段".to_string())
}

fn derive_kdbx3_final_key(master_password: &[u8], hdr: &KdbxHeader) -> Result<[u8; 32], String> {
    if hdr.transform_seed.len() != 32 || hdr.master_seed.len() != 32 {
        return Err("KDBX Seed 长度异常".to_string());
    }
    if hdr.transform_rounds == 0 || hdr.transform_rounds > 10_000_000 {
        return Err(format!("KDBX transform_rounds 超出合理范围: {}", hdr.transform_rounds));
    }
    // IntelliJ KdbxPassword: SHA-256(SHA-256(raw_password_bytes))
    let pass_hash = Sha256::digest(master_password);
    let composite = Sha256::digest(pass_hash);
    let mut left = *GenericArray::from_slice(&composite[..16]);
    let mut right = *GenericArray::from_slice(&composite[16..]);
    let aes = Aes256::new(GenericArray::from_slice(&hdr.transform_seed));
    for _ in 0..hdr.transform_rounds {
        aes.encrypt_block(&mut left);
        aes.encrypt_block(&mut right);
    }
    let mut transformed_in = [0u8; 32];
    transformed_in[..16].copy_from_slice(&left);
    transformed_in[16..].copy_from_slice(&right);
    let transformed = Sha256::digest(transformed_in);
    let mut hasher = Sha256::new();
    hasher.update(&hdr.master_seed);
    hasher.update(transformed);
    Ok(hasher.finalize().into())
}

fn read_hashed_blocks(mut slice: &[u8]) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    let mut expected_idx = 0u32;
    while slice.len() >= 40 {
        let idx = u32::from_le_bytes(slice[0..4].try_into().unwrap());
        let expected_hash = &slice[4..36];
        let block_len = u32::from_le_bytes(slice[36..40].try_into().unwrap()) as usize;
        slice = &slice[40..];
        if idx != expected_idx {
            return Err("KDBX HashedBlock 序号错位".to_string());
        }
        expected_idx = expected_idx.wrapping_add(1);
        if block_len == 0 {
            return Ok(out);
        }
        if block_len > slice.len() {
            return Err("KDBX HashedBlock 数据截断".to_string());
        }
        let block = &slice[..block_len];
        if Sha256::digest(block).as_slice() != expected_hash {
            return Err("KDBX HashedBlock SHA-256 校验失败".to_string());
        }
        out.extend_from_slice(block);
        slice = &slice[block_len..];
    }
    Ok(out)
}

pub fn extract_entry_password_from_kdbx(
    kdbx_bytes: &[u8],
    master_password: &[u8],
    target_title: &str,
    target_user: &str,
) -> Result<Option<String>, String> {
    let (hdr, body_offset) = parse_kdbx3_header(kdbx_bytes)?;
    if hdr.encryption_iv.len() != 16 || hdr.stream_start_bytes.len() != 32 {
        return Err("KDBX IV 或 StreamStartBytes 长度异常".to_string());
    }
    let final_key = derive_kdbx3_final_key(master_password, &hdr)?;
    let iv: [u8; 16] = hdr.encryption_iv.as_slice().try_into().unwrap();
    let decrypted = aes256_cbc_decrypt(&final_key, &iv, &kdbx_bytes[body_offset..])?;
    if decrypted.len() < 32 || decrypted[..32] != hdr.stream_start_bytes[..] {
        return Err("KDBX 主密码校验失败（StreamStartBytes 不匹配）".to_string());
    }
    let payload = read_hashed_blocks(&decrypted[32..])?;
    let xml_bytes = if hdr.compression == 1 {
        let mut dec = GzDecoder::new(payload.as_slice());
        let mut out = Vec::new();
        dec.read_to_end(&mut out)
            .map_err(|e| format!("KDBX GZip 解压失败: {e}"))?;
        out
    } else {
        payload
    };
    let xml = String::from_utf8(xml_bytes).map_err(|e| format!("KDBX XML 非 UTF-8: {e}"))?;
    let mut stream = InnerStreamCipher::new(hdr.inner_stream_id, &hdr.protected_stream_key)?;
    parse_kdbx_xml_entry(&xml, &mut stream, target_title, target_user)
}

fn xml_unescape(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
}

/// Scans KDBX XML in document order so inner stream cipher state stays strictly synchronized
/// across every `<Value Protected="True">` element.
fn parse_kdbx_xml_entry(
    xml: &str,
    stream: &mut InnerStreamCipher,
    target_title: &str,
    target_user: &str,
) -> Result<Option<String>, String> {
    let mut rest = xml;
    while let Some(entry_start) = rest.find("<Entry>") {
        let after_start = &rest[entry_start + 7..];
        let Some(entry_end) = after_start.find("</Entry>") else { break; };
        let entry_body = &after_start[..entry_end];
        rest = &after_start[entry_end + 8..];

        let mut title = String::new();
        let mut user = String::new();
        let mut password = String::new();
        let mut field_scan = entry_body;
        while let Some(s_idx) = field_scan.find("<String>") {
            let after_s = &field_scan[s_idx + 8..];
            let Some(s_end) = after_s.find("</String>") else { break; };
            let block = &after_s[..s_end];
            field_scan = &after_s[s_end + 9..];

            let key = block.find("<Key>").and_then(|k| {
                let a = &block[k + 5..];
                a.find("</Key>").map(|e| xml_unescape(a[..e].trim()))
            }).unwrap_or_default();

            let val = if let Some(v_start) = block.find("<Value") {
                let v_tail = &block[v_start..];
                if let Some(gt) = v_tail.find('>') {
                    let open_tag = &v_tail[..gt + 1];
                    let protected = open_tag.contains("Protected=\"True\"")
                        || open_tag.contains("Protected='True'");
                    if open_tag.ends_with("/>") {
                        String::new()
                    } else if let Some(v_end) = v_tail[gt + 1..].find("</Value>") {
                        let raw_val = v_tail[gt + 1..gt + 1 + v_end].trim();
                        if protected {
                            let mut bytes = base64::engine::general_purpose::STANDARD
                                .decode(raw_val.as_bytes())
                                .map_err(|e| format!("解码 KDBX Protected 值失败: {e}"))?;
                            stream.apply_keystream(&mut bytes);
                            String::from_utf8(bytes).unwrap_or_default()
                        } else {
                            xml_unescape(raw_val)
                        }
                    } else {
                        String::new()
                    }
                } else {
                    String::new()
                }
            } else {
                String::new()
            };

            match key.as_str() {
                "Title" => title = val,
                "UserName" => user = val,
                "Password" => password = val,
                _ => {}
            }
        }
        if title == target_title && user == target_user && !password.trim().is_empty() {
            return Ok(Some(password.trim().to_string()));
        }
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::deveco_kdbx_crypto::INTELLIJ_BUILT_IN_AES_KEY;
    use aes::Aes128;
    use flate2::{write::GzEncoder, Compression};
    use std::io::Write;

    fn aes128_cbc_encrypt_test(key: &[u8; 16], iv: &[u8; 16], pt: &[u8]) -> Vec<u8> {
        let pad = 16 - (pt.len() % 16);
        let mut buf = pt.to_vec();
        buf.extend(std::iter::repeat(pad as u8).take(pad));
        let cipher = Aes128::new(GenericArray::from_slice(key));
        let mut prev = *iv;
        let mut out = Vec::with_capacity(buf.len());
        for chunk in buf.chunks_exact(16) {
            let mut blk = [0u8; 16];
            for i in 0..16 { blk[i] = chunk[i] ^ prev[i]; }
            let mut g = *GenericArray::from_slice(&blk);
            cipher.encrypt_block(&mut g);
            prev.copy_from_slice(&g);
            out.extend_from_slice(&g);
        }
        out
    }

    fn aes256_cbc_encrypt_test(key: &[u8; 32], iv: &[u8; 16], pt: &[u8]) -> Vec<u8> {
        let pad = 16 - (pt.len() % 16);
        let mut buf = pt.to_vec();
        buf.extend(std::iter::repeat(pad as u8).take(pad));
        let cipher = Aes256::new(GenericArray::from_slice(key));
        let mut prev = *iv;
        let mut out = Vec::with_capacity(buf.len());
        for chunk in buf.chunks_exact(16) {
            let mut blk = [0u8; 16];
            for i in 0..16 { blk[i] = chunk[i] ^ prev[i]; }
            let mut g = *GenericArray::from_slice(&blk);
            cipher.encrypt_block(&mut g);
            prev.copy_from_slice(&g);
            out.extend_from_slice(&g);
        }
        out
    }

    #[test]
    fn roundtrip_intellij_c_pwd_and_kdbx3_salsa20_login_plugin() {
        let master_pwd = b"test-master-key-32-bytes-0123456";
        let iv_pwd = [0x11u8; 16];
        let mut blob = Vec::new();
        blob.extend_from_slice(&16u32.to_be_bytes());
        blob.extend_from_slice(&iv_pwd);
        blob.extend_from_slice(&aes128_cbc_encrypt_test(&INTELLIJ_BUILT_IN_AES_KEY, &iv_pwd, master_pwd));
        let yaml = format!(
            "encryption: BUILT_IN\nisAutoGenerated: true\nvalue: !!binary {}\n",
            base64::engine::general_purpose::STANDARD.encode(&blob)
        );
        let recovered_pwd = decrypt_main_key_file(yaml.as_bytes()).expect("decrypt c.pwd");
        assert_eq!(recovered_pwd, master_pwd);

        let master_seed = [0x22u8; 32];
        let transform_seed = [0x33u8; 32];
        let enc_iv = [0x44u8; 16];
        let protected_key = [0x55u8; 32];
        let start_bytes = [0x66u8; 32];
        let mut enc_stream = InnerStreamCipher::new(2, &protected_key).unwrap();
        let mut dummy_pw = b"other-secret".to_vec();
        enc_stream.apply_keystream(&mut dummy_pw);
        let mut jwt_pw = b"eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiIxMjMifQ.sigXYZ".to_vec();
        enc_stream.apply_keystream(&mut jwt_pw);
        let xml = format!(
            "<KeePassFile><Root><Group><Name>IntelliJ Platform</Name>\
             <Entry><String><Key>Title</Key><Value>Other</Value></String>\
             <String><Key>UserName</Key><Value>u</Value></String>\
             <String><Key>Password</Key><Value Protected=\"True\">{}</Value></String></Entry>\
             <Entry><String><Key>Title</Key><Value>LoginPlugin</Value></String>\
             <String><Key>UserName</Key><Value>jwtToken</Value></String>\
             <String><Key>Password</Key><Value Protected=\"True\">{}</Value></String></Entry>\
             </Group></Root></KeePassFile>",
            base64::engine::general_purpose::STANDARD.encode(&dummy_pw),
            base64::engine::general_purpose::STANDARD.encode(&jwt_pw),
        );
        let mut gz = GzEncoder::new(Vec::new(), Compression::default());
        gz.write_all(xml.as_bytes()).unwrap();
        let gz_bytes = gz.finish().unwrap();

        let mut plain_body = start_bytes.to_vec();
        plain_body.extend_from_slice(&0u32.to_le_bytes());
        plain_body.extend_from_slice(&Sha256::digest(&gz_bytes));
        plain_body.extend_from_slice(&(gz_bytes.len() as u32).to_le_bytes());
        plain_body.extend_from_slice(&gz_bytes);
        plain_body.extend_from_slice(&1u32.to_le_bytes());
        plain_body.extend_from_slice(&[0u8; 32]);
        plain_body.extend_from_slice(&0u32.to_le_bytes());

        let mut kdbx = Vec::new();
        kdbx.extend_from_slice(&KDBX_SIG_1.to_le_bytes());
        kdbx.extend_from_slice(&KDBX_SIG_2.to_le_bytes());
        kdbx.extend_from_slice(&0x0003_0001u32.to_le_bytes());
        let push_hdr = |buf: &mut Vec<u8>, id: u8, v: &[u8]| {
            buf.push(id);
            buf.extend_from_slice(&(v.len() as u16).to_le_bytes());
            buf.extend_from_slice(v);
        };
        push_hdr(&mut kdbx, 3, &1u32.to_le_bytes());
        push_hdr(&mut kdbx, 4, &master_seed);
        push_hdr(&mut kdbx, 5, &transform_seed);
        push_hdr(&mut kdbx, 6, &10u64.to_le_bytes());
        push_hdr(&mut kdbx, 7, &enc_iv);
        push_hdr(&mut kdbx, 8, &protected_key);
        push_hdr(&mut kdbx, 9, &start_bytes);
        push_hdr(&mut kdbx, 10, &2u32.to_le_bytes());
        push_hdr(&mut kdbx, 0, &[]);

        let (parsed_hdr, _) = parse_kdbx3_header(&kdbx).unwrap();
        let final_key = derive_kdbx3_final_key(&recovered_pwd, &parsed_hdr).unwrap();
        kdbx.extend_from_slice(&aes256_cbc_encrypt_test(&final_key, &enc_iv, &plain_body));

        let extracted = extract_entry_password_from_kdbx(&kdbx, &recovered_pwd, "LoginPlugin", "jwtToken")
            .expect("decrypt kdbx");
        assert_eq!(extracted.as_deref(), Some("eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiIxMjMifQ.sigXYZ"));
    }
}
