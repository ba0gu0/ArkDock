# Device illustrations / 设备型号图鉴

设备同步卡片、设备选择器和鸿蒙首页使用本目录的型号映射。当前收录 **181 个型号或可区分的版本**，含华为公布的 HarmonyOS 6/7 手机和平板、名单中的电脑和手表、新品及部分值得识别的旧机型。另有 8 张通用占位图。目录是**外观识别**，不表示能够升级 HarmonyOS、连接 HDC 或安装 ArkDock。

- [HarmonyOS 7 机型](https://consumer.huawei.com/cn/support/harmonyos/models-7/) 与 [HarmonyOS 6 机型](https://consumer.huawei.com/cn/support/harmonyos/models-6/) 确定该两份名单的覆盖范围。[华为手机](https://consumer.huawei.com/cn/phones/)、[平板](https://consumer.huawei.com/cn/tablets/)、[官网地图](https://consumer.huawei.com/cn/sitemap/) 补充栏目与新品。
- 硬件型号代码参考[卫星通信机型表](https://consumer.huawei.com/cn/support/content/zh-cn16102077/)、[天际通机型表](https://consumer.huawei.com/cn/support/content/zh-cn00447891/)和[手眼同行机型表](https://consumer.huawei.com/cn/support/content/zh-cn16048049/)。支持多个地区代码的型号会在有资料时列出相应代码；未凭系列三字母代号或裁掉后缀猜测型号。
- [Pura X View 规格](https://consumer.huawei.com/cn/phones/pura-x-view/specs/)确认为无铰链宽屏直板，[官图](https://consumer.huawei.com/cn/phones/pura-x-view/)确认横向相机岛和镜头、传感器、闪光灯的相对位置。[Pura X](https://consumer.huawei.com/cn/phones/pura-x/specs/)为阔幅翻折机，[Pura X Max](https://consumer.huawei.com/cn/phones/pura-x-max/specs/)为书式折叠，分别绘制。不同存储容量、颜色或营销包不自动视为新的独立硬件。
- [华为官网知识产权说明](https://consumer.huawei.com/cn/legal/intellectual-property/)：项目**不打包、不热链华为商品照片**。全部 SVG 为 ArkDock 原创示意图，不表示官方授权或实机颜色，镜头和屏幕细节采取风格化绘制。

## 匹配规则

使用完整、经标准化的营销名或经核实的完整硬件代码，无前缀命中。先用明确的营销名；多款共用的代码不参与精确映射（例如 Pura 80 Pro+ 和 Ultra 共享 `LMR-AL10`）。确切型号拿不准时，仅显示适用的品类图或中性占位图，不改变报告的设备身份。不把地区／典藏后缀截断，除非资料表明只是同一产品的名称格式差异。

连接卡片会显示小图，宽屏单卡显示大图；目标设备下拉和鸿蒙首页使用同一图库。全部资源随应用发布，无零售图片依赖或运行时下载。

## 维护

编辑 `catalog.json`，只录入可查的公开产品名及硬件代码，保留 `+`、尺寸、年份、区域码及具体版本。给每个型号独立的稳定 ID；改图时编辑 `scripts/device_illustration.mjs`。生成器可在任何装了 Node 的环境执行，不要求华为设备：

```sh
node scripts/generate_device_art.mjs
node scripts/generate_device_art.mjs --check
(cd desktop && bun test tests/deviceArt.test.ts && bun run build)
cargo test --offline --manifest-path desktop/src-tauri/Cargo.toml --lib huawei_device_name_tests
```

生成桌面 `desktop/public/device-art/*.svg`、鸿蒙 `mobile/entry/src/main/resources/base/media/device_art_*.svg`、三端精确映射。不应手改生成文件。若删除某型号，生成器会列出已废弃文件，由维护者审核并清理。
