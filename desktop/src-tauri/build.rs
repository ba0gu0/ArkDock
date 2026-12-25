use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn emit_rerun_for_dir(dir: &Path) {
    if let Ok(entries) = fs::read_dir(dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.is_file() {
                if let Some(ext) = p.extension().and_then(|e| e.to_str()) {
                    if matches!(ext, "cpp" | "cc" | "c" | "h" | "hpp" | "txt" | "cmake") {
                        println!("cargo:rerun-if-changed={}", p.display());
                    }
                }
            } else if p.is_dir() {
                let name = entry.file_name();
                let name_str = name.to_string_lossy();
                if !name_str.starts_with('.') && !name_str.starts_with("build") {
                    emit_rerun_for_dir(&p);
                }
            }
        }
    }
}

fn find_built_binary(build_dir: &Path, bin_name: &str, cfg: &str) -> Option<PathBuf> {
    let candidates = [
        build_dir.join(bin_name),
        build_dir.join(cfg).join(bin_name),
        build_dir.join("Release").join(bin_name),
        build_dir.join("Debug").join(bin_name),
    ];
    candidates.into_iter().find(|p| p.is_file())
}

fn build_hapsigner_sidecar() {
    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let target = env::var("TARGET").expect("TARGET");
    let profile = env::var("PROFILE").unwrap_or_else(|_| "debug".to_string());
    let is_windows = target.contains("windows");
    let exe_suffix = if is_windows { ".exe" } else { "" };
    let bin_name = format!("arkdock-hapsigner{exe_suffix}");
    let cmake_cfg = if profile == "release" { "Release" } else { "Debug" };

    // 导出目标三元组给 Rust 编译期使用（开发期定位 binaries/arkdock-hapsigner-<TARGET>）
    println!("cargo:rustc-env=ARKDOCK_TARGET_TRIPLE={target}");

    let repo_root = manifest_dir
        .parent()
        .and_then(|p| p.parent())
        .expect("repo root")
        .to_path_buf();
    let poc2_dir = repo_root.join("poc").join("poc2-hap-resigner");
    let cmake_lists = poc2_dir.join("CMakeLists.txt");
    if !cmake_lists.exists() {
        panic!(
            "未找到 C++ 工程 CMakeLists.txt: {}",
            cmake_lists.display()
        );
    }

    println!("cargo:rerun-if-changed={}", cmake_lists.display());
    emit_rerun_for_dir(&poc2_dir.join("src"));
    emit_rerun_for_dir(&poc2_dir.join("compat"));

    // 统一在 target/cmake-hapsigner/<TARGET> 下做增量隔离构建，三平台行为完全一致
    let build_dir = manifest_dir
        .join("target")
        .join("cmake-hapsigner")
        .join(&target);

    let cache_text = fs::read_to_string(build_dir.join("CMakeCache.txt")).unwrap_or_default();
    let want_static = env::var("ARKDOCK_STATIC_OPENSSL").ok().as_deref() == Some("1");
    let cache_matches = !cache_text.is_empty()
        && (is_windows || cache_text.contains(&format!("CMAKE_BUILD_TYPE:STRING={cmake_cfg}")))
        && (!want_static || cache_text.contains("ARKDOCK_STATIC_OPENSSL:BOOL=ON"));
    let is_configured = cache_matches
        && (build_dir.join("Makefile").exists()
            || build_dir.join("build.ninja").exists()
            || build_dir.join("arkdock_poc2_resigner.sln").exists()
            || build_dir.join("arkdock-hapsigner.vcxproj").exists());

    if !is_configured {
        let mut cfg_cmd = Command::new("cmake");
        cfg_cmd
            .arg("-S")
            .arg(&poc2_dir)
            .arg("-B")
            .arg(&build_dir)
            .arg(format!("-DCMAKE_BUILD_TYPE={cmake_cfg}"))
            .arg("-DCMAKE_POLICY_VERSION_MINIMUM=3.5");
        if env::var("ARKDOCK_STATIC_OPENSSL").ok().as_deref() == Some("1") {
            cfg_cmd.arg("-DARKDOCK_STATIC_OPENSSL=ON");
        }
        if target.starts_with("aarch64-apple-darwin") {
            cfg_cmd.arg("-DCMAKE_OSX_ARCHITECTURES=arm64");
        } else if target.starts_with("x86_64-apple-darwin") {
            cfg_cmd.arg("-DCMAKE_OSX_ARCHITECTURES=x86_64");
        } else if is_windows && target.starts_with("x86_64") {
            cfg_cmd.arg("-A").arg("x64");
        }
        if let Ok(ossl_root) = env::var("OPENSSL_ROOT_DIR") {
            if !ossl_root.trim().is_empty() {
                cfg_cmd.arg(format!("-DOPENSSL_ROOT_DIR={}", ossl_root.trim()));
            }
        }
        let status = cfg_cmd
            .status()
            .expect("执行 cmake configure 失败，请确认本机已安装 CMake");
        if !status.success() {
            panic!("CMake 配置 poc2-hap-resigner 失败 (exit={status})");
        }
    }

    let mut build_cmd = Command::new("cmake");
    build_cmd
        .arg("--build")
        .arg(&build_dir)
        .arg("--target")
        .arg("arkdock-hapsigner")
        .arg("--parallel");
    if is_windows {
        build_cmd.arg("--config").arg(cmake_cfg);
    }
    let status = build_cmd
        .status()
        .expect("执行 cmake --build 失败");
    if !status.success() {
        panic!("CMake 编译 arkdock-hapsigner 失败 (exit={status})");
    }

    let built_bin = find_built_binary(&build_dir, &bin_name, cmake_cfg).unwrap_or_else(|| {
        panic!(
            "CMake 编译完成但未在 {} 找到 {}",
            build_dir.display(),
            bin_name
        )
    });

    let binaries_dir = manifest_dir.join("binaries");
    fs::create_dir_all(&binaries_dir).expect("创建 binaries 目录失败");
    let sidecar_name = format!("arkdock-hapsigner-{target}{exe_suffix}");
    let sidecar_dst = binaries_dir.join(&sidecar_name);

    // 仅在目标不存在或源产物更新时复制，避免触发不必要的重打包
    let need_copy = match (fs::metadata(&built_bin), fs::metadata(&sidecar_dst)) {
        (Ok(src_m), Ok(dst_m)) => {
            src_m.len() != dst_m.len()
                || src_m.modified().ok() > dst_m.modified().ok()
        }
        _ => true,
    };

    if need_copy {
        fs::copy(&built_bin, &sidecar_dst).unwrap_or_else(|e| {
            panic!(
                "复制 sidecar {} -> {} 失败: {e}",
                built_bin.display(),
                sidecar_dst.display()
            )
        });
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if let Ok(meta) = fs::metadata(&sidecar_dst) {
                let mut perms = meta.permissions();
                perms.set_mode(0o755);
                let _ = fs::set_permissions(&sidecar_dst, perms);
            }
        }
    }
}

fn main() {
    build_hapsigner_sidecar();
    tauri_build::build();
}
