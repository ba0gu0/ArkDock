桌面端已随包内置 `hdc`、`libusb` 与本次构建的 HarmonyOS `arm64-v8a` 未签名 HAP，开箱即用，无需本机安装 DevEco Studio 或 Java。

| 平台 | 架构 / 要求 | 下载文件 | 首次打开说明 |
| --- | --- | --- | --- |
| **macOS** | Apple Silicon (`arm64`) / Intel (`x86_64`)，macOS 11.0+ | `*_aarch64.dmg` / `*_x64.dmg` | 未做 Apple 公证，如提示已损坏请运行 `xattr -cr /Applications/ArkDock.app` |
| **Windows** | Windows 10 / 11 (`x64`) | `*_x64-setup.exe` | 未做 Authenticode 签名，SmartScreen 提示请点「更多信息 → 仍要运行」 |
| **Linux** | Ubuntu 24.04+ 等主流发行版 (`x64`) | `*_amd64.AppImage` / `*_amd64.deb` | AppImage 需 `chmod +x`；DEB 可用 `sudo apt install ./ArkDock_*_amd64.deb` |
| **HarmonyOS NEXT** | `arm64-v8a`（API 12+） | `arkdock-mobile-unsigned.hap` | 推荐直接通过桌面端一键签名推装 |

- 桌面自动更新包（`*.app.tar.gz`、`*_x64-setup.exe`、`*_amd64.AppImage`）均使用 ArkDock 更新密钥签名，所有产物可用 `SHA256SUMS` 校验。
- `v2.0.0-rc.3` 主要更新：
  - 内置开源商店扩充至 65 款高星活跃纯开源鸿蒙应用（均配齐 GitHub 源码真实图标与实机预览截图），双端更新检测改为仅针对手机已装应用定向检查；
  - 双端接入开源 Markdown 引擎（PC 端 `marked + highlight.js + DOMPurify` 居中 80% 大屏预览，手机端 `@luvi/lv-markdown-in` 原生渲染），均支持代码复制、图片放大与本地磁盘缓存；
  - 双端商店列表防卡死改造（PC 端弹窗层隔离 + 分批懒挂载 + 4 路并发视口图标队列，手机端 `LazyForEach` + 图标解码降采样 + 首字母占位防白框）；
  - 手机端支持 `.hap` 系统「打开方式」直达自签、底部拟态玻璃导航栏、小艺官方图标排错入口及沉浸式深浅色状态栏；
  - 桌面端支持无调试直连时自动降级局域网同步推送、扫码重连免重复配对，以及纯 Rust HTTP 更新检测（不再依赖系统 `curl`）；
  - 统一双端版本比较内核并解耦「刷新软件源」与「检查应用更新」（源配置独立刷新且离线保留历史），局域网 6 位码配对全面改为 App → PC 单向轮询，修复 macOS 本地网络权限绑定、USB/无线设备列表即时刷新及预发布标签安装包校验兼容；
  - 桌面端新增 `.hap` 系统文件关联（macOS / Windows / Linux 均支持通过系统「打开方式 → ArkDock」冷/热启动直达本地自签并自动解析安装包）；
  - 桌面端补齐 DevEco Studio 真实账号与证书一键复用（跨 macOS Keychain、Linux Secret Service 与 Windows KeePass `c.kdbx` 自动提取并校验 `jwtToken`，无需单独再走浏览器 OAuth）；
  - 重写 `README.md` 核心功能说明并将项目许可证切换为 `MIT + NO CLAUDE License (MITNC-1.0)`。
