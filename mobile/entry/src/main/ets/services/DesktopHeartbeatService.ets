import { http } from '@kit.NetworkKit';
import { ArkDockDb } from '../storage/ArkDockDb';
import { LanPairCrypto } from '../sync/LanPairCrypto';
import { LanSyncServer } from '../sync/LanSyncServer';
import { DesktopPeerInfo, getSelfSignatureIdentity, parseSyncJson, postLanAck, SyncPayload } from '../sync/SyncClient';
import { IncomingSyncEnvelope } from '../sync/SyncCoordinator';
import { parsePendingHapNotice, PendingHapTransferNotice } from './LanHapPullService';
import {
  parsePendingPinConfirm,
  parsePendingPinPair,
  PendingPinConfirmNotice,
  PendingPinPairNotice
} from './LanPairPollService';

export interface DesktopHeartbeatOutcome {
  online: boolean;
  transport: string;
  activeLabel: string;
  activeHost: string;
  activePort: number;
  peers: Array<DesktopPeerInfo>;
  pcRev: string;
  syncNeeded: boolean;
  pendingTaskId: string;
  requireConfirm: boolean;
  pendingHap: PendingHapTransferNotice | null;
  pendingPinPair: PendingPinPairNotice | null;
  pendingPinConfirm: PendingPinConfirmNotice | null;
}

export interface PullSyncResult {
  ok: boolean;
  plainJson: string;
  taskId: string;
  pcRev: string;
  requireConfirm: boolean;
  error: string;
}

interface HeartbeatReply {
  ok: boolean;
  pcIp: string;
  pcPort: number;
  pcRev: string;
  paired: boolean;
  syncNeeded: boolean;
  pendingTaskId: string;
  requireConfirm: boolean;
  pendingHap: PendingHapTransferNotice | null;
  pendingPinPair: PendingPinPairNotice | null;
  pendingPinConfirm: PendingPinConfirmNotice | null;
}

interface CandidateEndpoint {
  ip: string;
  port: number;
  channel: string;
  timeoutMs: number;
}

const SETTING_LAST_DESKTOP_IP = 'lastDesktopIp';
const SETTING_LAST_DESKTOP_PORT = 'lastDesktopPort';
const SETTING_LAST_SYNCED_PC_REV = 'lastSyncedPcRev';

export async function rememberConnectedDesktop(ip: string, port: number): Promise<void> {
  const cleanIp = ip.trim();
  if (!cleanIp || cleanIp === '127.0.0.1' || port <= 0 || !ArkDockDb.isReady()) {
    return;
  }
  await ArkDockDb.setSetting(SETTING_LAST_DESKTOP_IP, cleanIp);
  await ArkDockDb.setSetting(SETTING_LAST_DESKTOP_PORT, String(port));
}

export async function saveLastSyncedPcRev(pcRev: string): Promise<void> {
  const clean = pcRev.trim();
  if (!clean || !ArkDockDb.isReady()) {
    return;
  }
  await ArkDockDb.setSetting(SETTING_LAST_SYNCED_PC_REV, clean);
}

async function postHeartbeatOnce(
  hostIp: string,
  port: number,
  timeoutMs: number,
  udid: string,
  modelName: string,
  channel: string,
  lastSyncedPcRev: string,
  hasLanPairKey: boolean
): Promise<HeartbeatReply | null> {
  const req = http.createHttp();
  try {
    const selfId = getSelfSignatureIdentity();
    const resp = await req.request(`http://${hostIp}:${port}/api/heartbeat`, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify({
        deviceUdid: udid,
        model: modelName || 'HarmonyOS Device',
        appVersion: selfId.versionName,
        appVersionCode: selfId.versionCode,
        channel,
        lastSyncedPcRev,
        hasLanPairKey
      }),
      connectTimeout: timeoutMs,
      readTimeout: timeoutMs,
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      return null;
    }
    const data = JSON.parse(String(resp.result ?? '{}')) as Record<string, Object>;
    if (data['ok'] !== true) {
      return null;
    }
    return {
      ok: true,
      pcIp: data['pcIp'] ? String(data['pcIp']) : hostIp,
      pcPort: data['pcPort'] ? Number(data['pcPort']) : port,
      pcRev: data['pcRev'] ? String(data['pcRev']) : '',
      paired: Boolean(data['paired']),
      syncNeeded: Boolean(data['syncNeeded']),
      pendingTaskId: data['pendingTaskId'] ? String(data['pendingTaskId']) : '',
      requireConfirm: Boolean(data['requireConfirm']),
      pendingHap: parsePendingHapNotice(data['pendingHap']),
      pendingPinPair: parsePendingPinPair(data['pendingPinPair']),
      pendingPinConfirm: parsePendingPinConfirm(data['pendingPinConfirm'])
    };
  } catch {
    return null;
  } finally {
    req.destroy();
  }
}

export async function pullEncryptedSyncFromPc(
  hostIp: string,
  port: number,
  udid: string,
  lanPairKey: string,
  pendingTaskId: string
): Promise<PullSyncResult> {
  if (!udid || lanPairKey.length !== 64) {
    return { ok: false, plainJson: '', taskId: '', pcRev: '', requireConfirm: false, error: '缺少设备 UDID 或 lanPairKey' };
  }
  const req = http.createHttp();
  try {
    const phoneNonce = await LanPairCrypto.randomHex(16);
    const hmacHex = await LanPairCrypto.computePullHmac(lanPairKey, udid, phoneNonce);
    const resp = await req.request(`http://${hostIp}:${port}/api/sync/pull`, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify({
        deviceUdid: udid,
        nonce: phoneNonce,
        hmacHex,
        taskId: pendingTaskId || undefined
      }),
      connectTimeout: 4000,
      readTimeout: 8000,
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      return { ok: false, plainJson: '', taskId: '', pcRev: '', requireConfirm: false, error: `HTTP ${resp.responseCode}` };
    }
    const data = JSON.parse(String(resp.result ?? '{}')) as Record<string, Object>;
    if (data['ok'] !== true || data['encrypted'] !== true) {
      return {
        ok: false,
        plainJson: '',
        taskId: '',
        pcRev: '',
        requireConfirm: false,
        error: data['error'] ? String(data['error']) : '服务端未返回加密增量包'
      };
    }
    const nonce = String(data['nonce'] ?? '');
    const ivB64 = String(data['ivB64'] ?? '');
    const ctB64 = String(data['ctB64'] ?? '');
    const tagB64 = String(data['tagB64'] ?? '');
    const plainJson = await LanPairCrypto.openEncryptedEnvelope(lanPairKey, nonce, ivB64, ctB64, tagB64);
    return {
      ok: true,
      plainJson,
      taskId: data['taskId'] ? String(data['taskId']) : pendingTaskId,
      pcRev: data['pcRev'] ? String(data['pcRev']) : '',
      requireConfirm: Boolean(data['requireConfirm']),
      error: ''
    };
  } catch (err) {
    return { ok: false, plainJson: '', taskId: '', pcRev: '', requireConfirm: false, error: String(err) };
  } finally {
    req.destroy();
  }
}

export async function ackPullSyncToPc(
  hostIp: string,
  port: number,
  taskId: string,
  udid: string,
  confirmed: boolean,
  message: string = ''
): Promise<boolean> {
  if (!taskId) {
    return true;
  }
  return await postLanAck(`http://${hostIp}:${port}/api/ack`, {
    taskId,
    status: confirmed ? 'confirmed' : 'error',
    deviceUdid: udid,
    message: message || undefined,
    syncedAt: Date.now(),
    userConfirmed: false
  });
}

export async function runDesktopHeartbeat(
  knownPeers: Array<DesktopPeerInfo>,
  udid: string,
  modelName: string,
  lanPairKey: string,
  broadcastUdp: boolean
): Promise<DesktopHeartbeatOutcome> {
  const effectiveUdid = udid.trim() || 'ohos_device';
  const lastSyncedPcRev = ArkDockDb.isReady()
    ? (await ArkDockDb.getSetting(SETTING_LAST_SYNCED_PC_REV, '')).trim()
    : '';
  const hasKey = lanPairKey.length === 64;

  // 优先探测 hdc rport 调试转发口 (127.0.0.1:18996)，随后探测已知/上次连接的局域网电脑 IP
  const candidates: Array<CandidateEndpoint> = [
    { ip: '127.0.0.1', port: 18996, channel: 'usb_rport', timeoutMs: 650 }
  ];
  const seen = new Set<string>(['127.0.0.1:18996']);
  const addLan = (ip: string, port: number): void => {
    const clean = (ip || '').trim();
    const p = port > 0 && port <= 65535 ? port : 18996;
    if (!clean || clean === '127.0.0.1') {
      return;
    }
    const key = `${clean}:${p}`;
    if (!seen.has(key)) {
      seen.add(key);
      candidates.push({ ip: clean, port: p, channel: 'lan', timeoutMs: 1500 });
    }
  };

  const serverPeers = LanSyncServer.listDiscoveredDesktops();
  for (let i = 0; i < knownPeers.length; i++) {
    addLan(knownPeers[i].lanIp, knownPeers[i].lanPort);
  }
  for (let i = 0; i < serverPeers.length; i++) {
    addLan(serverPeers[i].lanIp, serverPeers[i].lanPort);
  }
  if (ArkDockDb.isReady()) {
    const savedIp = (await ArkDockDb.getSetting(SETTING_LAST_DESKTOP_IP, '')).trim();
    const savedPort = Number(await ArkDockDb.getSetting(SETTING_LAST_DESKTOP_PORT, '18996')) || 18996;
    if (savedIp.length > 0) {
      addLan(savedIp, savedPort);
    }
  }

  for (let i = 0; i < candidates.length; i++) {
    const c = candidates[i];
    const reply = await postHeartbeatOnce(
      c.ip,
      c.port,
      c.timeoutMs,
      effectiveUdid,
      modelName,
      c.channel,
      lastSyncedPcRev,
      hasKey
    );
    if (reply) {
      if (reply.pcIp && reply.pcIp !== '127.0.0.1') {
        void rememberConnectedDesktop(reply.pcIp, reply.pcPort || c.port);
      }
      // 首次建立数据版本基线：若尚未记录过 lastSyncedPcRev 且非 PC 手动排队任务，只记基线不盲目全量同步
      if (!lastSyncedPcRev && reply.pcRev && !reply.pendingTaskId) {
        void saveLastSyncedPcRev(reply.pcRev);
      }
      const peer: DesktopPeerInfo = {
        lanIp: c.ip,
        lanIps: reply.pcIp && reply.pcIp !== c.ip ? [c.ip, reply.pcIp] : [c.ip],
        lanPort: c.port,
        service: c.channel === 'usb_rport' ? 'ArkDock 电脑端 (调试转发)' : 'ArkDock 电脑端',
        schemaVersion: 3,
        lastSeenAt: Date.now()
      };
      const peers = LanSyncServer.upsertDesktopPeer(peer);
      return {
        online: true,
        transport: c.channel,
        activeLabel: c.channel === 'usb_rport'
          ? (reply.pcIp && reply.pcIp !== '127.0.0.1' ? `调试转发 · ${reply.pcIp}` : '调试转发通道')
          : `${c.ip}:${c.port}`,
        activeHost: c.ip,
        activePort: c.port,
        peers,
        pcRev: reply.pcRev,
        syncNeeded: reply.syncNeeded,
        pendingTaskId: reply.pendingTaskId,
        requireConfirm: reply.requireConfirm,
        pendingHap: reply.pendingHap,
        pendingPinPair: reply.pendingPinPair,
        pendingPinConfirm: reply.pendingPinConfirm
      };
    } else {
      LanSyncServer.removeDesktopPeer(c.ip, c.port);
    }
  }

  if (broadcastUdp) {
    LanSyncServer.broadcastDiscoverPc();
  }
  return {
    online: false,
    transport: '',
    activeLabel: '',
    activeHost: '',
    activePort: 18996,
    peers: [],
    pcRev: '',
    syncNeeded: false,
    pendingTaskId: '',
    requireConfirm: false,
    pendingHap: null,
    pendingPinPair: null,
    pendingPinConfirm: null
  };
}

export interface PullApplyCallbacks {
  filesDir: string;
  persistSynced: (p: SyncPayload) => Promise<number>;
  onConfirmEnvelope: (rawEnvJson: string) => void;
  onLog: (level: 'info' | 'ok' | 'warn' | 'err', msg: string) => void;
  onSyncSummary: (summary: string) => void;
}

export async function runEncryptedIncrementalPull(
  hostIp: string,
  port: number,
  udid: string,
  lanPairKey: string,
  pendingTaskId: string,
  cb: PullApplyCallbacks
): Promise<void> {
  const pull = await pullEncryptedSyncFromPc(hostIp, port, udid, lanPairKey, pendingTaskId);
  if (!pull.ok || !pull.plainJson) {
    cb.onLog('warn', `增量拉取未完成：${pull.error}`);
    if (pendingTaskId) {
      await ackPullSyncToPc(hostIp, port, pendingTaskId, udid, false, pull.error);
    }
    return;
  }
  if (pull.requireConfirm) {
    const env: IncomingSyncEnvelope = {
      seq: Date.now(),
      taskId: pull.taskId || pendingTaskId || `pull_${Date.now()}`,
      sourceChannel: 'lan_wifi',
      rawJson: pull.plainJson,
      reqPath: '',
      ackPath: `${cb.filesDir}/arkdock_sync_ack.json`,
      requireConfirm: true,
      lanAckUrl: `http://${hostIp}:${port}/api/ack`,
      b64Length: 0,
      decodeError: ''
    };
    cb.onConfirmEnvelope(JSON.stringify(env));
    return;
  }
  const parsed = parseSyncJson(pull.plainJson);
  if (!parsed) {
    if (pull.taskId) {
      await ackPullSyncToPc(hostIp, port, pull.taskId, udid, false, '增量包 JSON 解析失败');
    }
    return;
  }
  await cb.persistSynced(parsed);
  if (pull.pcRev) {
    await saveLastSyncedPcRev(pull.pcRev);
  }
  if (pull.taskId) {
    await ackPullSyncToPc(hostIp, port, pull.taskId, udid, true);
  }
  cb.onSyncSummary(pendingTaskId
    ? `已完成电脑端同步 (${hostIp}:${port})`
    : `已自动同步最新变更 (${hostIp}:${port})`);
  cb.onLog('ok', `已完成静默增量同步（修订号 ${pull.pcRev || '-'}）`);
}
