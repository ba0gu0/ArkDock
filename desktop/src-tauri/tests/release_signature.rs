use base64::{engine::general_purpose::STANDARD, Engine};
use minisign_verify::{PublicKey, Signature};
use serde_json::Value;
use std::{fs, path::PathBuf};

fn decode(value: &Value) -> String {
    String::from_utf8(STANDARD.decode(value.as_str().unwrap()).unwrap()).unwrap()
}

#[test]
#[ignore = "requires ARKDOCK_ASSETS pointing to the downloaded release"]
fn verify_release_signature() {
    let assets = PathBuf::from(std::env::var_os("ARKDOCK_ASSETS").unwrap());
    let config: Value = serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
    let manifest: Value =
        serde_json::from_slice(&fs::read(assets.join("latest.json")).unwrap()).unwrap();
    assert_eq!(manifest["version"], config["version"]);
    let key = PublicKey::decode(&decode(&config["plugins"]["updater"]["pubkey"])).unwrap();
    let platforms = manifest["platforms"].as_object().unwrap();
    assert_eq!(platforms.len(), 4);
    for entry in platforms.values() {
        let signature = Signature::decode(&decode(&entry["signature"])).unwrap();
        let file = entry["url"].as_str().unwrap().rsplit('/').next().unwrap();
        let package = fs::read(assets.join(file)).unwrap();
        key.verify(&package, &signature, true).unwrap();
        let version = format!("version:{}", env!("CARGO_PKG_VERSION"));
        assert!(signature.trusted_comment().split('\t').any(|part| part == version));
    }
}
