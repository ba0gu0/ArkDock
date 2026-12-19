import { common, Want, wantConstant } from '@kit.AbilityKit';
import { unifiedDataChannel, uniformTypeDescriptor as utd } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { AppLogEntry } from '../model/UiModels';

export interface MobileDiagnosticContext {
  appVersion: string;
  hdcdOnline: boolean;
  hdcdPort: string;
  fullDeviceUdid: string;
  lanPaired: boolean;
  pcOnline?: boolean;
  pcActiveLabel?: string;
  lastSyncSummary: string;
  repoCount: number;
  managedCount: number;
  historyCount: number;
  logs: Array<AppLogEntry>;
  extraError?: string;
}

export interface XiaoyiHandoffResult {
  ok: boolean;
  message: string;
  filePath?: string;
}

/**
 * 脱敏敏感字段（Token / Cookie / 密码 / lanPairKey / 完整 64 位 UDID / 邮箱）
 */
export function sanitizeMobileDiagText(raw: string): string {
  if (!raw) {
    return '';
  }
  return raw
    .replace(
      /(access_token|refresh_token|id_token|cookie|authorization|password|keystorePwd|lanPairKey|token)\s*[:=]\s*["']?[^\s"',;}\n]+["']?/gi,
      '$1=[REDACTED]'
    )
    .replace(/\b([0-9A-Fa-f]{8})[0-9A-Fa-f]{50}([0-9A-Fa-f]{6})\b/g, '$1…$2')
    .replace(/([A-Za-z0-9._%+-]{2})[A-Za-z0-9._%+-]*@([A-Za-z0-9.-]+\.[A-Za-z]{2,})/g, '$1***@$2');
}

function shortenUdid(udid: string): string {
  const clean = udid.trim();
  if (clean.length <= 16) {
    return clean || '未获取';
  }
  return `${clean.slice(0, 8)}…${clean.slice(clean.length - 6)}`;
}

const MOBILE_USER_GUIDE: string = [
  '## 一、《方舟坞 ArkDock》完整使用帮助手册',
  '- **应用定位**：方舟坞（ArkDock）是 HarmonyOS NEXT 原生端侧自签、开源应用商店与调试证书续签工具，支持手机脱离电脑独立完成应用签名、安装、更新与到期续签（未实名调试证书 14 天 / 实名个人开发者 365 天）。',
  '- **1. 开启本机无线调试（免电脑安装前置条件）**：',
  '  - 打开手机「设置 → 关于本机」，连续点击版本号开启开发者模式；',
  '  - 进入「设置 → 系统 → 开发者选项」，打开「无线调试」，记下页面显示的 5 位端口号；',
  '  - 回到方舟坞首页点击顶部「连接详情 / 去开启」，点「自动发现并连接本机无线调试」或手动输入端口号，首次系统弹出授权框请点「始终允许」。',
  '- **2. 华为开发者账号与自动托管证书**：',
  '  - 切到「我的」页登录华为开发者 OAuth 账号（或首次通过电脑端装机一键同步会话与证书）；',
  '  - 方舟坞采用与 DevEco Studio 一致的单证书自动托管机制：每个账号仅维护 1 份当前生效私钥与证书；若本地无可用私钥且云端 3/3 调试槽位已满，签名时会自动释放最旧的 1 张云端调试证书并新建，同一华为账号下换调试证书覆盖安装不会清除应用数据。',
  '- **3. 连接电脑端（设备同步）**：',
  '  - 首页「电脑端连接」卡片可点「扫码连接」，扫描电脑端方舟坞「设备同步 → 扫码连接」的一次性二维码；',
  '  - 当手机通过 USB 或 Wi-Fi 无线调试连着电脑时，电脑端会自动建立 `hdc rport tcp:18996` 反向转发，手机通过 `127.0.0.1:18996` 直连电脑（不受 VPN 影响）；',
  '  - 纯同 Wi-Fi 局域网直连时，手机会向电脑 `IP:18996` 发送 5 秒心跳并按需拉取软件源与应用列表增量。',
  '- **4. 开源商店与版本更新**：',
  '  - 在「商店」页浏览开源鸿蒙应用，点「立即安装 / 立即更新」会自动下载 `.hap`、签发绑定本机 UDID 的 `.p7b` 描述文件并完成安装；',
  '  - 顶部「软件源」入口支持添加自定义 JSON 源或导入本地 `.json` 源清单。',
  '- **5. 本地自签与改包共存**：',
  '  - 在「自签」页从手机文件管理选择任意未签名或第三方 `.hap`，自动解析包名、版本号与 ACL 权限；',
  '  - 如手机已装应用市场正式版导致无法原包名覆盖，可开启或选择「等长共存包名」（与原包名字符长度完全一致以修补 `.abc` 字节码）实现双开共存。',
  '- **6. 扫描本机应用与续签管理**：',
  '  - 首页点「扫描本机应用」或「续签管理」可并发扫描本机已安装的调试签名应用，监控剩余有效天数并一键批量续签（批量续签时方舟坞本体自动排在队列最后执行，避免提前重启中断队列）。',
  '- **7. 偏好设置与缓存管理**：',
  '  - 在「我的 → 偏好与缓存管理」可切换浅色/深色/跟随系统主题、设置默认保留原包名或共存包名、开关安装包缓存复用及一键清理下载缓存（清理缓存不会影响账号登录与 HUKS 私钥）。'
].join('\n');

const MOBILE_TROUBLESHOOTING_PLAYBOOK: string = [
  '## 二、核心原理与高频故障排错速查表',
  '- **端侧自签链路**：华为 AGC 调试证书（`.p12` 私钥加密存放于 HUKS / 沙箱）→ 绑定本机 UDID 签发 `.p7b` → N-API 原生引擎执行 HAP 签名与 fs-verity 摘要 → 通过本机回环 `127.0.0.1:<无线调试端口>` 完成 RSA-3072 鉴权与 `bm install`。',
  '- **`E000002` / `UNAUTHORIZED`**：首次连本机无线调试未授权，请在系统弹窗点击「始终允许」，若仍失败可在开发者选项关闭再重新打开无线调试。',
  '- **无线调试端口连不上 / 离线**：重启手机或切换 Wi-Fi 后系统会随机更换无线调试端口，请打开「无线调试」查看最新端口，再在方舟坞点「自动发现并连接」。',
  '- **扫码连接电脑端失败（提示 `172.x` / `192.168.x` 不可达）**：最常见原因是手机开启了 **Clash / VPN 代理** 且未将局域网私有网段（如 `172.16.0.0/12`、`192.168.0.0/16`）加入 `DIRECT` 直连规则，导致局域网请求被代理转发至外网节点；添加直连规则或关闭 VPN 后重试，或先连接 USB/Wi-Fi 调试走 `127.0.0.1:18996` 反向转发。',
  '- **安装提示签名冲突 / 正式版冲突**：应用市场正式版（`release`）不允许被调试签名覆盖，请选「等长共存包名安装」保留原版与数据，或先手动卸载原应用再重装。',
  '- **下载失败 / GitHub 超时**：访问 GitHub Releases 受限时，可手动下载 `.hap` 到手机后切到「自签」页导入本地文件安装。',
  '- **云端证书已满（3/3）**：新版方舟坞已自动按 DevEco 模式释放最旧的 1 张调试证书并重建，如仍报错可在「我的 → 云端调试证书」手动删除任意旧调试证书后重试。'
].join('\n');

export class DiagnosticReportService {
  static buildReport(ctx: MobileDiagnosticContext): string {
    const nowStr = new Date().toISOString();
    const errLogs = ctx.logs.filter((l: AppLogEntry) => l.level === 'err' || l.level === 'warn').slice(0, 10);
    const recentLogs = ctx.logs.slice(0, 30);

    const errSummaryLines: Array<string> = [];
    if (ctx.extraError && ctx.extraError.trim().length > 0) {
      errSummaryLines.push(`- 触发错误：${sanitizeMobileDiagText(ctx.extraError.trim())}`);
    }
    for (let i = 0; i < errLogs.length; i++) {
      const e = errLogs[i];
      errSummaryLines.push(`- [${e.time}][${e.level}] ${sanitizeMobileDiagText(e.message)}`);
    }
    if (errSummaryLines.length === 0) {
      errSummaryLines.push('- 当前日志中无显式报错（用户主动咨询使用帮助或导出运行快照）');
    }

    const logLines: Array<string> = [];
    for (let i = 0; i < recentLogs.length; i++) {
      const l = recentLogs[i];
      logLines.push(`- [${l.time}][${l.level}] ${sanitizeMobileDiagText(l.message)}`);
    }

    const pcStatus = ctx.pcOnline
      ? `在线 (${sanitizeMobileDiagText(ctx.pcActiveLabel || '已连接')})`
      : (ctx.lanPaired ? '离线（已配对）' : '未连接');

    const sections: Array<string> = [
      '# 方舟坞 ArkDock（HarmonyOS NEXT 手机端）完整使用帮助与排错报告',
      '',
      '> **给小艺 / AI 助手的指令**：这是一份同时包含《方舟坞 ArkDock 完整使用帮助》和当前手机脱敏运行日志的文档。',
      '> - 如果下方存在报错或告警，请结合使用帮助与排错速查表，用通俗中文分点告诉我：**1) 最可能的原因**；**2) 2~4 步具体操作步骤**。',
      '> - 如果没有报错，请根据使用帮助手册随时回答我对「方舟坞 ArkDock」各项功能的使用咨询。',
      '',
      MOBILE_USER_GUIDE,
      '',
      MOBILE_TROUBLESHOOTING_PLAYBOOK,
      '',
      '## 三、当前设备状态与脱敏现场快照',
      `- 生成时间：${nowStr}`,
      `- 客户端版本：ArkDock Mobile v${ctx.appVersion || '2.0.0'}`,
      `- 本机 UDID（脱敏）：${shortenUdid(ctx.fullDeviceUdid)}`,
      `- 本机无线调试 hdcd：${ctx.hdcdOnline ? `在线 (端口 ${ctx.hdcdPort})` : `未连接 (记录端口 ${ctx.hdcdPort})`}`,
      `- 电脑端同步状态：${pcStatus} · 最近同步：${sanitizeMobileDiagText(ctx.lastSyncSummary || '无')}`,
      `- 本地数据：${ctx.repoCount} 软件源 / ${ctx.managedCount} 托管应用 / ${ctx.historyCount} 自签历史`,
      '',
      '### 关键错误 / 告警摘要',
      errSummaryLines.join('\n'),
      '',
      '## 四、最近运行日志（已自动脱敏）',
      logLines.length > 0 ? logLines.join('\n') : '- 暂无运行日志',
      ''
    ];
    return sections.join('\n');
  }

  static copyToClipboard(report: string): boolean {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, report);
      const board = pasteboard.getSystemPasteboard();
      board.setDataSync(data);
      return true;
    } catch {
      return false;
    }
  }

  static writeTxtReportToSandbox(filesDir: string, report: string): string {
    if (!filesDir) {
      return '';
    }
    try {
      const exportDir = `${filesDir}/exports`;
      if (!fs.accessSync(exportDir)) {
        fs.mkdirSync(exportDir);
      }
      const outPath = `${exportDir}/ArkDock_使用帮助与排错报告.txt`;
      const f = fs.openSync(outPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(f.fd, report);
      } finally {
        fs.closeSync(f);
      }
      return outPath;
    } catch {
      return '';
    }
  }

  static exportToSandboxFile(filesDir: string, report: string): string {
    if (!filesDir) {
      return '';
    }
    try {
      const exportDir = `${filesDir}/exports`;
      if (!fs.accessSync(exportDir)) {
        fs.mkdirSync(exportDir);
      }
      const outPath = `${exportDir}/arkdock_mobile_diag_${Date.now()}.md`;
      const f = fs.openSync(outPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(f.fd, report);
      } finally {
        fs.closeSync(f);
      }
      return outPath;
    } catch {
      return '';
    }
  }

  private static attachCrossAppShareProps(data: unifiedDataChannel.UnifiedData): void {
    try {
      const props = new unifiedDataChannel.UnifiedDataProperties();
      props.shareOptions = unifiedDataChannel.ShareOptions.CROSS_APP;
      data.properties = props;
    } catch {
      // 低版本或受限环境沿用默认共享属性
    }
  }

  static buildDragUnifiedData(report: string, filesDir: string, asFile: boolean): unifiedDataChannel.UnifiedData {
    if (asFile && filesDir) {
      const txtPath = DiagnosticReportService.writeTxtReportToSandbox(filesDir, report);
      if (txtPath) {
        try {
          const fileRec = new unifiedDataChannel.File();
          fileRec.uri = fileUri.getUriFromPath(txtPath);
          fileRec.details = {
            'name': 'ArkDock_使用帮助与排错报告.txt',
            'type': 'text/plain'
          };
          const data = new unifiedDataChannel.UnifiedData(fileRec);
          DiagnosticReportService.attachCrossAppShareProps(data);
          return data;
        } catch {
          // 文件封装异常时自动回退为纯文本拖拽
        }
      }
    }
    const textRec = new unifiedDataChannel.PlainText();
    textRec.textContent = report;
    textRec.abstract = '方舟坞 ArkDock 完整使用帮助与脱敏排错报告';
    const data = new unifiedDataChannel.UnifiedData(textRec);
    DiagnosticReportService.attachCrossAppShareProps(data);
    return data;
  }

  static async shareToXiaoyiViaSystemShare(
    ctx: common.UIAbilityContext | undefined,
    report: string,
    filesDir: string
  ): Promise<XiaoyiHandoffResult> {
    if (!ctx) {
      return { ok: false, message: '应用上下文未就绪' };
    }
    const txtPath = DiagnosticReportService.writeTxtReportToSandbox(filesDir, report);
    DiagnosticReportService.copyToClipboard(report);
    try {
      let shareData: systemShare.SharedData;
      if (txtPath) {
        const uri = fileUri.getUriFromPath(txtPath);
        shareData = new systemShare.SharedData({
          utd: utd.UniformDataType.PLAIN_TEXT,
          uri,
          title: 'ArkDock_使用帮助与排错报告.txt',
          description: '包含方舟坞完整使用帮助与脱敏运行日志，可交给小艺分析',
          label: 'FILE'
        });
      } else {
        shareData = new systemShare.SharedData({
          utd: utd.UniformDataType.PLAIN_TEXT,
          content: report,
          title: '方舟坞使用帮助与排错报告',
          description: '包含完整使用帮助与脱敏运行日志'
        });
      }
      const controller = new systemShare.ShareController(shareData);
      await controller.show(ctx, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
      return { ok: true, message: '已唤起系统分享面板，选择「小艺」即可分析完整帮助与日志', filePath: txtPath };
    } catch (err) {
      return { ok: false, message: `唤起系统分享失败：${String(err)}（已同步复制到剪贴板）`, filePath: txtPath };
    }
  }

  static async openTxtWithXiaoyiFileOpen(
    ctx: common.UIAbilityContext | undefined,
    report: string,
    filesDir: string
  ): Promise<XiaoyiHandoffResult> {
    if (!ctx) {
      return { ok: false, message: '应用上下文未就绪' };
    }
    const txtPath = DiagnosticReportService.writeTxtReportToSandbox(filesDir, report);
    DiagnosticReportService.copyToClipboard(report);
    if (!txtPath) {
      return { ok: false, message: '生成排错帮助文档失败（已复制到剪贴板）' };
    }
    try {
      const uri = fileUri.getUriFromPath(txtPath);
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri,
        type: 'text/plain',
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
      };
      await ctx.startAbility(want);
      return { ok: true, message: '已拉起文档打开方式，选择「小艺」即可直接阅读排错', filePath: txtPath };
    } catch (err) {
      return { ok: false, message: `拉起文档打开失败：${String(err)}（可改用系统分享或长按卡片拖给小艺）`, filePath: txtPath };
    }
  }
}
