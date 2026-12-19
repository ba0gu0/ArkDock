use deveco_cert_extractor::{
    decrypt_bundle, discover_all_deveco_configs, discover_from_target, export_bundle,
    verify_p12_unlock, DecryptedSigningBundle, DiscoveredSigningConfig, P12VerifyResult,
};
use serde::Serialize;
use std::env;
use std::path::PathBuf;
use std::process;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CliBundleView {
    project_name: String,
    config_name: String,
    sign_type: String,
    key_alias: String,
    sign_alg: String,
    config_source: PathBuf,
    store_file: PathBuf,
    cert_path: PathBuf,
    profile_path: PathBuf,
    store_password: String,
    key_password: String,
    store_password_len: usize,
    same_password: bool,
    verify: Option<P12VerifyResult>,
}

fn mask_secret(secret: &str) -> String {
    format!("***(len={})***", secret.len())
}

fn to_cli_view(
    bundle: &DecryptedSigningBundle,
    reveal: bool,
    verify: bool,
) -> CliBundleView {
    CliBundleView {
        project_name: bundle.project_name.clone(),
        config_name: bundle.config_name.clone(),
        sign_type: bundle.sign_type.clone(),
        key_alias: bundle.key_alias.clone(),
        sign_alg: bundle.sign_alg.clone(),
        config_source: bundle.config_source.clone(),
        store_file: bundle.store_file.clone(),
        cert_path: bundle.cert_path.clone(),
        profile_path: bundle.profile_path.clone(),
        store_password: if reveal {
            bundle.store_password.clone()
        } else {
            mask_secret(&bundle.store_password)
        },
        key_password: if reveal {
            bundle.key_password.clone()
        } else {
            mask_secret(&bundle.key_password)
        },
        store_password_len: bundle.store_password.len(),
        same_password: bundle.store_password == bundle.key_password,
        verify: if verify {
            Some(verify_p12_unlock(bundle))
        } else {
            None
        },
    }
}

fn print_views(configs: &[DiscoveredSigningConfig], as_json: bool, reveal: bool, verify: bool) {
    let mut views = Vec::new();
    for cfg in configs {
        match decrypt_bundle(cfg) {
            Ok(bundle) => views.push(to_cli_view(&bundle, reveal, verify)),
            Err(err) => eprintln!(
                "[WARN] 解密失败 ({} / {}): {err}",
                cfg.project_name, cfg.config_name
            ),
        }
    }

    if as_json {
        println!(
            "{}",
            serde_json::to_string_pretty(&views).unwrap_or_else(|_| "[]".to_string())
        );
        return;
    }

    if views.is_empty() {
        println!("未发现可解密的 DevEco Studio 签名配置。");
        return;
    }

    for (idx, v) in views.iter().enumerate() {
        println!(
            "[{}] {} ({} / {})",
            idx + 1,
            v.project_name,
            v.config_name,
            v.sign_type
        );
        println!("    config   : {}", v.config_source.display());
        println!("    p12      : {}", v.store_file.display());
        println!("    cer      : {}", v.cert_path.display());
        println!("    p7b      : {}", v.profile_path.display());
        println!("    keyAlias : {} ({})", v.key_alias, v.sign_alg);
        println!(
            "    password : store={} key={} (same={})",
            v.store_password, v.key_password, v.same_password
        );
        if let Some(ref vr) = v.verify {
            println!(
                "    verify   : unlocked={} [{}] {}",
                vr.unlocked, vr.verifier, vr.detail
            );
        }
    }
}

fn print_usage() {
    eprintln!(
        "Usage:
  deveco-cert-extractor scan [--json] [--reveal] [--verify]
  deveco-cert-extractor extract <project-or-json5-path> [--json] [--reveal] [--verify]
  deveco-cert-extractor export <project-or-json5-path> --out <dir> [--config-name <name>]"
    );
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let Some(cmd) = args.first().map(String::as_str) else {
        print_usage();
        process::exit(1);
    };

    let as_json = args.iter().any(|a| a == "--json");
    let reveal = args.iter().any(|a| a == "--reveal");
    let verify = args.iter().any(|a| a == "--verify");

    match cmd {
        "scan" => {
            let configs = discover_all_deveco_configs();
            print_views(&configs, as_json, reveal, verify);
        }
        "extract" => {
            let Some(target) = args.get(1) else {
                print_usage();
                process::exit(1);
            };
            match discover_from_target(&PathBuf::from(target)) {
                Ok(configs) => print_views(&configs, as_json, reveal, verify),
                Err(err) => {
                    eprintln!("Error: {err}");
                    process::exit(1);
                }
            }
        }
        "export" => {
            let Some(target) = args.get(1) else {
                print_usage();
                process::exit(1);
            };
            let out_dir = args
                .windows(2)
                .find(|w| w[0] == "--out")
                .map(|w| PathBuf::from(&w[1]));
            let Some(out_dir) = out_dir else {
                eprintln!("Error: 缺少 --out <dir> 参数");
                print_usage();
                process::exit(1);
            };
            let config_name = args
                .windows(2)
                .find(|w| w[0] == "--config-name")
                .map(|w| w[1].as_str());

            let configs = match discover_from_target(&PathBuf::from(target)) {
                Ok(c) => c,
                Err(err) => {
                    eprintln!("Error: {err}");
                    process::exit(1);
                }
            };

            let selected = match config_name {
                Some(name) => configs.iter().find(|c| c.config_name == name),
                None => configs.first(),
            };
            let Some(cfg) = selected else {
                eprintln!("Error: 未找到匹配的签名配置");
                process::exit(1);
            };

            let bundle = match decrypt_bundle(cfg) {
                Ok(b) => b,
                Err(err) => {
                    eprintln!("Error: {err}");
                    process::exit(1);
                }
            };

            match export_bundle(&bundle, &out_dir) {
                Ok(res) => {
                    println!(
                        "{}",
                        serde_json::to_string_pretty(&res).unwrap_or_else(|_| "{}".to_string())
                    );
                }
                Err(err) => {
                    eprintln!("Error: {err}");
                    process::exit(1);
                }
            }
        }
        _ => {
            print_usage();
            process::exit(1);
        }
    }
}
