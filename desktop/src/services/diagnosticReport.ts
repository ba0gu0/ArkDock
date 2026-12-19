import { exportDiagnosticReport } from "../api";
import { state } from "../state";
import { showToast } from "../ui/widgets";

/**
 * 自动脱敏敏感凭据字段（Token / Cookie / 密码 / 私钥 / 完整 64 位 UDID / 邮箱）
 * 确保用户把诊断包发给 AI 助手或提交 GitHub Issue 时不会泄露个人隐私或密钥
 */
export function sanitizeDiagnosticText(raw: string): string {
  if (!raw) return "";
  return raw
    .replace(/(access_token|refresh_token|id_token|cookie|authorization|password|keystorePwd|lanPairKey|token)\s*[:=]\s*["']?[^\s"',;}\n]+["']?/gi, "$1=[REDACTED]")
    .replace(/\b([0-9A-Fa-f]{8})[0-9A-Fa-f]{50}([0-9A-Fa-f]{6})\b/g, "$1…$2")
    .replace(/([A-Za-z0-9._%+-]{2})[A-Za-z0-9._%+-]*@([A-Za-z0-9.-]+\.[A-Za-z]{2,})/g, "$1***@$2");
}

const ARKDOCK_AI_KNOWLEDGE_BASE = `## 一、项目说明与核心实现原理（供 AI 排错参考）
- **项目定位**：ArkDock（方舟坞）是开源的 HarmonyOS NEXT 应用自签、侧载、多通道同步与双轨调试证书续签套件（未实名 14 天 / 已实名 365 天），包含 C++17 核心引擎（\`arkdock-core-cli\`）、Tauri v2 桌面端（Rust + TypeScript）与 HarmonyOS NEXT 移动端（ArkTS + N-API）。
- **核心签名与装机原理**：
  1. 桌面端通过华为开发者 OAuth 登录 AppGallery Connect（AGC），申请或复用调试证书（\`.p12\` 私钥 + \`.cer\`，单个开发者账号云端调试证书上限为 **3 张**）。
  2. 为目标物理设备（按不可变硬件 UDID 识别）向 AGC 注册并签发调试 Profile（\`.p7b\`，未实名 14 天 / 已实名 365 天）。
  3. 调用随包内置的 \`arkdock-hapsigner\` 对 \`.hap\` 签名（支持保持原包名或自动改等长共存包名），再经内置 \`hdc\`（USB 或无线调试）安装至设备。
  4. 移动端可在手机本机通过 N-API 原生签名 + 无线调试 \`hdcd\`（RSA-3072-PSS-SHA512 鉴权）实现免电脑自签与到期续签。
- **双端同步与三层设备自动发现**：
  - 通道 A（HDC 有线/无线信封同步）、通道 C（同 Wi-Fi 局域网 ECDH + AES-256-GCM 扫码/PIN 配对同步）。
  - 桌面端采用 3 层设备发现：5s 轻量 \`hdc list targets\` 快扫（60s 元信息缓存）→ 12s 历史无线设备 250ms 纯 TCP 探针自动重连（失败指数退避，尊重手动断开）→ 25s 局域网 UDP 8710 + mDNS 发现（命中已信任 IP 换端口自动重连）。

## 二、常见错误与排错速查表
| 现象 / 关键词 | 常见根因 | 建议排查步骤 |
| :--- | :--- | :--- |
| \`E000002\` / \`UNAUTHORIZED\` | 手机端尚未同意无线调试授权弹窗 | 在手机屏幕弹窗点击「始终允许」，或关闭再重开「无线调试」重试 |
| 证书已满 \`3/3\` / 无法创建新证书 | AGC 调试证书配额已达 3 张上限且本地缺少配对 \`.p12\` | 前往「账号与证书」删除 1 张不再使用的旧云端证书，或导入/同步已有的 \`.p12\` 私钥 |
| \`Not match target\` / 连接超时 | 无线调试端口已随机变化、锁屏休眠断链或不在同一 Wi-Fi | 确认手机与电脑在同一局域网，核对「无线调试」最新 IP:端口，或切回窗口触发自动发现 |
| \`9568322\` / 签名校验失败 / 包名冲突 | 设备 UDID 不在 Profile 中、证书被吊销、或与商店正式版包名冲突 | 商店版冲突请改用「等长共存包名」安装或先手动卸载原版；证书异常请重新签发 Profile |
| 下载 \`.hap\` 失败 / GitHub 超时 | 网络访问 GitHub Releases 受限或附件不是有效 ZIP/HAP | 检查网络连接或代理配置，也可手动下载 \`.hap\` 后走「本地自签」导入 |
| macOS 提示「应用已损坏」 | 未经 Apple 公证的 ad-hoc 签名被 Gatekeeper 拦截 | 在终端执行 \`xattr -cr /Applications/ArkDock.app\` 后重新打开 |
| Windows 提示「已保护你的电脑」 | 安装程序未做 Authenticode 代码签名被 SmartScreen 拦截 | 点击「更多信息 → 仍要运行」；若 USB 未识别请装华为驱动或改用无线调试 |
| Linux AppImage 无法启动 / USB 无权限 | 缺少执行权限或缺少华为设备 \`udev\` 规则 | 执行 \`chmod +x ArkDock_*.AppImage\`；USB 调试权限不足可配置 \`udev\` 规则或改用无线调试 |`;

export function buildDesktopAiDiagnosticReport(extraError?: string): string {
  const nowIso = new Date().toISOString();
  const activeDev =
    state.devices.find((d) => d.udid === state.selectedUdid) ?? state.devices[0];
  const onlineSummary =
    state.devices.length === 0
      ? "- 当前无在线 HDC 设备"
      : state.devices
          .map(
            (d) =>
              `- ${d.model} (${d.apiVersion}) · 通道: ${d.transport} [${d.availableTransports.join("/")}] · UDID: ${d.shortUdid} · 手机端: ${d.arkdockVersion || (d.bootstrapped ? "已安装" : "未配对")}`
          )
          .join("\n");

  const errLines: string[] = [];
  if (extraError && extraError.trim()) {
    errLines.push(`- 触发报错：${sanitizeDiagnosticText(extraError.trim())}`);
  }
  if (state.installTask && state.installTask.status === "error") {
    errLines.push(
      `- 最近安装中断：${state.installTask.displayName} (${state.installTask.bundleName}) 阶段 ${state.installTask.stageIndex}/4 — ${sanitizeDiagnosticText(state.installTask.detail)}`
    );
  }
  if (state.syncPhase === "error") {
    errLines.push(`- 同步状态：error（${sanitizeDiagnosticText(state.syncPhaseMsg || state.taskTitle)}）`);
  }
  if (state.repoError) {
    errLines.push(`- 软件源错误：${sanitizeDiagnosticText(state.repoError)}`);
  }
  if (errLines.length === 0) {
    errLines.push("- 当前无未清除的阻塞报错（主动导出诊断快照）");
  }

  const recentLogs = state.bootstrapLogs
    .slice(0, 30)
    .map((line) => `- ${sanitizeDiagnosticText(line)}`)
    .join("\n");

  return [
    "# ArkDock 方舟坞（桌面端）AI 排错与诊断报告",
    "",
    "> **给 AI 助手的排错提示**：请结合下方「项目实现原理」「常见排错速查表」以及「本次脱敏报错现场与运行日志」，用通俗易懂的中文向我解释：**1) 最可能的错误原因**；**2) 按顺序给出 2~4 步具体可操作的解决办法**。不要猜测未出现在报告中的敏感凭据。",
    "",
    ARKDOCK_AI_KNOWLEDGE_BASE,
    "",
    "## 三、本次运行环境与脱敏现场快照",
    `- 生成时间：${nowIso}`,
    `- 客户端：ArkDock Desktop v2.0.0（当前页面：${state.tab}）`,
    `- 内置 hdc 状态：${state.hdcToolchain?.available ? (state.hdcToolchain.bundled ? "内置可用" : "外部可用") : "未就绪"}`,
    `- 账号与证书：${state.loggedIn ? `已登录（${sanitizeDiagnosticText(state.userName)}）` : "未登录"} · 本地 .p12：${state.hasP12 ? "已配对" : "未配对"} · 云端调试证书：${state.debugCertCount}/${state.maxDebugCerts}（总 ${state.certs.length}）`,
    `- 内网同步服务：${state.lanStatus?.running ? `运行中 (${state.lanStatus.lanIp}:${state.lanStatus.lanPort}，已发现 ${state.lanStatus.peers.length} 台手机)` : "未就绪"}`,
    `- 当前选中设备：${activeDev ? `${activeDev.model} (${activeDev.apiVersion}, ${activeDev.shortUdid})` : "无"} · 已记忆设备数：${state.knownDevices.length}`,
    "",
    "### 在线设备列表",
    onlineSummary,
    "",
    "### 本次报错摘要",
    errLines.join("\n"),
    "",
    "## 四、最近运行日志（已自动脱敏）",
    recentLogs || "- 暂无运行日志",
    "",
  ].join("\n");
}

async function writeClipboardText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // fallback below
  }
  try {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand("copy");
    document.body.removeChild(ta);
    return ok;
  } catch {
    return false;
  }
}

export async function copyDiagnosticForAi(extraError?: string): Promise<void> {
  const report = buildDesktopAiDiagnosticReport(extraError);
  const ok = await writeClipboardText(report);
  if (ok) {
    showToast("已复制脱敏诊断包（含原理与排错表），可直接粘贴给任意 AI 助手排错");
  } else {
    showToast("剪贴板写入失败，请改用「导出报告」生成 .md 文件");
  }
}

export async function exportDiagnosticMarkdown(extraError?: string): Promise<void> {
  try {
    const report = buildDesktopAiDiagnosticReport(extraError);
    const savedPath = await exportDiagnosticReport(report);
    showToast(`已导出脱敏诊断报告：${savedPath}`);
  } catch (e) {
    showToast(`导出诊断报告失败：${String(e)}`);
  }
}
