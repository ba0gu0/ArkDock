import { common } from '@kit.AbilityKit';
import { unifiedDataChannel, uniformTypeDescriptor as utd } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { AppLogEntry } from '../model/UiModels';

export interface XiaoyiSceneInfo {
  tabIdx: number;
  badge: string;
  title: string;
  cardSubtitle: string;
  errorQuestion: string;
  guideQuestion: string;
  domainHint: string;
}

export interface MobileDiagnosticContext {
  activeTab?: number;
  appVersion: string;
  hdcdOnline: boolean;
  hdcdPort: string;
  fullDeviceUdid: string;
  lanPaired: boolean;
  pcOnline?: boolean;
  pcActiveLabel?: string;
  lastSyncSummary: string;
  repoCount: number;
  storeAppCount?: number;
  updatableCount?: number;
  storeNotice?: string;
  localHapSummary?: string;
  keepOriginalBundle?: boolean;
  loggedIn?: boolean;
  oauthSite?: string;
  debugCertCount?: number;
  selfUpdateLatest?: string;
  managedCount: number;
  historyCount: number;
  logs: Array<AppLogEntry>;
  extraError?: string;
}

export interface XiaoyiHandoffResult {
  ok: boolean;
  message: string;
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

export class DiagnosticReportService {
  static getSceneInfo(tabIdx: number): XiaoyiSceneInfo {
    if (tabIdx === 1) {
      return {
        tabIdx: 1,
        badge: '开源商店',
        title: '开源商店排错',
        cardSubtitle: '软件源刷新、更新检测与下载安装提问',
        errorQuestion: '我在鸿蒙应用「方舟坞 ArkDock」的开源商店里刷新或安装应用时出错了，请直接分析下面报错的原因并给出 2 到 4 步解决方法，不要反问如何处理这段文本：',
        guideQuestion: '我在用鸿蒙应用「方舟坞 ArkDock」的开源商店，请问软件源刷新、版本检测和下载安装异常应该怎么排查？请结合我下面的商店状态直接给出解决步骤，不要反问如何处理这段文本。',
        domainHint: '方舟坞商店支持自定义软件源、GitHub Release（含 rc/beta）与 update.json 检测更新，安装依赖本机无线调试。'
      };
    }
    if (tabIdx === 2) {
      return {
        tabIdx: 2,
        badge: '本地自签',
        title: '本地自签排错',
        cardSubtitle: '.hap 解析、共存改包与自签安装提问',
        errorQuestion: '我在鸿蒙应用「方舟坞 ArkDock」本地自签导入或安装 .hap 时报错了，请直接分析下面报错的原因并给出 2 到 4 步解决方法，不要反问如何处理这段文本：',
        guideQuestion: '我在用鸿蒙应用「方舟坞 ArkDock」的本地自签功能，请问导入 .hap 解析、与正式版冲突改等长共存包名以及自签安装要注意什么？请结合下面的状态直接回答，不要反问如何处理这段文本。',
        domainHint: '正式版与应用调试签名冲突时可用等长共存包名双开安装；部分受限 ACL 权限需裁剪或手工申请。'
      };
    }
    if (tabIdx === 3) {
      return {
        tabIdx: 3,
        badge: '我的账号',
        title: '账号与证书排错',
        cardSubtitle: '华为账号登录、证书槽位与更新提问',
        errorQuestion: '我在鸿蒙应用「方舟坞 ArkDock」我的账号与证书页面遇到了报错，请直接分析下面报错的原因并给出 2 到 4 步解决方法，不要反问如何处理这段文本：',
        guideQuestion: '我在用鸿蒙应用「方舟坞 ArkDock」的「我的」页面，请问华为开发者账号登录、云端 3 个调试证书槽位管理以及检查应用更新怎么操作和排错？请结合下面的状态直接回答，不要反问如何处理这段文本。',
        domainHint: '同华为账号最多 3 张云端调试证书，私钥保存在 HUKS 保险箱；满 3 槽无本地私钥时会自动替换最旧调试证书。'
      };
    }
    return {
      tabIdx: 0,
      badge: '首页概览',
      title: '调试与同步排错',
      cardSubtitle: '无线调试、电脑同步与续签提问',
      errorQuestion: '我在鸿蒙应用「方舟坞 ArkDock」首页操作无线调试或电脑同步时报错了，请直接分析下面报错的原因并给出 2 到 4 步解决方法，不要反问如何处理这段文本：',
      guideQuestion: '我在用鸿蒙应用「方舟坞 ArkDock」的首页，请问怎么快速连上本机无线调试、电脑扫码同步以及给到期应用续签？请结合我下面的设备状态直接给我操作步骤，不要反问如何处理这段文本。',
      domainHint: '本机无线调试需在开发者选项开启并在弹窗点「始终允许」；扫码配对走局域网同步（VPN 需放行内网网段）。'
    };
  }

  static buildReport(ctx: MobileDiagnosticContext): string {
    const tabIdx = ctx.activeTab ?? 0;
    const scene = DiagnosticReportService.getSceneInfo(tabIdx);
    const errLogs = ctx.logs.filter((l: AppLogEntry) => l.level === 'err' || l.level === 'warn').slice(0, 5);
    const recentLogs = ctx.logs.slice(0, 6);
    const hasExtraErr = Boolean(ctx.extraError && ctx.extraError.trim().length > 0);
    const hasError = hasExtraErr || errLogs.length > 0;

    const statusParts: Array<string> = [
      `版本 v${ctx.appVersion || '2.0.0'}`,
      `无线调试 ${ctx.hdcdOnline ? `在线(:${ctx.hdcdPort})` : `未连接(${ctx.hdcdPort})`}`
    ];
    if (ctx.fullDeviceUdid && ctx.fullDeviceUdid.trim().length > 0) {
      statusParts.push(`设备 ${shortenUdid(ctx.fullDeviceUdid)}`);
    }
    if (tabIdx === 1) {
      statusParts.push(`软件源 ${ctx.repoCount} 个`);
      statusParts.push(`应用 ${ctx.storeAppCount ?? 0} 款(可更新 ${ctx.updatableCount ?? 0})`);
      if (ctx.storeNotice && ctx.storeNotice.trim().length > 0) {
        statusParts.push(`商店提示：${sanitizeMobileDiagText(ctx.storeNotice.trim())}`);
      }
    } else if (tabIdx === 2) {
      statusParts.push(`本地包：${sanitizeMobileDiagText(ctx.localHapSummary || '未选择')}`);
      statusParts.push(`包名策略：${ctx.keepOriginalBundle === false ? '共存包名' : '保留原包名'}`);
    } else if (tabIdx === 3) {
      statusParts.push(`华为账号：${ctx.loggedIn ? '已登录' : '未登录'}(${ctx.oauthSite || 'CN'})`);
      statusParts.push(`调试证书 ${ctx.debugCertCount ?? 0}/3`);
      if (ctx.selfUpdateLatest) {
        statusParts.push(`最新远端版本 v${ctx.selfUpdateLatest}`);
      }
    } else {
      const pcStatus = ctx.pcOnline
        ? `电脑在线(${sanitizeMobileDiagText(ctx.pcActiveLabel || '已连')})`
        : (ctx.lanPaired ? '电脑已配对但离线' : '未连接电脑');
      statusParts.push(pcStatus);
      statusParts.push(`托管应用 ${ctx.managedCount} 款`);
    }

    const lines: Array<string> = [
      hasError ? scene.errorQuestion : scene.guideQuestion,
      '',
      `当前状态（${scene.badge}）：${statusParts.join('；')}`
    ];

    if (hasError) {
      lines.push('异常记录：');
      if (hasExtraErr && ctx.extraError) {
        lines.push(`- ${sanitizeMobileDiagText(ctx.extraError.trim())}`);
      }
      for (let i = 0; i < errLogs.length; i++) {
        const e = errLogs[i];
        lines.push(`- [${e.time}] ${sanitizeMobileDiagText(e.message)}`);
      }
    } else if (recentLogs.length > 0) {
      lines.push('最近操作记录：');
      for (let i = 0; i < recentLogs.length && i < 4; i++) {
        const l = recentLogs[i];
        lines.push(`- [${l.time}] ${sanitizeMobileDiagText(l.message)}`);
      }
    }

    lines.push(`应用背景：${scene.domainHint}`);
    return lines.join('\n');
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

  private static attachCrossAppShareProps(data: unifiedDataChannel.UnifiedData): void {
    try {
      const props = new unifiedDataChannel.UnifiedDataProperties();
      props.shareOptions = unifiedDataChannel.ShareOptions.CROSS_APP;
      data.properties = props;
    } catch {
      // 低版本或受限环境沿用默认共享属性
    }
  }

  static buildDragUnifiedData(report: string, sceneTitle: string): unifiedDataChannel.UnifiedData {
    const textRec = new unifiedDataChannel.PlainText();
    textRec.textContent = report;
    textRec.abstract = sceneTitle || '方舟坞排错提问';
    const data = new unifiedDataChannel.UnifiedData(textRec);
    DiagnosticReportService.attachCrossAppShareProps(data);
    return data;
  }

  static async shareToXiaoyiViaSystemShare(
    ctx: common.UIAbilityContext | undefined,
    report: string
  ): Promise<XiaoyiHandoffResult> {
    if (!ctx) {
      return { ok: false, message: '应用上下文未就绪' };
    }
    DiagnosticReportService.copyToClipboard(report);
    try {
      const shareData = new systemShare.SharedData({
        utd: utd.UniformDataType.PLAIN_TEXT,
        content: report,
        title: '向小艺提问 · 方舟坞排错'
      });
      const controller = new systemShare.ShareController(shareData);
      await controller.show(ctx, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
      return { ok: true, message: '已唤起系统分享，选择「小艺」即可直接提问（已同步复制一份）' };
    } catch (err) {
      return { ok: false, message: `唤起系统分享失败：${String(err)}（已同步复制到剪贴板）` };
    }
  }
}
