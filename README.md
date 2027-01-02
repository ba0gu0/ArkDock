# ArkDock（方舟坞）

面向 **HarmonyOS NEXT（HarmonyOS 5 / 6）** 的跨平台原生端侧自签部署工具与去中心化开源应用坞。采用「一核双端一源」架构，桌面端全面支持 **macOS / Windows / Linux**，手机端支持脱离电脑独立下载、自签安装与批量续签。

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-blue.svg)](LICENSE)
[![User Guide](https://img.shields.io/badge/文档-新手图文使用指南-0A59F7.svg)](docs/user-guide.md)
[![LINUX DO](https://img.shields.io/badge/Community-LINUX%20DO-1C1C1E.svg)](https://linux.do/)

![ArkDock 方舟坞双端全景预览](docs/images/showcase/hero-overview.png)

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

## 界面预览

### 桌面端：65+ 开源应用商店 & README 大屏预览

![桌面端开源商店与 README 预览](docs/images/showcase/desktop-store-annotated.png)

### 桌面端：双端协同同步 & 365 天续签中心

![桌面端设备同步与续签中心](docs/images/showcase/desktop-sync-renew-annotated.png)

### HarmonyOS NEXT 手机端：脱离电脑独立装机、自签与续签

![HarmonyOS NEXT 手机端核心界面预览](docs/images/showcase/mobile-showcase.png)

---

## 核心功能

- **开源应用商店与多源订阅**
  - 默认内置官方开源应用源（收录 65+ 款活跃纯开源 HarmonyOS NEXT 应用，配齐应用图标、实机截图与星标信息），离线状态下也能浏览内置应用目录。
  - 支持按分类、兼容性、已安装/可更新状态筛选与关键词搜索，应用详情内可直接阅读完整项目 README；支持自定义添加社区 JSON 软件源或 GitHub / Gitee / GitLab 仓库，一键安装、定向检查已装应用更新与批量升级。
- **本地 HAP 自签与改包双开**
  - 支持拖入、选取或直接通过系统「打开方式」将本地 `.hap` 安装包直达 ArkDock 本地自签（桌面端与手机端均支持系统「打开方式」，手机端亦支持「分享」直达），无需在本机单独配置 Java 或 DevEco Studio。
  - 安装前自动解析包名、版本号、原生 `.so` 与权限/受限 ACL 预检；支持保留原包名安装或等长改包名共存双开，并维护本地自签历史，可一键重装、更新推装或直接启动应用。
  - 提示：使用鸿蒙自带浏览器从 GitHub 下载 `.hap` 文件时可能出现文件损坏，建议改用商店内直接下载、其他浏览器或电脑端下载后再安装。
- **电脑与手机协同，脱离电脑独立使用**
  - 桌面端支持 USB 有线调试、Wi-Fi 无线调试（自动发现或手动填 `IP:端口`）与局域网扫码配对；连接后可一键签名安装或升级手机端 ArkDock，同步软件源与初始凭据，无调试直连时也可通过局域网向手机推送安装包。
  - 首次同步完成后，手机端即可完全脱离电脑，独立完成应用下载、自签安装、更新与批量续签。
- **已装应用托管与批量续签**
  - 自动纳管通过商店或本地自签安装的应用，也支持扫描并接入手机上已有的调试/自签应用，集中展示每个应用的签名剩余天数与到期状态（正常 / 7 天内临期 / 已过期）。
  - 支持按应用独立开关自动续签、单个应用立即续签，以及一键批量续签全部临期应用（优先续签普通应用，最后续签方舟坞本体）。
- **华为账号管理与 DevEco 账号/证书复用**
  - 支持华为个人开发者账号登录（实名账号 365 天 / 未实名 14 天），在应用内直接查看与管理 AGC 云端调试证书槽位及已注册设备；云端 3/3 调试槽位满且本地无匹配私钥时，可自动清理最旧槽位并重建。
  - 支持直接检测并一键复用本机 DevEco Studio 已登录的华为账号会话（macOS 系统钥匙串 / Windows KeePass 凭据库 / Linux 系统密钥环）以及工程中已有的调试证书（`.p12` / `.cer`），免去重复登录并避免重复占用云端槽位。
- **跨平台体验、更新与隐私保护**
  - 桌面端支持 macOS / Windows / Linux，内置中英文切换、浅色/深色/跟随系统主题、应用内检查更新与一键导出脱敏诊断报告；手机端内置小艺排错帮助入口。
  - 所有华为账号登录与签发请求均由本机直连华为官方服务，无第三方中转；签名私钥与凭据仅保存在本机用户目录或手机系统安全区，局域网配对与同步全程加密。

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

- **通用工具**：CMake ≥ 3.20、Rust (stable)、[Bun](https://bun.sh/)（三平台 `hdc` 与 `libusb` 已内置在 `desktop/src-tauri/vendor/hdc/`，无需临时下载 OpenHarmony SDK）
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

桌面端已内置 macOS（`arm64` / `x86_64`）、Windows（`x64`）与 Linux（`x64`）三平台 `hdc` + `libusb`（位于 `desktop/src-tauri/vendor/hdc/`），并通过 `desktop/package.json` 脚本（`scripts/build_native.mjs`）与 `desktop/src-tauri/build.rs` 自动调用 CMake 编译 `arkdock-core-cli` 与 `arkdock-hapsigner`、就地准备对应平台的 `hdc-runtime`，开源用户克隆后无需手动下载 SDK 或手工拷贝 Sidecar。

**macOS / Linux**：
```bash
cd desktop && bun install
bun run dev:tauri          # 自动编译 C++ 核心/重签引擎并准备内置 hdc 后启动开发模式
bun run build:app          # 自动编译原生依赖并打包桌面安装包（默认内嵌随包 hdc）
# 或在 macOS 上执行静态链接 OpenSSL 打包与动态库审计：
# cd .. && bash scripts/package_release.sh
```

**Windows (PowerShell x64)**：
```powershell
$env:OPENSSL_ROOT_DIR = "C:\Program Files\OpenSSL-Win64"
cd desktop
bun install
bun run dev:tauri          # 开发模式
bun run build:app          # 打包 NSIS 安装程序（默认内嵌随包 hdc）
```

> 单独调试或重建 C++ 原生组件可直接运行 `desktop/package.json` 中的分步脚本：`bun run build:core`（仅编 `arkdock-core-cli`）、`bun run build:hapsigner`（仅编 `arkdock-hapsigner`）、`bun run stage:hdc`（仅准备内置 `hdc`）、`bun run build:native`（全量准备）。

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
2. **三端桌面并行任务**（macOS Apple Silicon / macOS Intel / Windows x64 / Linux x64）：直接从仓内 `desktop/src-tauri/vendor/hdc/` 准备对应平台 `hdc` + `libusb`（零外部 SDK 下载），编译 `arkdock-core-cli` 与原生 `arkdock-hapsigner`，打包同一次运行生成的 HAP，并在隔离环境下实跑 `hdc -v` 与 `arkdock-hapsigner bench-selfsign` 端到端重签验签校验。
3. **签名与发布任务**（`publish`）：运行仓库单测与资源一致性校验，使用 Actions Secret `TAURI_SIGNING_PRIVATE_KEY` 为 macOS / Windows / Linux 更新包签名、用 `minisign` 复验公钥签名与 `SHA256SUMS`；勾选 `publish=true` 时创建 GitHub Release 并随附件发布 `latest.json`（不向 `main` 分支回写任何文件）。

---

## 社区与友情链接

- [LINUX DO](https://linux.do/) — 新的理想型社区，欢迎在 LINUX DO 交流 ArkDock 使用体验与 HarmonyOS NEXT 开源应用推荐。

---

## 许可证

本项目主体采用 **[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)**（`SPDX-License-Identifier: LicenseRef-MITNC-1.0`）。项目所集成或链接的上游第三方组件仍分别遵循其原有许可证，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
