import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { CoreBridge, HapMetaResult } from '../native/CoreBridge';
import { ArkDockDb } from '../storage/ArkDockDb';
import { LanPairCrypto } from '../sync/LanPairCrypto';
import { formatDownloadSize, formatDownloadSpeed, HapDownloadProgress } from '../store/SourceUpdater';

export interface PendingHapTransferNotice {
  transferId: string;
  displayName: string;
  bundleName: string;
  versionName: string;
  sizeBytes: number;
  sha256: string;
  isSelfUpdate: boolean;
  keepOriginalBundle: boolean;
}

export interface IncomingHapGuide {
  localPath: string;
  displayName: string;
  bundleName: string;
  targetBundleName: string;
  versionName: string;
  sizeLabel: string;
  isSelfUpdate: boolean;
  sourceLabel: string;
}

export interface ReceivedPcHapResult {
  ok: boolean;
  guide: IncomingHapGuide | null;
  meta: HapMetaResult | null;
  error: string;
}

export function parsePendingHapNotice(raw: Object | undefined): PendingHapTransferNotice | null {
  if (!raw || typeof raw !== 'object') {
    return null;
  }
  const obj = raw as Record<string, Object>;
  const transferId = obj['transferId'] ? String(obj['transferId']).trim() : '';
  const sha256 = obj['sha256'] ? String(obj['sha256']).trim().toLowerCase() : '';
  if (!transferId || sha256.length !== 64) {
    return null;
  }
  return {
    transferId,
    displayName: obj['displayName'] ? String(obj['displayName']).trim() : '未命名应用',
    bundleName: obj['bundleName'] ? String(obj['bundleName']).trim() : '',
    versionName: obj['versionName'] ? String(obj['versionName']).trim() : '1.0.0',
    sizeBytes: obj['sizeBytes'] ? Number(obj['sizeBytes']) : 0,
    sha256,
    isSelfUpdate: Boolean(obj['isSelfUpdate']),
    keepOriginalBundle: obj['keepOriginalBundle'] !== undefined ? Boolean(obj['keepOriginalBundle']) : true
  };
}

export async function computeFileSha256Hex(filePath: string): Promise<string> {
  let f: fs.File | null = null;
  try {
    // @SuppressWarnings syscap
    const md = cryptoFramework.createMd('SHA256');
    f = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(65536);
    let offset = 0;
    while (true) {
      const readLen = fs.readSync(f.fd, buf, { offset, length: buf.byteLength });
      if (readLen <= 0) {
        break;
      }
      const view = new Uint8Array(buf, 0, readLen);
      // @SuppressWarnings syscap
      await md.update({ data: view });
      offset += readLen;
    }
    // @SuppressWarnings syscap
    const out = await md.digest();
    return LanPairCrypto.bytesToHex(out.data);
  } catch (err) {
    throw new Error(`计算文件 SHA-256 失败: ${String(err)}`);
  } finally {
    if (f) {
      try { fs.closeSync(f); } catch {}
    }
  }
}

async function sendHapPullAck(
  hostIp: string,
  port: number,
  udid: string,
  lanPairKey: string,
  transferId: string,
  status: 'received' | 'error',
  message: string
): Promise<void> {
  const client = http.createHttp();
  try {
    const nonce = await LanPairCrypto.randomHex(16);
    const hmacHex = await LanPairCrypto.computeHapAckHmac(lanPairKey, udid, transferId, nonce, status);
    await client.request(`http://${hostIp}:${port}/api/hap/ack`, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify({
        deviceUdid: udid,
        transferId,
        nonce,
        hmacHex,
        status,
        message
      }),
      connectTimeout: 5000,
      readTimeout: 5000
    });
  } catch {
    // ignore transient ack failures
  } finally {
    client.destroy();
  }
}

export async function pullPushedHapFromPc(
  hostIp: string,
  port: number,
  udid: string,
  lanPairKey: string,
  notice: PendingHapTransferNotice,
  filesDir: string,
  onProgress?: (p: HapDownloadProgress) => void,
  onStage?: (stageText: string) => void
): Promise<ReceivedPcHapResult> {
  if (!filesDir || lanPairKey.length !== 64 || !udid.trim()) {
    return { ok: false, guide: null, meta: null, error: '沙箱路径或配对密钥未就绪' };
  }
  const recvDir = `${filesDir}/received_haps`;
  try {
    if (!fs.accessSync(recvDir)) {
      fs.mkdirSync(recvDir);
    }
  } catch {}
  const safeBase = (notice.bundleName || 'pc_push').replace(/[^a-zA-Z0-9._-]/g, '_');
  const destPath = `${recvDir}/${safeBase}_${notice.transferId.slice(0, 8)}.hap`;
  const tmpPath = `${destPath}.part`;

  const client = http.createHttp();
  let file: fs.File | null = null;
  let totalBytes = 0;
  let expectedBytes = notice.sizeBytes > 0 ? notice.sizeBytes : 0;
  const startedAt = Date.now();
  let lastEmitAt = startedAt;
  let lastEmitBytes = 0;
  let smoothedSpeed = 0;

  const emitProgress = (recv: number, total: number, force: boolean): void => {
    if (!onProgress) return;
    const now = Date.now();
    const dt = now - lastEmitAt;
    if (!force && dt < 180) return;
    if (dt > 0 && recv >= lastEmitBytes) {
      const inst = ((recv - lastEmitBytes) * 1000) / dt;
      smoothedSpeed = smoothedSpeed > 0 ? (smoothedSpeed * 0.65 + inst * 0.35) : inst;
    }
    lastEmitAt = now;
    lastEmitBytes = recv;
    const pct = total > 0 ? Math.max(0, Math.min(100, Math.round((recv * 100) / total))) : -1;
    onProgress({ receivedBytes: recv, totalBytes: total, percent: pct, speedBytesPerSec: smoothedSpeed });
  };

  try {
    const nonce = await LanPairCrypto.randomHex(16);
    const hmacHex = await LanPairCrypto.computeHapPullHmac(lanPairKey, udid, notice.transferId, nonce);
    file = fs.openSync(tmpPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    client.on('dataReceiveProgress', (info: http.DataReceiveProgressInfo) => {
      if (info.totalSize > 0) expectedBytes = info.totalSize;
      emitProgress(Math.max(totalBytes, info.receiveSize), expectedBytes, false);
    });
    client.on('dataReceive', (chunk: ArrayBuffer) => {
      if (file && chunk.byteLength > 0) {
        fs.writeSync(file.fd, chunk);
        totalBytes += chunk.byteLength;
        emitProgress(totalBytes, expectedBytes, totalBytes === chunk.byteLength);
      }
    });
    const code = await client.requestInStream(`http://${hostIp}:${port}/api/hap/pull`, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify({
        deviceUdid: udid,
        transferId: notice.transferId,
        nonce,
        hmacHex
      }),
      connectTimeout: 15000,
      readTimeout: 240000
    });
    fs.closeSync(file);
    file = null;
    if (code < 200 || code >= 300 || totalBytes < 4) {
      try { fs.unlinkSync(tmpPath); } catch {}
      const err = `局域网拉取安装包失败 (HTTP ${code})`;
      await sendHapPullAck(hostIp, port, udid, lanPairKey, notice.transferId, 'error', err);
      return { ok: false, guide: null, meta: null, error: err };
    }
    emitProgress(totalBytes, expectedBytes > 0 ? expectedBytes : totalBytes, true);
    if (onStage) onStage(`正在校验电脑包 SHA-256…`);

    const checkFile = fs.openSync(tmpPath, fs.OpenMode.READ_ONLY);
    const magic = new ArrayBuffer(4);
    try {
      fs.readSync(checkFile.fd, magic, { offset: 0, length: 4 });
    } finally {
      fs.closeSync(checkFile);
    }
    const head = new Uint8Array(magic);
    if (head[0] !== 0x50 || head[1] !== 0x4B || head[2] !== 0x03 || head[3] !== 0x04) {
      try { fs.unlinkSync(tmpPath); } catch {}
      const err = '接收到的安装包格式无效（非 ZIP/HAP 文件）';
      await sendHapPullAck(hostIp, port, udid, lanPairKey, notice.transferId, 'error', err);
      return { ok: false, guide: null, meta: null, error: err };
    }

    const actualSha = await computeFileSha256Hex(tmpPath);
    if (!LanPairCrypto.constantTimeEqual(actualSha.toLowerCase(), notice.sha256.toLowerCase())) {
      try { fs.unlinkSync(tmpPath); } catch {}
      const err = '安装包 SHA-256 校验不一致，已丢弃';
      await sendHapPullAck(hostIp, port, udid, lanPairKey, notice.transferId, 'error', err);
      return { ok: false, guide: null, meta: null, error: err };
    }

    try { if (fs.accessSync(destPath)) fs.unlinkSync(destPath); } catch {}
    fs.renameSync(tmpPath, destPath);
    if (onStage) onStage(`正在解析电脑推送包并加入自签列表…`);

    const meta = CoreBridge.inspectHap(destPath);
    const resolvedBundle = (meta.ok && meta.bundleName ? meta.bundleName : notice.bundleName) || 'unknown.hap';
    const resolvedVersion = (meta.ok && meta.versionName ? meta.versionName : notice.versionName) || '1.0.0';
    const targetBundle = notice.keepOriginalBundle || notice.isSelfUpdate
      ? resolvedBundle
      : (meta.ok && meta.suggestedCoexistBundle ? meta.suggestedCoexistBundle : resolvedBundle);
    const sizeLabel = `${(totalBytes / (1024 * 1024)).toFixed(1)} MB`;

    if (ArkDockDb.isReady()) {
      await ArkDockDb.addLocalSignHistory({
        id: 0,
        hapPath: destPath,
        appName: notice.displayName || resolvedBundle,
        originalBundleName: resolvedBundle,
        signedBundleName: targetBundle,
        version: resolvedVersion,
        aclRiskLevel: meta.ok ? meta.aclRiskLevel : 'safe',
        autoAclJson: JSON.stringify(meta.ok ? meta.autoAclPermissions : []),
        abcPatchedHits: 0,
        signedAt: Date.now(),
        status: notice.isSelfUpdate ? '电脑推送更新 · 待安装' : '电脑推送 · 待安装'
      });
    }

    await sendHapPullAck(hostIp, port, udid, lanPairKey, notice.transferId, 'received', '已接收并加入本地自签列表');
    return {
      ok: true,
      meta: meta.ok ? meta : null,
      error: '',
      guide: {
        localPath: destPath,
        displayName: notice.displayName || resolvedBundle,
        bundleName: resolvedBundle,
        targetBundleName: targetBundle,
        versionName: resolvedVersion,
        sizeLabel,
        isSelfUpdate: notice.isSelfUpdate || resolvedBundle === 'dev.arkdock.app',
        sourceLabel: notice.isSelfUpdate ? '电脑端推送 · ArkDock 更新' : '电脑端局域网推送'
      }
    };
  } catch (err) {
    if (file) {
      try { fs.closeSync(file); } catch {}
    }
    try { fs.unlinkSync(tmpPath); } catch {}
    const msg = String(err);
    await sendHapPullAck(hostIp, port, udid, lanPairKey, notice.transferId, 'error', msg);
    return { ok: false, guide: null, meta: null, error: msg };
  } finally {
    client.off('dataReceive');
    client.off('dataReceiveProgress');
    client.destroy();
  }
}

export function formatPullStageText(displayName: string, p: HapDownloadProgress): string {
  const pct = p.percent >= 0 ? ` ${p.percent}%` : '';
  const speed = p.speedBytesPerSec > 0 ? ` · ${formatDownloadSpeed(p.speedBytesPerSec)}` : '';
  const size = p.receivedBytes > 0 ? ` (${formatDownloadSize(p.receivedBytes, p.totalBytes)})` : '';
  return `正在接收电脑推送 ${displayName}${pct}${speed}${size}`;
}
