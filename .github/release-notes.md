桌面端已随包内置 `hdc`、`libusb` 与本次构建的 HarmonyOS `arm64-v8a` 未签名 HAP，开箱即用，无需本机安装 DevEco Studio 或 Java。

| 平台 | 架构 / 要求 | 下载文件 | 首次打开说明 |
| --- | --- | --- | --- |
| **macOS** | Apple Silicon (`arm64`) / Intel (`x86_64`)，macOS 11.0+ | `*_aarch64.dmg` / `*_x64.dmg` | 未做 Apple 公证，如提示已损坏请运行 `xattr -cr /Applications/ArkDock.app` |
| **Windows** | Windows 10 / 11 (`x64`) | `*_x64-setup.exe` | 未做 Authenticode 签名，SmartScreen 提示请点「更多信息 → 仍要运行」 |
| **Linux** | Ubuntu 24.04+ 等主流发行版 (`x64`) | `*_amd64.AppImage` / `*_amd64.deb` | AppImage 需 `chmod +x`；DEB 可用 `sudo apt install ./ArkDock_*_amd64.deb` |
| **HarmonyOS NEXT** | `arm64-v8a`（API 12+） | `arkdock-mobile-unsigned.hap` | 推荐直接通过桌面端一键签名推装 |

- 桌面自动更新包（`*.app.tar.gz`、`*_x64-setup.exe`、`*_amd64.AppImage`）均使用 ArkDock 更新密钥签名，所有产物可用 `SHA256SUMS` 校验。
- 候选版尚未完成真机全流程验收。
