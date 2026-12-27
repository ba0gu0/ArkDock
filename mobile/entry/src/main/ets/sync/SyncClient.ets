import { bundleManager } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LanPairCrypto } from './LanPairCrypto';

const LOG_DOMAIN = 0x0A3D;
const LOG_TAG = 'ArkDockSyncClient';

export interface SyncRepoItem {
  id: string;
  name: string;
  url: string;
  repoType?: string;
}

export interface SyncManagedAppItem {
  bundleName: string;
  appName?: string;
  displayName?: string;
  version?: string;
  versionName?: string;
  originalBundleName?: string;
  coexist?: boolean;
  expireAt?: number;
  daysLeft?: number;
  renewTrack?: string;
}

export interface SyncStoreAppItem {
  id: string;
  repoId?: string;
  name: string;
  bundleName: string;
  version?: string;
  sizeLabel?: string;
  category?: string;
  description?: string;
  iconUrl?: string;
  highlights?: Array<string>;
  screenshots?: Array<string>;
  downloadUrl?: string;
  sourceType?: string;
}

export interface SyncPayload {
  taskId?: string;
  channel?: string;
  userName?: string;
  realName?: boolean;
  certSha256?: string;
  deviceUdid?: string;
  transport?: string;
  syncMode?: string;
  requireConfirm?: boolean;
  syncCredentials?: boolean;
  lanIp?: string;
  lanPort?: number;
  lanAckUrl?: string;
  lanPairKey?: string;
  p12Base64?: string;
  cerBase64?: string;
  p7bBase64?: string;
  keystorePwd?: string;
  keyAlias?: string;
  devecoSessionJson?: string;
  repos?: Array<SyncRepoItem>;
  storeApps?: Array<SyncStoreAppItem>;
  managedApps?: Array<SyncManagedAppItem>;
}

export interface SyncAck {
  taskId: string;
  status: 'confirmed' | 'rejected' | 'error';
  deviceUdid?: string;
  message?: string;
  syncedAt: number;
  userConfirmed: boolean;
}

export interface DesktopPeerInfo {
  lanIp: string;
  lanIps?: Array<string>;
  lanPort: number;
  service: string;
  schemaVersion: number;
  lastSeenAt: number;
}

export interface AckDeliveryResult {
  fileWritten: boolean;
  lanAckSent: boolean;
  error: string;
}

export function parseSyncJson(raw: string): SyncPayload | null {
  if (!raw || raw.trim().length === 0) {
    return null;
  }
  try {
    const data = JSON.parse(raw) as Record<string, Object>;
    const payload: SyncPayload = {
      taskId: data['taskId'] ? String(data['taskId']) : undefined,
      channel: data['channel'] ? String(data['channel']) : undefined,
      userName: data['userName'] ? String(data['userName']) : undefined,
      realName: data['realName'] !== undefined ? Boolean(data['realName']) : undefined,
      certSha256: data['certSha256'] ? String(data['certSha256']) : undefined,
      deviceUdid: data['deviceUdid'] ? String(data['deviceUdid']) : undefined,
      transport: data['transport'] ? String(data['transport']) : undefined,
      syncMode: data['syncMode'] ? String(data['syncMode']) : undefined,
      requireConfirm: data['requireConfirm'] !== undefined ? Boolean(data['requireConfirm']) : undefined,
      syncCredentials: data['syncCredentials'] !== undefined ? Boolean(data['syncCredentials']) : undefined,
      lanIp: data['lanIp'] ? String(data['lanIp']) : undefined,
      lanPort: data['lanPort'] !== undefined ? Number(data['lanPort']) : undefined,
      lanAckUrl: data['lanAckUrl'] ? String(data['lanAckUrl']) : undefined,
      lanPairKey: data['lanPairKey'] ? String(data['lanPairKey']) : undefined,
      p12Base64: data['p12Base64'] ? String(data['p12Base64']) : undefined,
      cerBase64: data['cerBase64'] ? String(data['cerBase64']) : undefined,
      p7bBase64: data['p7bBase64'] ? String(data['p7bBase64']) : undefined,
      keystorePwd: data['keystorePwd'] ? String(data['keystorePwd']) : undefined,
      keyAlias: data['keyAlias'] ? String(data['keyAlias']) : undefined,
      devecoSessionJson: data['devecoSessionJson'] ? String(data['devecoSessionJson']) : undefined
    };
    if (Array.isArray(data['repos'])) {
      payload.repos = data['repos'] as Array<SyncRepoItem>;
    }
    if (Array.isArray(data['storeApps'])) {
      payload.storeApps = data['storeApps'] as Array<SyncStoreAppItem>;
    }
    if (Array.isArray(data['managedApps'])) {
      payload.managedApps = data['managedApps'] as Array<SyncManagedAppItem>;
    }
    return payload;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'parseSyncJson failed: %{public}s', String(err));
    return null;
  }
}

export function readEnvelopeFile(reqPath: string): SyncPayload | null {
  if (!reqPath) {
    return null;
  }
  try {
    if (!fs.accessSync(reqPath)) {
      return null;
    }
    const raw = fs.readTextSync(reqPath);
    return parseSyncJson(raw);
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'readEnvelopeFile failed: %{public}s', String(err));
    return null;
  }
}

export function writeAckFileAtomic(ackPath: string, ack: SyncAck): boolean {
  if (!ackPath) {
    return false;
  }
  const tmpPath = `${ackPath}.tmp`;
  try {
    const file = fs.openSync(tmpPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, JSON.stringify(ack));
    } finally {
      fs.closeSync(file);
    }
    fs.renameSync(tmpPath, ackPath);
    return true;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'writeAckFileAtomic failed: %{public}s', String(err));
    try {
      const fallback = fs.openSync(ackPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(fallback.fd, JSON.stringify(ack));
      } finally {
        fs.closeSync(fallback);
      }
      return true;
    } catch (fallbackErr) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'writeAckFile fallback failed: %{public}s', String(fallbackErr));
      return false;
    }
  }
}

export async function postLanAck(lanAckUrl: string, ack: SyncAck): Promise<boolean> {
  if (!lanAckUrl || (!lanAckUrl.startsWith('http://') && !lanAckUrl.startsWith('https://'))) {
    return false;
  }
  const req = http.createHttp();
  try {
    const resp = await req.request(lanAckUrl, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify(ack),
      connectTimeout: 3000,
      readTimeout: 3000
    });
    return resp.responseCode >= 200 && resp.responseCode < 300;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'postLanAck failed: %{public}s', String(err));
    return false;
  } finally {
    req.destroy();
  }
}

export async function sendSyncAck(ackPath: string, lanAckUrl: string, ack: SyncAck): Promise<AckDeliveryResult> {
  const fileWritten = writeAckFileAtomic(ackPath, ack);
  let lanAckSent = false;
  if (lanAckUrl && lanAckUrl.length > 0) {
    lanAckSent = await postLanAck(lanAckUrl, ack);
  }
  const error = !fileWritten && !lanAckSent ? '本地 ACK 文件与局域网回调均写入失败' : '';
  return { fileWritten, lanAckSent, error };
}

export async function probeDesktopInfo(
  hostIp: string,
  port: number = 18996,
  timeoutMs: number = 2200
): Promise<DesktopPeerInfo | null> {
  const cleanIp = hostIp.trim();
  if (!cleanIp || port <= 0 || port > 65535) {
    return null;
  }
  const req = http.createHttp();
  try {
    const resp = await req.request(`http://${cleanIp}:${port}/api/info`, {
      method: http.RequestMethod.GET,
      connectTimeout: timeoutMs,
      readTimeout: timeoutMs,
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode >= 200 && resp.responseCode < 300) {
      const data = JSON.parse(String(resp.result ?? '{}')) as Record<string, Object>;
      return {
        lanIp: cleanIp,
        lanIps: Array.isArray(data['lanIps'])
          ? (data['lanIps'] as Array<Object>).map((v: Object) => String(v ?? '').trim()).filter((s: string) => s.length > 0)
          : [cleanIp],
        lanPort: data['lanPort'] ? Number(data['lanPort']) : port,
        service: data['service'] ? String(data['service']) : 'arkdock-desktop',
        schemaVersion: data['schemaVersion'] ? Number(data['schemaVersion']) : 3,
        lastSeenAt: Date.now()
      };
    }
    return null;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'probeDesktopInfo failed: %{public}s', String(err));
    return null;
  } finally {
    req.destroy();
  }
}

export async function probeFirstReachableDesktop(
  ips: Array<string>,
  port: number = 18996,
  onTryIp?: (ip: string, idx: number, total: number) => void
): Promise<DesktopPeerInfo | null> {
  const candidates: Array<string> = [];
  for (let i = 0; i < ips.length; i++) {
    const clean = (ips[i] || '').trim();
    if (clean.length > 0 && !candidates.includes(clean)) {
      candidates.push(clean);
    }
  }
  for (let i = 0; i < candidates.length; i++) {
    if (onTryIp) {
      onTryIp(candidates[i], i, candidates.length);
    }
    const info = await probeDesktopInfo(candidates[i], port, 1800);
    if (info) {
      info.lanIp = candidates[i];
      info.lanIps = candidates;
      return info;
    }
  }
  return null;
}

export interface SelfSignatureIdentity {
  versionName: string;
  versionCode: number;
  appIdentifier: string;
  fingerprint: string;
  appId: string;
}

export function getSelfSignatureIdentity(): SelfSignatureIdentity {
  try {
    const info = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_SIGNATURE_INFO
    );
    return {
      versionName: info.versionName || '2.0.0',
      versionCode: info.versionCode || 0,
      appIdentifier: info.signatureInfo?.appIdentifier || '',
      fingerprint: info.signatureInfo?.fingerprint || '',
      appId: info.signatureInfo?.appId || ''
    };
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'getSelfSignatureIdentity failed: %{public}s', String(err));
    return { versionName: '2.0.0', versionCode: 0, appIdentifier: '', fingerprint: '', appId: '' };
  }
}

export interface BeaconRegisterResult {
  ok: boolean;
  error: string;
  alreadyPaired: boolean;
  mutualVerified: boolean;
  pcIp: string;
  pcPort: number;
}

interface BeaconPayload {
  deviceUdid: string;
  model: string;
  port: number;
  appVersion: string;
  appVersionCode: number;
  source: string;
  qrToken?: string;
  hasLanPairKey?: boolean;
  pairProofHex?: string;
}

export async function registerPhoneBeacon(
  hostIp: string,
  port: number,
  deviceUdid: string,
  model: string,
  phoneListenPort: number = 18997,
  qrToken: string = '',
  lanPairKey: string = ''
): Promise<BeaconRegisterResult> {
  const cleanIp = hostIp.trim();
  const cleanUdid = deviceUdid.trim();
  if (!cleanIp || port <= 0 || port > 65535 || !cleanUdid) {
    return { ok: false, error: '无效的电脑地址或设备 UDID', alreadyPaired: false, mutualVerified: false, pcIp: '', pcPort: 0 };
  }
  const selfId = getSelfSignatureIdentity();
  const cleanToken = qrToken.trim();
  const cleanKey = lanPairKey.trim();
  let pairProofHex: string | undefined = undefined;
  if (cleanToken.length > 0 && cleanKey.length === 64) {
    try {
      pairProofHex = await LanPairCrypto.computeQrReconnectHmac(cleanKey, cleanUdid, cleanToken);
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'computeQrReconnectHmac failed: %{public}s', String(err));
    }
  }
  const req = http.createHttp();
  try {
    const payload: BeaconPayload = {
      deviceUdid: cleanUdid,
      model: model || 'HarmonyOS Device',
      port: phoneListenPort,
      appVersion: selfId.versionName,
      appVersionCode: selfId.versionCode,
      source: cleanToken.length > 0 ? 'qr' : 'lan',
      qrToken: cleanToken.length > 0 ? cleanToken : undefined,
      hasLanPairKey: cleanKey.length === 64,
      pairProofHex
    };
    const resp = await req.request(`http://${cleanIp}:${port}/api/beacon`, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify(payload),
      connectTimeout: 3000,
      readTimeout: 3000,
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode >= 200 && resp.responseCode < 300) {
      let alreadyPaired = false;
      let pcProofHex = '';
      let pcIp = cleanIp;
      let pcPort = port;
      try {
        const body = JSON.parse(String(resp.result ?? '{}')) as Record<string, Object>;
        alreadyPaired = Boolean(body['alreadyPaired']);
        pcProofHex = body['pcProofHex'] ? String(body['pcProofHex']).trim() : '';
        if (body['pcIp']) pcIp = String(body['pcIp']).trim() || cleanIp;
        if (body['pcPort']) pcPort = Number(body['pcPort']) || port;
      } catch (parseErr) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'parse beacon ok body failed: %{public}s', String(parseErr));
      }
      let mutualVerified = false;
      if (alreadyPaired && cleanToken.length > 0 && cleanKey.length === 64 && pcProofHex.length === 64) {
        try {
          const expectedPcProof = await LanPairCrypto.computeQrPcProofHmac(cleanKey, cleanUdid, cleanToken);
          mutualVerified = LanPairCrypto.constantTimeEqual(expectedPcProof, pcProofHex.toLowerCase());
        } catch (verifyErr) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'verify pcProofHex failed: %{public}s', String(verifyErr));
        }
      }
      return { ok: true, error: '', alreadyPaired, mutualVerified, pcIp, pcPort };
    }
    let errMsg = `HTTP ${resp.responseCode}`;
    try {
      const body = JSON.parse(String(resp.result ?? '{}')) as Record<string, Object>;
      if (body['error']) {
        errMsg = String(body['error']);
      }
    } catch (parseErr) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'parse beacon error body failed: %{public}s', String(parseErr));
    }
    return { ok: false, error: errMsg, alreadyPaired: false, mutualVerified: false, pcIp: '', pcPort: 0 };
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'registerPhoneBeacon failed: %{public}s', String(err));
    return { ok: false, error: String(err), alreadyPaired: false, mutualVerified: false, pcIp: '', pcPort: 0 };
  } finally {
    req.destroy();
  }
}
