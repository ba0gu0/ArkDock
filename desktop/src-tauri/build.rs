use std::collections::HashSet;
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

fn copy_if_changed(src: &Path, dst: &Path, executable: bool) {
    if let Some(parent) = dst.parent() {
        fs::create_dir_all(parent).expect("创建目标目录失败");
    }
    let need_copy = match (fs::metadata(src), fs::metadata(dst)) {
        (Ok(src_m), Ok(dst_m)) => {
            src_m.len() != dst_m.len() || src_m.modified().ok() > dst_m.modified().ok()
        }
        _ => true,
    };
    if need_copy {
        fs::copy(src, dst).unwrap_or_else(|e| {
            panic!("复制 {} -> {} 失败: {e}", src.display(), dst.display())
        });
    }
    #[cfg(unix)]
    if executable {
        use std::os::unix::fs::PermissionsExt;
        if let Ok(meta) = fs::metadata(dst) {
            let mut perms = meta.permissions();
            perms.set_mode(0o755);
            let _ = fs::set_permissions(dst, perms);
        }
    }
    #[cfg(not(unix))]
    let _ = executable;
}

fn cache_home_matches(cache_text: &str, expected_src_dir: &Path) -> bool {
    let norm = |p: &str| p.replace('\\', "/").trim_end_matches('/').to_ascii_lowercase();
    let expected = norm(&expected_src_dir.to_string_lossy());
    cache_text.lines().any(|line| {
        line.strip_prefix("CMAKE_HOME_DIRECTORY:INTERNAL=")
            .is_some_and(|p| norm(p) == expected)
    })
}

fn stage_vendored_hdc_runtime(manifest_dir: &Path, target: &str) {
    let vendor_root = manifest_dir.join("vendor").join("hdc");
    let target_dir = vendor_root.join(target);
    let common_dir = vendor_root.join("common");
    if !target_dir.is_dir() {
        panic!(
            "缺少目标平台 {} 的内置 hdc 目录: {}",
            target,
            target_dir.display()
        );
    }

    let is_windows = target.contains("windows");
    let is_linux = target.contains("linux");
    let exe_name = if is_windows { "hdc.exe" } else { "hdc" };
    let lib_name = if is_windows {
        "libusb_shared.dll"
    } else if target.contains("darwin") {
        "libusb_shared.dylib"
    } else {
        "libusb_shared.so"
    };

    let notice_src = if target_dir.join("NOTICE.txt").is_file() {
        target_dir.join("NOTICE.txt")
    } else {
        common_dir.join("NOTICE.txt")
    };

    let assets: Vec<(PathBuf, &str, bool)> = vec![
        (target_dir.join(exe_name), exe_name, !is_windows),
        (target_dir.join(lib_name), lib_name, false),
        (notice_src, "NOTICE.txt", false),
        (common_dir.join("libusb-1.0.28.tar.gz"), "libusb-1.0.28.tar.gz", false),
        (common_dir.join("libusb-LICENSE.txt"), "libusb-LICENSE.txt", false),
    ];

    let dst_dir = manifest_dir.join("resources").join("hdc-runtime");
    fs::create_dir_all(&dst_dir).expect("创建 resources/hdc-runtime 目录失败");

    let expected_names: HashSet<&str> = assets.iter().map(|(_, n, _)| *n).collect();
    if let Ok(entries) = fs::read_dir(&dst_dir) {
        for entry in entries.flatten() {
            let file_name = entry.file_name();
            let name_str = file_name.to_string_lossy();
            if !expected_names.contains(name_str.as_ref()) {
                let p = entry.path();
                if p.is_dir() {
                    let _ = fs::remove_dir_all(p);
                } else {
                    let _ = fs::remove_file(p);
                }
            }
        }
    }

    for (src, dst_name, executable) in assets {
        if !src.is_file() {
            panic!("缺少内置 hdc 资源文件: {}", src.display());
        }
        println!("cargo:rerun-if-changed={}", src.display());
        copy_if_changed(&src, &dst_dir.join(dst_name), executable);
    }

    if is_linux && cfg!(target_os = "linux") {
        let _ = Command::new("patchelf")
            .args(["--set-rpath", "$ORIGIN"])
            .arg(dst_dir.join(exe_name))
            .status();
    }
}

fn build_core_cli_sidecar(manifest_dir: &Path, repo_root: &Path, target: &str, cmake_cfg: &str) {
    let is_windows = target.contains("windows");
    let exe_suffix = if is_windows { ".exe" } else { "" };
    let bin_name = format!("arkdock_core_cli{exe_suffix}");
    let core_dir = repo_root.join("core");
    let cmake_lists = core_dir.join("CMakeLists.txt");
    if !cmake_lists.exists() {
        panic!("未找到 core CMakeLists.txt: {}", cmake_lists.display());
    }

    println!("cargo:rerun-if-changed={}", cmake_lists.display());
    emit_rerun_for_dir(&core_dir.join("include"));
    emit_rerun_for_dir(&core_dir.join("src"));

    let build_dir = manifest_dir.join("target").join("cmake-core").join(target);
    let cache_text = fs::read_to_string(build_dir.join("CMakeCache.txt")).unwrap_or_default();
    let want_static = env::var("ARKDOCK_STATIC_OPENSSL").ok().as_deref() == Some("1");
    let home_matches = cache_home_matches(&cache_text, &core_dir);
    if !cache_text.is_empty() && !home_matches {
        let _ = fs::remove_file(build_dir.join("CMakeCache.txt"));
        let _ = fs::remove_dir_all(build_dir.join("CMakeFiles"));
    }
    let cache_matches = !cache_text.is_empty()
        && home_matches
        && (is_windows || cache_text.contains(&format!("CMAKE_BUILD_TYPE:STRING={cmake_cfg}")))
        && (!want_static || cache_text.contains("OPENSSL_USE_STATIC_LIBS:UNINITIALIZED=TRUE")
            || cache_text.contains("OPENSSL_USE_STATIC_LIBS:BOOL=ON"));
    let is_configured = cache_matches
        && (build_dir.join("Makefile").exists()
            || build_dir.join("build.ninja").exists()
            || build_dir.join("arkdock_core.sln").exists()
            || build_dir.join("arkdock_core_cli.vcxproj").exists());

    if !is_configured {
        let mut cfg_cmd = Command::new("cmake");
        cfg_cmd
            .arg("-S")
            .arg(&core_dir)
            .arg("-B")
            .arg(&build_dir)
            .arg(format!("-DCMAKE_BUILD_TYPE={cmake_cfg}"))
            .arg("-DARKDOCK_BUILD_TESTS=OFF")
            .arg("-DCMAKE_POLICY_VERSION_MINIMUM=3.5");
        if want_static {
            cfg_cmd.arg("-DOPENSSL_USE_STATIC_LIBS=TRUE");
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
            .expect("执行 cmake configure (core) 失败，请确认本机已安装 CMake");
        if !status.success() {
            panic!("CMake 配置 core 失败 (exit={status})");
        }
    }

    let mut build_cmd = Command::new("cmake");
    build_cmd
        .arg("--build")
        .arg(&build_dir)
        .arg("--target")
        .arg("arkdock_core_cli")
        .arg("--parallel");
    if is_windows {
        build_cmd.arg("--config").arg(cmake_cfg);
    }
    let status = build_cmd.status().expect("执行 cmake --build (core) 失败");
    if !status.success() {
        panic!("CMake 编译 arkdock_core_cli 失败 (exit={status})");
    }

    let built_bin = find_built_binary(&build_dir, &bin_name, cmake_cfg).unwrap_or_else(|| {
        panic!("CMake 编译完成但未在 {} 找到 {}", build_dir.display(), bin_name)
    });
    let sidecar_dst = manifest_dir
        .join("binaries")
        .join(format!("arkdock-core-cli-{target}{exe_suffix}"));
    copy_if_changed(&built_bin, &sidecar_dst, !is_windows);
}

fn build_hapsigner_sidecar(manifest_dir: &Path, repo_root: &Path, target: &str, cmake_cfg: &str) {
    let is_windows = target.contains("windows");
    let exe_suffix = if is_windows { ".exe" } else { "" };
    let bin_name = format!("arkdock-hapsigner{exe_suffix}");

    let hapsigner_dir = repo_root.join("core").join("hapsigner");
    let cmake_lists = hapsigner_dir.join("CMakeLists.txt");
    if !cmake_lists.exists() {
        panic!("未找到 C++ 工程 CMakeLists.txt: {}", cmake_lists.display());
    }

    println!("cargo:rerun-if-changed={}", cmake_lists.display());
    emit_rerun_for_dir(&hapsigner_dir.join("src"));
    emit_rerun_for_dir(&hapsigner_dir.join("compat"));

    let build_dir = manifest_dir
        .join("target")
        .join("cmake-hapsigner")
        .join(target);

    let cache_text = fs::read_to_string(build_dir.join("CMakeCache.txt")).unwrap_or_default();
    let want_static = env::var("ARKDOCK_STATIC_OPENSSL").ok().as_deref() == Some("1");
    let home_matches = cache_home_matches(&cache_text, &hapsigner_dir);
    if !cache_text.is_empty() && !home_matches {
        let _ = fs::remove_file(build_dir.join("CMakeCache.txt"));
        let _ = fs::remove_dir_all(build_dir.join("CMakeFiles"));
    }
    let cache_matches = !cache_text.is_empty()
        && home_matches
        && (is_windows || cache_text.contains(&format!("CMAKE_BUILD_TYPE:STRING={cmake_cfg}")))
        && (!want_static || cache_text.contains("ARKDOCK_STATIC_OPENSSL:BOOL=ON"));
    let is_configured = cache_matches
        && (build_dir.join("Makefile").exists()
            || build_dir.join("build.ninja").exists()
            || build_dir.join("arkdock_hapsigner.sln").exists()
            || build_dir.join("arkdock-hapsigner.vcxproj").exists());

    if !is_configured {
        let mut cfg_cmd = Command::new("cmake");
        cfg_cmd
            .arg("-S")
            .arg(&hapsigner_dir)
            .arg("-B")
            .arg(&build_dir)
            .arg(format!("-DCMAKE_BUILD_TYPE={cmake_cfg}"))
            .arg("-DCMAKE_POLICY_VERSION_MINIMUM=3.5");
        if want_static {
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
            panic!("CMake 配置 core/hapsigner 失败 (exit={status})");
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
    let status = build_cmd.status().expect("执行 cmake --build 失败");
    if !status.success() {
        panic!("CMake 编译 arkdock-hapsigner 失败 (exit={status})");
    }

    let built_bin = find_built_binary(&build_dir, &bin_name, cmake_cfg).unwrap_or_else(|| {
        panic!("CMake 编译完成但未在 {} 找到 {}", build_dir.display(), bin_name)
    });
    let sidecar_dst = manifest_dir
        .join("binaries")
        .join(format!("arkdock-hapsigner-{target}{exe_suffix}"));
    copy_if_changed(&built_bin, &sidecar_dst, !is_windows);
}

fn main() {
    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let target = env::var("TARGET").expect("TARGET");
    let profile = env::var("PROFILE").unwrap_or_else(|_| "debug".to_string());
    let cmake_cfg = if profile == "release" { "Release" } else { "Debug" };

    println!("cargo:rustc-env=ARKDOCK_TARGET_TRIPLE={target}");

    let repo_root = manifest_dir
        .parent()
        .and_then(|p| p.parent())
        .expect("repo root")
        .to_path_buf();

    stage_vendored_hdc_runtime(&manifest_dir, &target);
    build_core_cli_sidecar(&manifest_dir, &repo_root, &target, cmake_cfg);
    build_hapsigner_sidecar(&manifest_dir, &repo_root, &target, cmake_cfg);
    tauri_build::build();
}
