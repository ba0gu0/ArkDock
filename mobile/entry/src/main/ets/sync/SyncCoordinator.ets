import { hilog } from '@kit.PerformanceAnalysisKit';
import { ArkDockDb } from '../storage/ArkDockDb';
import {
  AckDeliveryResult,
  parseSyncJson,
  readEnvelopeFile,
  sendSyncAck,
  SyncPayload
} from './SyncClient';

const LOG_DOMAIN = 0x0A3D;
const LOG_TAG = 'ArkDockSyncCoord';

export interface IncomingSyncEnvelope {
  seq: number;
  taskId: string;
  sourceChannel: string;
  rawJson: string;
  reqPath: string;
  ackPath: string;
  requireConfirm: boolean;
  lanAckUrl: string;
  b64Length: number;
  decodeError: string;
}

export interface SyncExecutionResult {
  ok: boolean;
  taskId: string;
  sealedCount: number;
  userName: string;
  channelLabel: string;
  ack: AckDeliveryResult;
  error: string;
}

export interface SyncPreviewInfo {
  taskId: string;
  channelLabel: string;
  userName: string;
  hasCreds: boolean;
  repoCount: number;
  storeAppCount: number;
  managedAppCount: number;
  decodeWarning: string;
}

async function waitForDbReady(maxWaitMs: number = 5000): Promise<boolean> {
  if (ArkDockDb.isReady()) {
    return true;
  }
  const start = Date.now();
  while (Date.now() - start < maxWaitMs) {
    await new Promise<void>((resolve) => {
      setTimeout(() => resolve(), 100);
    });
    if (ArkDockDb.isReady()) {
      return true;
    }
  }
  return ArkDockDb.isReady();
}

export function resolveEnvelopePayload(env: IncomingSyncEnvelope, filesDir: string): SyncPayload | null {
  if (env.rawJson && env.rawJson.trim().length > 0) {
    const parsed = parseSyncJson(env.rawJson);
    if (parsed) {
      return parsed;
    }
  }
  if (env.reqPath && env.reqPath.length > 0) {
    const fromReq = readEnvelopeFile(env.reqPath);
    if (fromReq) {
      return fromReq;
    }
  }
  if (filesDir) {
    const defaultReq = `${filesDir}/arkdock_sync_req.json`;
    if (defaultReq !== env.reqPath) {
      const fromDefault = readEnvelopeFile(defaultReq);
      if (fromDefault) {
        return fromDefault;
      }
    }
  }
  return null;
}

export function buildSyncPreview(env: IncomingSyncEnvelope, filesDir: string): SyncPreviewInfo {
  const payload = resolveEnvelopePayload(env, filesDir);
  const channelLabel = env.sourceChannel === 'lan_wifi' || payload?.channel === 'lan_wifi'
    ? '局域网 Wi-Fi 直连'
    : 'HDC 同步信封';
  const hasCreds = Boolean(
    payload &&
    payload.syncCredentials !== false &&
    (payload.p12Base64 || payload.cerBase64 || payload.p7bBase64 || payload.devecoSessionJson)
  );
  const decodeWarning = !payload
    ? (env.decodeError || `同步信封解析失败（b64Len=${env.b64Length}）`)
    : '';
  return {
    taskId: env.taskId,
    channelLabel,
    userName: hasCreds ? (payload?.userName || '华为开发者账号') : '',
    hasCreds,
    repoCount: payload?.repos ? payload.repos.length : 0,
    storeAppCount: payload?.storeApps ? payload.storeApps.length : 0,
    managedAppCount: payload?.managedApps ? payload.managedApps.length : 0,
    decodeWarning
  };
}

function resolveEffectiveAckPath(envAckPath: string, filesDir: string): string {
  const fallback = filesDir ? `${filesDir}/arkdock_sync_ack.json` : '';
  if (envAckPath && envAckPath.startsWith('/data/storage/el2/base/')) {
    return envAckPath;
  }
  return fallback || envAckPath;
}

export async function executeIncomingEnvelope(
  env: IncomingSyncEnvelope,
  filesDir: string,
  boundDeviceUdid: string,
  userConfirmed: boolean,
  persistFn: (payload: SyncPayload | null) => Promise<number>,
  onLog?: (msg: string) => void
): Promise<SyncExecutionResult> {
  const ackPath = resolveEffectiveAckPath(env.ackPath, filesDir);
  const log = (msg: string): void => {
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s', msg);
    if (onLog) {
      onLog(msg);
    }
  };

  log(`收到同步任务 ${env.taskId}（channel=${env.sourceChannel}，b64Len=${env.b64Length}，rawLen=${env.rawJson.length}）`);
  const dbReady = await waitForDbReady(5000);
  if (!dbReady) {
    log(`同步任务 ${env.taskId} 等待本地数据库就绪超时，继续尝试落盘与回包`);
  }

  const payload = resolveEnvelopePayload(env, filesDir);
  const ackUrl = env.lanAckUrl || payload?.lanAckUrl || '';
  if (!payload) {
    const errMsg = env.decodeError || `同步信封内容为空或 JSON 截断（b64Len=${env.b64Length}，rawLen=${env.rawJson.length}）`;
    log(`同步解析失败: ${errMsg}`);
    const ack = await sendSyncAck(ackPath, ackUrl, {
      taskId: env.taskId,
      status: 'error',
      deviceUdid: boundDeviceUdid,
      message: errMsg,
      syncedAt: Math.floor(Date.now() / 1000),
      userConfirmed
    });
    return {
      ok: false,
      taskId: env.taskId,
      sealedCount: 0,
      userName: '',
      channelLabel: env.sourceChannel,
      ack,
      error: errMsg
    };
  }

  try {
    const sealedCount = await persistFn(payload);
    const channelLabel = payload.channel === 'lan_wifi' ? '局域网 Wi-Fi' : 'HDC 同步信封';
    const ack = await sendSyncAck(ackPath, ackUrl, {
      taskId: env.taskId,
      status: 'confirmed',
      deviceUdid: payload.deviceUdid || boundDeviceUdid,
      message: userConfirmed
        ? `手机端用户已确认配对并写入 HUKS（封存 ${sealedCount} 项凭据）`
        : `手机端 App 已自动完成双向同步（封存 ${sealedCount} 项凭据）`,
      syncedAt: Math.floor(Date.now() / 1000),
      userConfirmed
    });
    log(`同步任务 ${env.taskId} 完成：sealed=${sealedCount}，ackFile=${ack.fileWritten}，lanAck=${ack.lanAckSent}`);
    return {
      ok: true,
      taskId: env.taskId,
      sealedCount,
      userName: payload.userName || '',
      channelLabel,
      ack,
      error: ''
    };
  } catch (err) {
    const errMsg = `手机端落盘异常: ${String(err)}`;
    log(errMsg);
    const ack = await sendSyncAck(ackPath, ackUrl, {
      taskId: env.taskId,
      status: 'error',
      deviceUdid: payload.deviceUdid || boundDeviceUdid,
      message: errMsg,
      syncedAt: Math.floor(Date.now() / 1000),
      userConfirmed
    });
    return {
      ok: false,
      taskId: env.taskId,
      sealedCount: 0,
      userName: payload.userName || '',
      channelLabel: env.sourceChannel,
      ack,
      error: errMsg
    };
  }
}

export async function rejectIncomingEnvelope(
  env: IncomingSyncEnvelope,
  filesDir: string,
  boundDeviceUdid: string
): Promise<AckDeliveryResult> {
  const ackPath = resolveEffectiveAckPath(env.ackPath, filesDir);
  const payload = resolveEnvelopePayload(env, filesDir);
  const ackUrl = env.lanAckUrl || payload?.lanAckUrl || '';
  return await sendSyncAck(ackPath, ackUrl, {
    taskId: env.taskId,
    status: 'rejected',
    deviceUdid: payload?.deviceUdid || boundDeviceUdid,
    message: '手机端用户已拒绝本次同步请求',
    syncedAt: Math.floor(Date.now() / 1000),
    userConfirmed: false
  });
}
