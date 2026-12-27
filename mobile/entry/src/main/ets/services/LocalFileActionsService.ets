import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { CoreBridge, HapMetaResult } from '../native/CoreBridge';
import { SyncPayload } from '../sync/SyncClient';
import { ArkDockDb, DbLocalSignRecord } from '../storage/ArkDockDb';
import { SourceUpdater } from '../store/SourceUpdater';
import { HapPicker } from '../local/HapPicker';
import { discoverHdcPort } from '../hdc/HdcDiscovery';

export interface HydratedSettings {
  themePref: string;
  keepOriginalBundle: boolean;
  useInstallCache: boolean;
  oauthSite: string;
  accountName: string;
  certSha256: string;
  realName: string;
  boundDeviceUdid: string;
  hdcdPort: string;
  lanPairKey: string;
}

export interface LocalHapPickOutcome {
  ok: boolean;
  cancelled: boolean;
  sandboxPath: string;
  meta: HapMetaResult | null;
  suggestedBundle: string;
  toastMessage: string;
}

export interface CoexistRewriteOutcome {
  ok: boolean;
  outPath: string;
  history: Array<DbLocalSignRecord>;
  toastMessage: string;
}

export interface HdcdDiscoverOutcome {
  found: boolean;
  port: number;
  hint: string;
}

export interface LocalJsonImportOutcome {
  ok: boolean;
  cancelled: boolean;
  toastMessage: string;
}

export async function loadHydratedSettings(): Promise<HydratedSettings> {
  return {
    themePref: (await ArkDockDb.getSetting('themePref', 'system')) || 'system',
    keepOriginalBundle: (await ArkDockDb.getSetting('keepOriginalBundle', 'true')) !== 'false',
    useInstallCache: (await ArkDockDb.getSetting('useInstallCache', 'true')) !== 'false',
    oauthSite: await ArkDockDb.getSetting('oauthSite', 'CN'),
    accountName: await ArkDockDb.getSetting('accountName', ''),
    certSha256: await ArkDockDb.getSetting('certSha256', ''),
    realName: await ArkDockDb.getSetting('realName', ''),
    boundDeviceUdid: await ArkDockDb.getSetting('boundDeviceUdid', ''),
    hdcdPort: await ArkDockDb.getSetting('hdcdPort', ''),
    lanPairKey: await ArkDockDb.getSetting('lanPairKey', '')
  };
}

export async function exportP12Backup(ctx: common.UIAbilityContext, filesDir: string): Promise<string> {
  const p12Path = `${filesDir}/creds/deveco_autosign/arkdock_debug.p12`;
  const res = await HapPicker.exportFileWithPicker(ctx, p12Path, 'arkdock_debug_backup.p12');
  if (res.ok) {
    return `已备份导出 .p12 私钥 (${res.fileSize} B)`;
  }
  return res.error === '已取消导出' ? '' : `导出失败: ${res.error}`;
}

export async function importLocalJsonRepoFile(
  ctx: common.UIAbilityContext,
  filesDir: string
): Promise<LocalJsonImportOutcome> {
  const picked = await HapPicker.pickJsonToSandbox(ctx, filesDir);
  if (!picked.ok) {
    return {
      ok: false,
      cancelled: picked.error === '已取消选择',
      toastMessage: picked.error === '已取消选择' ? '' : `选择 JSON 失败: ${picked.error}`
    };
  }
  const repoId = `local-json-${Date.now()}`;
  const parsed = SourceUpdater.parseLocalJsonFile(repoId, picked.sandboxPath, picked.fileName.replace(/\.json$/i, ''));
  if (!parsed.ok) {
    return { ok: false, cancelled: false, toastMessage: `解析 JSON 源失败: ${parsed.error}` };
  }
  await ArkDockDb.upsertRepo({
    id: repoId,
    name: parsed.repoName || picked.fileName,
    url: `file://${picked.sandboxPath}`,
    repoType: 'local_json',
    appCount: parsed.apps.length,
    enabled: true,
    lastSyncedAt: Date.now()
  });
  if (parsed.apps.length > 0 && !await ArkDockDb.replaceRepoApps(repoId, parsed.apps)) {
    return { ok: false, cancelled: false, toastMessage: '软件源目录保存失败，请刷新重试' };
  }
  return {
    ok: true,
    cancelled: false,
    toastMessage: `已导入本地 JSON 软件源「${parsed.repoName}」（${parsed.apps.length} 个应用）`
  };
}

export async function pickAndInspectLocalHap(
  ctx: common.UIAbilityContext,
  filesDir: string,
  keepOriginalBundle: boolean
): Promise<LocalHapPickOutcome> {
  const picked = await HapPicker.pickHapToSandbox(ctx, filesDir);
  if (!picked.ok) {
    return {
      ok: false,
      cancelled: picked.error === '已取消选择',
      sandboxPath: '',
      meta: null,
      suggestedBundle: '',
      toastMessage: picked.error === '已取消选择' ? '' : `选包失败: ${picked.error}`
    };
  }
  const meta = CoreBridge.inspectHap(picked.sandboxPath);
  return {
    ok: true,
    cancelled: false,
    sandboxPath: picked.sandboxPath,
    meta,
    suggestedBundle: meta.ok ? (keepOriginalBundle ? meta.bundleName : meta.suggestedCoexistBundle) : '',
    toastMessage: meta.ok
      ? `已解析 ${meta.bundleName} v${meta.versionName} (${meta.aclRiskLevel})`
      : `选包成功但解析失败: ${meta.error}`
  };
}

export async function rewriteAndRecordCoexistHap(
  localHapPath: string,
  targetBn: string,
  filesDir: string,
  meta: HapMetaResult
): Promise<CoexistRewriteOutcome> {
  const outPath = `${filesDir}/rewritten_${targetBn}.hap`;
  const rw = CoreBridge.rewriteHapBundle(localHapPath, outPath, targetBn);
  if (!rw.ok) {
    return { ok: false, outPath: '', history: [], toastMessage: `改包失败: ${rw.error}` };
  }
  await ArkDockDb.addLocalSignHistory({
    id: 0,
    hapPath: outPath,
    appName: targetBn,
    originalBundleName: rw.oldBundleName,
    signedBundleName: rw.newBundleName,
    version: meta.versionName,
    aclRiskLevel: meta.aclRiskLevel,
    autoAclJson: JSON.stringify(meta.autoAclPermissions),
    abcPatchedHits: rw.abcPatchedHits,
    signedAt: Date.now(),
    status: rw.unpatchedBinaryHits.length > 0 ? '已改包(含二进制提示)' : '已同长改包'
  });
  const history = await ArkDockDb.listLocalSignHistory(30);
  return {
    ok: true,
    outPath,
    history,
    toastMessage: `改包完成: .abc 修补 ${rw.abcPatchedHits} 处，配置修补 ${rw.textPatchedHits} 处`
  };
}

export async function autoDiscoverHdcdPort(
  ctx: common.UIAbilityContext | undefined,
  onHint: (hint: string) => void
): Promise<HdcdDiscoverOutcome> {
  if (ctx) {
    onHint('正在通过 UDP 8710 + mDNS + 回环端口发现 hdcd…');
    const rep = await discoverHdcPort(ctx, 1800, (msg: string) => {
      const lines = msg.split('\n');
      const last = lines[lines.length - 1];
      if (last) {
        onHint(last);
      }
    });
    if (rep.found && rep.port > 0) {
      if (ArkDockDb.isReady()) {
        await ArkDockDb.setSetting('hdcdPort', String(rep.port));
      }
      return {
        found: true,
        port: rep.port,
        hint: `已发现端口 ${rep.port} (${rep.source})，正在 RSA 握手读取 UDID…`
      };
    }
  }
  const res = CoreBridge.scanLoopbackHdc(30000, 49999);
  if (res.found) {
    if (ArkDockDb.isReady()) {
      await ArkDockDb.setSetting('hdcdPort', String(res.port));
    }
    return {
      found: true,
      port: res.port,
      hint: `已探测到 OHOS HDC 端口 ${res.port}（耗时 ${res.elapsedMs}ms）`
    };
  }
  return {
    found: false,
    port: 0,
    hint: `未扫描到在线 hdcd（耗时 ${res.elapsedMs}ms），请先在系统设置开启无线调试`
  };
}

function safeFileExists(path: string): boolean {
  if (!path) {
    return false;
  }
  try {
    return fs.accessSync(path);
  } catch {
    return false;
  }
}

export function resolveCachedHapPathForBundle(
  bundleName: string,
  filesDir: string,
  localSignHistory: Array<DbLocalSignRecord>
): string {
  if (filesDir) {
    const cachedStoreHap = `${filesDir}/store_${bundleName.replace(/[^a-zA-Z0-9._-]/g, '_')}.hap`;
    if (safeFileExists(cachedStoreHap)) {
      return cachedStoreHap;
    }
  }
  const hist = localSignHistory.find((r: DbLocalSignRecord) => r.signedBundleName === bundleName && safeFileExists(r.hapPath));
  return hist ? hist.hapPath : '';
}

export function formatSyncSummary(payload: SyncPayload, boundDeviceUdid: string): string {
  const transDesc = payload.transport === 'lan_wifi'
    ? '局域网 Wi-Fi'
    : payload.transport === 'wireless'
      ? '无线调试'
      : '有线 USB';
  const modeDesc = payload.syncMode === 'first_bootstrap' ? '首次配对' : '双向同步';
  return `${transDesc} · ${modeDesc}${boundDeviceUdid ? ` · UDID ${boundDeviceUdid}` : ''}`;
}
