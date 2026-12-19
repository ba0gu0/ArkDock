# ArkDock（方舟坞）

面向 **HarmonyOS NEXT（HarmonyOS 5 / 6）** 的跨平台原生端侧自签部署工具与去中心化开源应用坞。采用「一核双端一源」架构，桌面端全面支持 **macOS / Windows / Linux**，支持首次装机引导、手机端脱离电脑独立自签与续签，以及去中心化开源软件源订阅。

[![License](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)

---

## 平台支持与下载

前往 [GitHub Releases](https://github.com/ba0gu0/ArkDock/releases) 下载对应平台安装包（桌面端均已随包内置 `hdc`、`libusb` 与同版本 HarmonyOS 手机端 HAP，无需单独安装 DevEco Studio 或配置 `PATH`）：

| 平台 | 架构 / 要求 | 安装包 | 说明 |
| --- | --- | --- | --- |
| **macOS** | Apple Silicon (`arm64`) / Intel (`x86_64`)，macOS 11.0+ | `*_aarch64.dmg` / `*_x64.dmg` | 首次打开未公证包需执行 `xattr -cr` |
| **Windows** | Windows 10 / 11 (`x64`) | `*_x64-setup.exe` | NSIS 安装程序，未做 Authenticode 签名 |
| **Linux** | Ubuntu 24.04+ 等主流发行版 (`x64`) | `*_amd64.AppImage` / `*_amd64.deb` | 已内置 `$ORIGIN` 相对路径 `libusb` |
| **HarmonyOS NEXT** | `arm64-v8a`（API 12+） | `arkdock-mobile-unsigned.hap` | 推荐直接通过桌面端一键签名装机 |

在桌面端「偏好设置」点击「检查更新」，可分别检查桌面端（Tauri 签名更新包）与随包手机端 HAP 的新版本；所有发布产物均提供 `SHA256SUMS` 校验清单。

---

## 核心能力

- **零 JVM 原生 HAP 重签与同长改包共存**
  - 内置基于 C++17 + OpenSSL 3 + OpenHarmony `hapsigntool_cpp` 的原生重签引擎（macOS / Windows / Linux / HarmonyOS 统一引擎），支持含大量原生 `.so` 库的 fs-verity 代码签名与原地同长改包名双开。
- **双端协同与脱离电脑独立续签**
  - 桌面端（Tauri v2）内置 `hdc` 运行时，支持 USB 与 Wi-Fi 无线调试自动发现、按硬件 UDID 识别同一物理设备、一键签名推装手机端并同步凭据。
  - 手机端（HarmonyOS NEXT Stage 模型 + NAPI）通过本机无线调试回环与 HUKS 硬件加密存储，可脱离电脑独立下载开源应用、签名安装与批量续签（普通应用优先，ArkDock 本体置底自覆盖）。
- **单证书自动轮换与 DevEco 凭据复用**
  - 支持直接复用本机 DevEco Studio（macOS / Windows / Linux 默认配置目录）的 OAuth 会话与调试证书；云端 3/3 调试槽位满且本地无匹配私钥时自动清理最旧槽位并重建，减少手工管理成本。
- **去中心化开源软件源**
  - 开放静态 JSON 清单协议（[source.schema.json](repo/source.schema.json)），支持直接订阅 GitHub / Gitee / GitLab Release 或自定义源，自动解析版本号、权限与受限 ACL 预检。
- **安全与隐私原则**
  - 所有华为开发者 OAuth 与 AGC 接口请求均由本机直连华为官方域名，不经过任何第三方中转服务器。
  - 签名私钥（`.p12`）、证书与会话在桌面端存放在本机用户目录 `~/.arkdock/`（Windows 为 `%USERPROFILE%\.arkdock\`），在手机端存入系统 HUKS 安全区；局域网扫码连接采用一次性令牌与 ECDH P-256 + AES-256-GCM 双向加密，日常同步不传输私钥。

---

## 快速上手

### 前置条件

1. 一个华为开发者账号（未实名签发 14 天调试证书，实名后签发 365 天调试证书）。
2. 一台已开启「开发者选项 → USB 调试 / 无线调试」的 HarmonyOS NEXT 手机。
3. 桌面端安装包已内置 `hdc`，无需本机额外安装 DevEco Studio 或 OpenHarmony 命令行工具。

### 使用流程

1. **安装桌面端**：从 GitHub Releases 下载对应系统的 ArkDock 安装包，或参考下方源码构建说明自行编译。
   - **macOS**：当前未配置 Apple Developer 公证，首次打开若提示「已损坏 / 无法验证开发者」，在终端执行以下命令移除隔离属性后即可正常打开：
     ```bash
     xattr -cr /Applications/ArkDock.app
     ```
   - **Windows**：当前安装程序未做 Authenticode 代码签名，若 Windows Defender SmartScreen 提示未知发布者，点击「更多信息 → 仍要运行」即可。使用有线 USB 连接若设备未识别，请安装华为 USB 驱动或改用 Wi-Fi 无线调试。
   - **Linux**：
     - AppImage：赋予可执行权限后直接运行：`chmod +x ArkDock_*_amd64.AppImage && ./ArkDock_*_amd64.AppImage`
     - DEB（Debian / Ubuntu）：`sudo apt install ./ArkDock_*_amd64.deb`
     - 使用有线 USB 连接如遇权限不足，请配置华为设备（`VID 12d1`）的 `udev` 规则或改用 Wi-Fi 无线调试。
2. **登录账号与准备证书**：进入桌面端「账号证书」页，使用华为开发者 OAuth 登录，或直接一键复用本机 DevEco Studio 的会话与证书。
3. **连接设备并装机同步**：通过 USB 数据线或 Wi-Fi 无线调试连接手机，在「设备同步」页点击一键安装并同步手机端 ArkDock。
4. **浏览商店、自签与续签**：
   - 在「开源商店」订阅并安装开源 `.hap`；
   - 在「本地自签」拖入本地 `.hap` 完成权限/ACL 预检、原包名安装或同长改包共存；
   - 在「续签中心」一键扫描手机全部自签应用并批量续签。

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
3. **签名与发布任务**（`publish`）：运行仓库单测与资源一致性校验，使用 Actions Secret `TAURI_SIGNING_PRIVATE_KEY` 为 macOS / Windows / Linux 更新包签名、用 `minisign` 复验公钥签名与 `SHA256SUMS`；勾选 `publish=true` 时创建 GitHub Release 并同步更新清单 `updates/preview.json`。

---

## 仓库结构

```text
ArkDock/
├── core/        # 跨平台 C++17 核心静态库与 CLI（HAP 解析/改包、证书检查、加密同步、软件源解析、HDC 探测）
├── desktop/     # Tauri v2 + TypeScript + Rust 跨平台桌面客户端（macOS / Windows / Linux）
├── mobile/      # HarmonyOS NEXT 原生手机端（ArkTS/ArkUI + NAPI）
├── repo/        # 去中心化开源软件源 Schema (source.schema.json) 与官方默认主源 (default-source.json)
├── scripts/     # 跨平台构建与校验脚本（fetch_hdc.py / prepare_hdc.sh / build_mobile_native.sh / preview_release.ts / verify_all.sh / package_release.sh）
├── poc/         # 原生 HAP 重签引擎 (poc2-hap-resigner，含 Win32/Linux/macOS/OHOS 兼容层)、DevEco 凭据提取库 (poc3) 及早期协议原型
└── design/      # 181 机型设备插画资源
```

---

## 开源协议与免责声明

- 本项目基于 [Apache License 2.0](LICENSE) 开源；上游依赖与第三方组件许可详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- **免责声明**：ArkDock 仅用于开源软件的自签测试、学习研究与个人设备部署管理。请仅使用您本人合法持有的开发者账号与合规开源安装包，勿用于绕过商业授权、分发侵权软件或任何违反法律法规与平台条款的用途；因使用本项目产生的任何风险由使用者自行承担。
