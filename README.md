# ArkDock（方舟坞）

面向 **HarmonyOS NEXT（HarmonyOS 5 / 6）** 的跨平台原生端侧自签部署工具与去中心化开源应用坞。采用「一核双端一源」架构，桌面端全面支持 **macOS / Windows / Linux**，手机端支持脱离电脑独立下载、自签安装与批量续签。

[![License](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![User Guide](https://img.shields.io/badge/文档-新手图文使用指南-0A59F7.svg)](docs/user-guide.md)

> **第一次使用？** 请直接查看专门编写的 **[新手图文使用指南（docs/user-guide.md）](docs/user-guide.md)** —— 内含完整步骤配图，手把手带你完成 **华为账号登录与实名激活 → 开启开发者模式（USB / Wi-Fi 双方案 + 信任授权区别）→ 安装并同步手机端 → 商店在线装应用与本地 HAP 自签**。

---

## 平台支持与下载

前往 [GitHub Releases](https://github.com/ba0gu0/ArkDock/releases) 下载对应平台安装包（桌面端均已随包内置 `hdc`、`libusb` 与同版本 HarmonyOS 手机端 HAP，无需单独安装 DevEco Studio 或配置 `PATH`）：

| 平台 | 架构 / 要求 | 安装包 | 说明 |
| --- | --- | --- | --- |
| **macOS** | Apple Silicon (`arm64`) / Intel (`x86_64`)，macOS 11.0+ | `*_aarch64.dmg` / `*_x64.dmg` | 首次打开未公证包需执行 `xattr -cr /Applications/ArkDock.app` |
| **Windows** | Windows 10 / 11 (`x64`) | `*_x64-setup.exe` | NSIS 安装程序，未做 Authenticode 签名 |
| **Linux** | Ubuntu 24.04+ 等主流发行版 (`x64`) | `*_amd64.AppImage` / `*_amd64.deb` | 已内置 `$ORIGIN` 相对路径 `libusb` |
| **HarmonyOS NEXT** | `arm64-v8a`（API 12+） | `arkdock-mobile-unsigned.hap` | 推荐直接通过桌面端一键签名装机 |

在桌面端「偏好设置」点击「检查更新」，可分别检查桌面端（Tauri 签名更新包）与随包手机端 HAP 的新版本；所有发布产物均提供 `SHA256SUMS` 校验清单。

---

## 快速上手（4 步完成）

| 步骤 | 操作摘要 | 详细图文 |
| :--- | :--- | :--- |
| **1. 登录华为账号** | 首次打开 PC 端进入「账号证书」点击登录，跳转浏览器激活华为开发者账号并按官方文档完成实名认证（实名 365 天 / 未实名 14 天）。 | [查看第 1 步图解](docs/user-guide.md#第-1-步首次打开并登录华为开发者账号) |
| **2. 连接手机调试** | 手机「设置 → 系统 → 关于本机」连点「软件版本」10 次开启开发者模式；开启 **USB 调试**（插线扫描，扫不到可重拔线多试几次）或同路由器 **Wi-Fi 无线调试**（填 `IP:端口` 连接），弹窗点「单次允许」即足够本次装机。 | [查看第 2 步图解](docs/user-guide.md#第-2-步手机开启开发者模式并连接电脑usb--wi-fi-双方案) |
| **3. 装机并同步** | PC 端点击一键安装手机端 ArkDock 并下发加密同步任务，手机端点击「确认」完成凭据与软件源同步。 | [查看第 3 步图解](docs/user-guide.md#第-3-步一键安装手机端-arkdock-并完成同步) |
| **4. 安装开源应用** | 在「开源商店」一键在线安装 65+ 款纯开源鸿蒙应用，或进「本地自签」选择本地 `.hap` 文件签名安装（支持原包名或等长改包名双开）。 | [查看第 4 步图解](docs/user-guide.md#第-4-步商店在线安装与本地-hap-自签安装) |

---

## 核心能力

- **零 JVM 原生 HAP 重签与同长改包共存**
  - 内置基于 C++17 + OpenSSL 3 + OpenHarmony `hapsigntool_cpp` 的原生重签引擎（macOS / Windows / Linux / HarmonyOS 统一引擎），支持含大量原生 `.so` 库的 fs-verity 代码签名与原地同长改包名双开。
- **官方远程开源主源 + 离线兜底与完整 README 预览**
  - 双端默认订阅官方远程开源主源 [`default-source.json`](https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json)（收录 65 款活跃高星纯开源鸿蒙应用，配齐真实应用图标与实机预览截图，无网自动回退到编译内嵌快照）。
  - 双端均接入开源 Markdown 渲染引擎（PC 端 `marked + highlight.js + DOMPurify` 居中 80% 大屏弹窗；手机端 `@luvi/lv-markdown-in` 原生渲染），支持代码高亮复制、图片放大与本地持久化缓存；更新检测仅对手机已装应用定向查询。
  - 双端商店列表均做防卡死优化（PC 端独立弹窗层隔离 + 分批懒挂 + 4 路并发视口图标队列；手机端 `LazyForEach` 虚拟化 + 图标解码降采样 + 首字母占位防白框）。
- **双端协同与脱离电脑独立续签**
  - 桌面端（Tauri v2）内置 `hdc` 运行时，支持 USB 与 Wi-Fi 无线调试自动发现、无调试直连时自动降级局域网同步推送、扫码重连免重复配对，以及按硬件 UDID 识别同一物理设备。
  - 手机端（HarmonyOS NEXT Stage 模型 + NAPI）通过本机无线调试回环与 HUKS 硬件加密存储，支持 `.hap` 系统「打开方式 / 分享」直达自签、拟态玻璃导航栏、小艺排错入口，并可脱离电脑独立完成应用安装与批量续签。
- **单证书自动轮换与 DevEco 凭据复用**
  - 支持直接复用本机 DevEco Studio（macOS / Windows / Linux 默认配置目录）的 OAuth 会话与调试证书；云端 3/3 调试槽位满且本地无匹配私钥时自动清理最旧槽位并重建。
- **安全与隐私原则**
  - 所有华为开发者 OAuth 与 AGC 接口请求均由本机直连华为官方域名，不经过任何第三方中转服务器。
  - 签名私钥（`.p12`）、证书与会话在桌面端存放在本机用户目录 `~/.arkdock/`（Windows 为 `%USERPROFILE%\.arkdock\`），在手机端存入系统 HUKS 安全区；局域网扫码连接采用一次性令牌与 ECDH P-256 + AES-256-GCM 双向加密，日常同步不传输私钥。

---

## 去中心化软件源

默认官方远程主源地址（每次点击「检查更新」自动同步远程最新清单，离线时回退本地内置副本）：

```text
https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json
```

任何开发者或社区都可以按 [repo/source.schema.json](repo/source.schema.json) 托管自己的静态 JSON 软件源，支持直接引用 GitHub / Gitee / GitLab Release、`update.json` 清单或直链 `.hap`，在 PC 端或手机端商店中随时订阅。

---

## 从源码构建

### 环境要求

- **通用工具**：CMake ≥ 3.20、Rust (stable)、[Bun](https://bun.sh/)、Python 3.11+（用于拉取校验随包 `hdc`）
- **macOS**：Xcode Command Line Tools、Homebrew `openssl@3`（`brew install openssl@3`）
- **Windows (x64)**：Visual Studio 2022（C++ 桌面开发工具链 MSVC x64）、Win64 OpenSSL 3.x 开发包（需包含 `VC/x64/MD` 静态库并设置 `OPENSSL_ROOT_DIR`）
- **Linux (Ubuntu 24.04 / Debian)**：
  ```bash
  sudo apt-get update
  sudo apt-get install -y \
    libwebkit2gtk-4.1-dev libayatana-appindicator3-dev libudev-dev \
    librsvg2-dev patchelf libssl-dev zlib1g-dev cmake ninja-build clang
  ```
- **HarmonyOS 手机端（可选，仅自行编译 HAP 时需要）**：DevEco Studio / OpenHarmony Command Line Tools（含 `hvigorw`、`ohpm` 与 OHOS NDK），并设置 `DEVECO_SDK_HOME`

### 1. 构建桌面端（macOS / Windows / Linux）

桌面端构建分为 3 步：编译 `arkdock-core-cli` Sidecar → 准备随包 `hdc`（可选，本地开发也可复用本机 `hdc`）→ 启动/打包 Tauri 桌面端（`desktop/src-tauri/build.rs` 会自动调用 CMake 编译原生重签 Sidecar `arkdock-hapsigner`）。

**macOS（Apple Silicon / Intel）**：
```bash
export OPENSSL_ROOT_DIR="$(brew --prefix openssl@3)"
cmake -S core -B core/build -DCMAKE_BUILD_TYPE=Release -DOPENSSL_ROOT_DIR="$OPENSSL_ROOT_DIR"
cmake --build core/build -j
mkdir -p desktop/src-tauri/binaries
cp core/build/arkdock_core_cli desktop/src-tauri/binaries/arkdock-core-cli-$(rustc -vV | awk '/host:/ {print $2}')

cd desktop && bun install
bun run tauri dev          # 开发模式
# 或执行静态打包与动态库审计（macOS Release）：
# cd .. && bash scripts/package_release.sh
```

**Windows (PowerShell x64)**：
```powershell
$env:OPENSSL_ROOT_DIR = "C:\Program Files\OpenSSL-Win64"
cmake -S core -B core/build -A x64 -DOPENSSL_USE_STATIC_LIBS=TRUE -DARKDOCK_BUILD_TESTS=OFF -DOPENSSL_ROOT_DIR="$env:OPENSSL_ROOT_DIR"
cmake --build core/build --config Release --parallel
New-Item -ItemType Directory -Force -Path desktop\src-tauri\binaries | Out-Null
Copy-Item core\build\Release\arkdock_core_cli.exe desktop\src-tauri\binaries\arkdock-core-cli-x86_64-pc-windows-msvc.exe

cd desktop
bun install
bun run tauri dev          # 开发模式
bun run tauri build --config src-tauri/tauri.portable.json --bundles nsis
```

**Linux (Ubuntu / Debian x64)**：
```bash
cmake -S core -B core/build -DCMAKE_BUILD_TYPE=Release
cmake --build core/build -j
mkdir -p desktop/src-tauri/binaries
cp core/build/arkdock_core_cli desktop/src-tauri/binaries/arkdock-core-cli-x86_64-unknown-linux-gnu

cd desktop && bun install
bun run tauri dev          # 开发模式
bun run tauri build --config src-tauri/tauri.portable.json --bundles appimage,deb
```

> 若需在本地打包时内置随包 `hdc` 与 `libusb`，可先设置 `HOS_SDK_HOME`（或运行 `python3 scripts/fetch_hdc.py`）再执行 `bash scripts/prepare_hdc.sh`，随后使用 `--config src-tauri/tauri.portable.json` 构建。

### 2. 编译 HarmonyOS 手机端 HAP（可选）

```bash
export DEVECO_SDK_HOME="/path/to/ohos/sdk"
bash scripts/build_mobile_native.sh   # 交叉编译 OHOS arm64-v8a OpenSSL 3 与原生库
bash mobile/build.sh hap              # 输出 entry-default-unsigned.hap
```

### 3. 全仓 6 门禁一键验证（macOS 开发环境）

```bash
chmod +x scripts/verify_all.sh
./scripts/verify_all.sh
```

依次执行：Core C++17 编译与单元测试 → 软件源 Schema 校验 → 业务文件行数门禁 → Desktop 前端构建与 Rust 离线单测 → Mobile ArkTS 构建与告警检查 → Mobile NAPI `arm64-v8a` 交叉编译。

### 更新 ArkDock 品牌图标

「磁吸生态块 · Snap-Dock Modules」母版为 `desktop/src-tauri/icons/icon.svg`。修改母版后运行 `bash scripts/generate_icons.sh`，同步 macOS / Windows / Linux 桌面图标及鸿蒙应用资源；用 `bash scripts/generate_icons.sh --check` 检查是否存在旧素材。不要单独更换某一端的生成图。

### GitHub Actions 全平台发布流水线

触发 [Release ArkDock](.github/workflows/release.yml)（`workflow_dispatch`）：

1. **HarmonyOS 任务**（Ubuntu 24.04）：从源码交叉编译 OHOS `arm64-v8a` OpenSSL、原生签名库与 NAPI，构建并校验 `arkdock-mobile-unsigned.hap`。
2. **三端桌面并行任务**（macOS Apple Silicon / macOS Intel / Windows x64 / Linux x64）：分别拉取并校验对应平台 `hdc` + `libusb`，编译 `arkdock-core-cli` 与原生 `arkdock-hapsigner`，打包同一次运行生成的 HAP，并在隔离环境下实跑 `hdc -v` 与 `arkdock-hapsigner bench-selfsign` 端到端重签验签校验。
3. **签名与发布任务**（`publish`）：运行仓库单测与资源一致性校验，使用 Actions Secret `TAURI_SIGNING_PRIVATE_KEY` 为 macOS / Windows / Linux 更新包签名、用 `minisign` 复验公钥签名与 `SHA256SUMS`；勾选 `publish=true` 时创建 GitHub Release 并随附件发布 `latest.json`（不向 `main` 分支回写任何文件）。
