import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { CoreBridge, HapMetaResult } from '../native/CoreBridge';
import { parseSyncJson, readEnvelopeFile, sendSyncAck, SyncPayload } from '../sync/SyncClient';
import { ArksyncImporter } from '../sync/ArksyncImporter';
import { ArkDockDb, DbLocalSignRecord } from '../storage/ArkDockDb';
import { HapPicker } from '../local/HapPicker';
import { DevEcoOAuthService } from '../provision/DevEcoOAuthService';
import { CertSlot, QueueItem, StoreApp } from '../model/UiModels';
import { HapDownloadProgress } from '../store/SourceUpdater';
import { CollisionCheckResult, prepareStoreHapForInstall } from './DeviceInstallService';

export interface OAuthLoginOutcome {
  ok: boolean;
  userName: string;
  realName: boolean;
  summary: string;
  toast: string;
}

export interface DownloadInspectOutcome {
  ok: boolean;
  localPath: string;
  meta: HapMetaResult | null;
  coexistBundle: string;
  toast: string;
}

export interface QueueExecuteOutcome {
  remaining: Array<QueueItem>;
  toast: string;
}

export interface EnvelopeSyncOutcome {
  ok: boolean;
  payload: SyncPayload | null;
  toast: string;
}

export interface ArksyncDecryptOutcome {
  ok: boolean;
  payload: SyncPayload | null;
  toast: string;
}

export interface InspectLocalOutcome {
  ok: boolean;
  meta: HapMetaResult | null;
  coexistBundle: string;
  toast: string;
}

export interface PickArksyncOutcome {
  ok: boolean;
  sandboxPath: string;
  toast: string;
}

export interface DeleteCertOutcome {
  ok: boolean;
  toast: string;
}

export function createNoCollisionResult(): CollisionCheckResult {
  const res: CollisionCheckResult = { conflict: false, provisionType: '', version: '' };
  return res;
}

export async function runHuaweiOAuthLogin(
  ctx: common.UIAbilityContext,
  oauth: DevEcoOAuthService,
  oauthSite: string,
  fallbackAccountName: string,
  onSummary: (msg: string) => void
): Promise<OAuthLoginOutcome> {
  const res = await oauth.startAndLoginInBrowser(ctx, oauthSite, 300, onSummary);
  if (res.ok && res.hasSession) {
    const userName = res.userName || fallbackAccountName;
    const realName = res.realName === '1' || res.realName.toLowerCase() === 'true';
    if (ArkDockDb.isReady()) {
      await ArkDockDb.setSetting('accountName', userName);
      await ArkDockDb.setSetting('realName', realName ? 'true' : 'false');
    }
    return {
      ok: true,
      userName,
      realName,
      summary: `端侧华为 OAuth 已登录 · ${userName}`,
      toast: `华为开发者 OAuth 登录成功 (${userName})`
    };
  }
  return {
    ok: false,
    userName: fallbackAccountName,
    realName: false,
    summary: '',
    toast: `OAuth 登录未完成: ${res.error || '已取消或超时'}`
  };
}

export async function runDownloadAndInspectStoreApp(
  app: StoreApp,
  filesDir: string,
  onStage?: (text: string) => void,
  onProgress?: (progress: HapDownloadProgress) => void
): Promise<DownloadInspectOutcome> {
  const empty: DownloadInspectOutcome = {
    ok: false, localPath: '', meta: null, coexistBundle: '', toast: '应用沙箱目录未就绪'
  };
  if (!filesDir) return empty;
  const result = await prepareStoreHapForInstall(app, filesDir, onStage ?? (() => {}), false, onProgress);
  if (!result.ok || !result.meta) {
    empty.toast = result.error;
    return empty;
  }
  return {
    ok: true,
    localPath: result.localPath,
    meta: result.meta,
    coexistBundle: result.meta.suggestedCoexistBundle,
    toast: `已下载 ${(result.downloadedBytes / (1024 * 1024)).toFixed(1)} MB 并解析 ${result.bundleName}`
  };
}

export async function runExecuteQueueAll(
  queue: Array<QueueItem>,
  signAndInstall: (hapPath: string, bundleName: string, isSelf: boolean) => Promise<boolean>,
  onStage: (text: string) => void
): Promise<QueueExecuteOutcome> {
  const ordered: QueueItem[] = [
    ...queue.filter((q: QueueItem) => !q.isSelf),
    ...queue.filter((q: QueueItem) => q.isSelf)
  ];
  let installedCount = 0;
  let skippedNoHap = 0;
  const remaining: QueueItem[] = [];
  for (let i = 0; i < ordered.length; i++) {
    const q = ordered[i];
    if (!q.hapPath || q.hapPath.trim().length === 0) {
      skippedNoHap += 1;
      remaining.push(q);
      continue;
    }
    onStage(`[${i + 1}/${ordered.length}] 正在重签并安装 ${q.name}…`);
    if (await signAndInstall(q.hapPath, q.bundleName, q.isSelf)) {
      installedCount += 1;
    } else {
      remaining.push(q);
    }
  }
  let toast = '';
  if (installedCount > 0 && remaining.length === 0) {
    toast = `队列执行完成：已免电脑重签安装 ${installedCount} 项`;
  } else if (installedCount > 0 && skippedNoHap > 0) {
    toast = `已安装 ${installedCount} 项，另有 ${skippedNoHap} 项缺少本地 .hap 包待下载`;
  } else if (installedCount === 0 && skippedNoHap > 0) {
    toast = `队列中 ${skippedNoHap} 项尚未下载本地 .hap，请先在商店或本地自签中导入安装包`;
  }
  return { remaining, toast };
}

export async function runProcessEnvelopeSync(
  taskId: string,
  reqPath: string,
  ackPath: string,
  lanAckUrl: string,
  boundDeviceUdid: string,
  userConfirmed: boolean,
  persistFn: (payload: SyncPayload | null) => Promise<number>
): Promise<void> {
  const lanEnvelopeJson = AppStorage.get<string>('pendingLanEnvelopeJson') ?? '';
  const payload = lanEnvelopeJson.length > 0 ? parseSyncJson(lanEnvelopeJson) : readEnvelopeFile(reqPath);
  await persistFn(payload);
  await sendSyncAck(ackPath, lanAckUrl || payload?.lanAckUrl || '', {
    taskId,
    status: 'confirmed',
    deviceUdid: payload?.deviceUdid ?? boundDeviceUdid,
    message: userConfirmed ? '手机端用户已确认配对并写入 HUKS' : '手机端 App 已自动完成双向同步',
    syncedAt: Math.floor(Date.now() / 1000),
    userConfirmed
  });
  AppStorage.setOrCreate('pendingLanEnvelopeJson', '');
}

export async function runRejectEnvelopeSync(
  taskId: string,
  ackPath: string,
  lanAckUrl: string,
  boundDeviceUdid: string
): Promise<void> {
  await sendSyncAck(ackPath, lanAckUrl, {
    taskId,
    status: 'rejected',
    deviceUdid: boundDeviceUdid,
    message: '手机端用户已拒绝本次同步请求',
    syncedAt: Math.floor(Date.now() / 1000),
    userConfirmed: false
  });
}

export function runInspectLocalPath(localHapPath: string, keepOriginalBundle: boolean): InspectLocalOutcome {
  if (!localHapPath.trim()) {
    return { ok: false, meta: null, coexistBundle: '', toast: '请先选择 .hap 或填写沙箱路径' };
  }
  const meta = CoreBridge.inspectHap(localHapPath.trim());
  if (meta.ok) {
    return {
      ok: true,
      meta,
      coexistBundle: keepOriginalBundle ? meta.bundleName : meta.suggestedCoexistBundle,
      toast: `解析成功: ${meta.bundleName} v${meta.versionName}`
    };
  }
  return { ok: false, meta, coexistBundle: '', toast: meta.error || '未读取到实体 HAP' };
}

export function runLoadHistoryRecord(rec: DbLocalSignRecord): InspectLocalOutcome {
  let exists = false;
  try {
    exists = Boolean(rec.hapPath) && fs.accessSync(rec.hapPath);
  } catch {
    exists = false;
  }
  if (!exists) {
    return { ok: false, meta: null, coexistBundle: '', toast: '历史安装包文件已不在沙箱中（可能已清理缓存）' };
  }
  const meta = CoreBridge.inspectHap(rec.hapPath);
  return {
    ok: true,
    meta,
    coexistBundle: rec.signedBundleName || (meta.ok ? meta.bundleName : ''),
    toast: `已载入 ${rec.signedBundleName} 到编辑区`
  };
}

export async function runPickArksyncFile(
  ctx: common.UIAbilityContext | undefined,
  filesDir: string
): Promise<PickArksyncOutcome> {
  if (!ctx || !filesDir) {
    return { ok: false, sandboxPath: '', toast: '沙箱上下文未就绪' };
  }
  const picked = await HapPicker.pickArksyncToSandbox(ctx, filesDir);
  if (picked.ok) {
    return { ok: true, sandboxPath: picked.sandboxPath, toast: `已载入 ${picked.fileName} (${picked.fileSize} B)` };
  }
  return {
    ok: false,
    sandboxPath: '',
    toast: picked.error === '已取消选择' ? '' : `选择失败: ${picked.error}`
  };
}

export async function runDecryptArksync(arksyncPath: string, arksyncPin: string): Promise<ArksyncDecryptOutcome> {
  const res = await ArksyncImporter.decryptFileWithPin(arksyncPath.trim(), arksyncPin.trim());
  if (!res.ok || !res.payload) {
    return { ok: false, payload: null, toast: res.error || '解密失败' };
  }
  return { ok: true, payload: res.payload, toast: '' };
}

export async function runDeleteCloudCert(oauth: DevEcoOAuthService | null, target: CertSlot): Promise<DeleteCertOutcome> {
  if (!oauth || !target.id) {
    return { ok: false, toast: '' };
  }
  const del = await oauth.deleteCert(target.id);
  if (del.ok) {
    return { ok: true, toast: `已删除云端证书 ${target.name}` };
  }
  return { ok: false, toast: `删除失败: ${del.error}` };
}
