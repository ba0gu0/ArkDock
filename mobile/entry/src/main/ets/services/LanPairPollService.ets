import { http } from '@kit.NetworkKit';
import { LanPairHandler } from '../sync/LanPairHandler';

export interface PendingPinPairNotice {
  requestId: string;
}

export interface PendingPinConfirmNotice {
  sessionId: string;
  confirmSeq: number;
  pcPubHex: string;
  pinProofHex: string;
}

interface PairOfferBody {
  requestId: string;
  deviceUdid: string;
  sessionId: string;
  phonePubHex: string;
  saltHex: string;
  expiresAt: number;
}

interface PairConfirmReqBody {
  sessionId: string;
  pcPubHex: string;
  pinProofHex: string;
}

interface PairConfirmAckBody {
  deviceUdid: string;
  sessionId: string;
  confirmSeq: number;
  ok: boolean;
  phoneProofHex: string;
  error: string;
}

let handledOfferReqId = '';
let handledConfirmKey = '';
let pairFastPollTimerId = -1;
let pairFastPollExpireAt = 0;

export function resetPairPollState(): void {
  handledOfferReqId = '';
  handledConfirmKey = '';
  stopPairFastPoll();
}

export function parsePendingPinPair(raw: Object | undefined): PendingPinPairNotice | null {
  if (!raw || typeof raw !== 'object') return null;
  const obj = raw as Record<string, Object>;
  const requestId = obj['requestId'] ? String(obj['requestId']).trim() : '';
  return requestId.length > 0 ? { requestId } : null;
}

export function parsePendingPinConfirm(raw: Object | undefined): PendingPinConfirmNotice | null {
  if (!raw || typeof raw !== 'object') return null;
  const obj = raw as Record<string, Object>;
  const sessionId = obj['sessionId'] ? String(obj['sessionId']).trim() : '';
  const confirmSeq = obj['confirmSeq'] ? Number(obj['confirmSeq']) : 0;
  const pcPubHex = obj['pcPubHex'] ? String(obj['pcPubHex']).trim() : '';
  const pinProofHex = obj['pinProofHex'] ? String(obj['pinProofHex']).trim() : '';
  if (!sessionId || !pcPubHex || !pinProofHex) return null;
  return { sessionId, confirmSeq, pcPubHex, pinProofHex };
}

export function stopPairFastPoll(): void {
  if (pairFastPollTimerId >= 0) {
    clearInterval(pairFastPollTimerId);
    pairFastPollTimerId = -1;
  }
  pairFastPollExpireAt = 0;
}

export function startPairFastPoll(pollFn: () => void, isDoneFn: () => boolean, durationMs: number = 75000): void {
  pairFastPollExpireAt = Date.now() + durationMs;
  if (pairFastPollTimerId >= 0) {
    return;
  }
  pairFastPollTimerId = setInterval(() => {
    if (isDoneFn() || Date.now() >= pairFastPollExpireAt) {
      stopPairFastPoll();
      return;
    }
    pollFn();
  }, 800);
}

async function postJsonToPc(url: string, bodyJson: string): Promise<boolean> {
  const req = http.createHttp();
  try {
    const resp = await req.request(url, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: bodyJson,
      connectTimeout: 3500,
      readTimeout: 5000,
      expectDataType: http.HttpDataType.STRING
    });
    return resp.responseCode >= 200 && resp.responseCode < 300;
  } catch {
    return false;
  } finally {
    req.destroy();
  }
}

export function dispatchPendingPairFromHeartbeat(
  hostIp: string,
  port: number,
  udid: string,
  pendingPinPair: PendingPinPairNotice | null,
  pendingPinConfirm: PendingPinConfirmNotice | null,
  pollFn: () => void,
  isDoneFn: () => boolean,
  onLog: (lvl: 'info' | 'ok' | 'warn' | 'err', msg: string) => void
): void {
  const effectiveUdid = udid.trim() || 'ohos_device';
  if (pendingPinPair) {
    startPairFastPoll(pollFn, isDoneFn);
    void handlePendingPinPairFromPc(hostIp, port, effectiveUdid, pendingPinPair, onLog);
  }
  if (pendingPinConfirm) {
    void handlePendingPinConfirmFromPc(hostIp, port, effectiveUdid, pendingPinConfirm, onLog);
  }
}

export async function handlePendingPinPairFromPc(
  hostIp: string,
  port: number,
  udid: string,
  notice: PendingPinPairNotice,
  onLog: (lvl: 'info' | 'ok' | 'warn' | 'err', msg: string) => void
): Promise<void> {
  if (!notice.requestId || notice.requestId === handledOfferReqId) {
    return;
  }
  handledOfferReqId = notice.requestId;
  const initReply = await LanPairHandler.handlePairInit();
  try {
    const parsed = JSON.parse(initReply.body) as Record<string, Object>;
    if (parsed['ok'] !== true) {
      handledOfferReqId = '';
      onLog('err', `生成 6 位配对码失败: ${String(parsed['error'] ?? '')}`);
      return;
    }
    const offerBody: PairOfferBody = {
      requestId: notice.requestId,
      deviceUdid: udid.trim() || 'ohos_device',
      sessionId: String(parsed['sessionId'] ?? ''),
      phonePubHex: String(parsed['phonePubHex'] ?? ''),
      saltHex: String(parsed['saltHex'] ?? ''),
      expiresAt: Number(parsed['expiresAt'] ?? 0)
    };
    const ok = await postJsonToPc(`http://${hostIp}:${port}/api/pair/offer`, JSON.stringify(offerBody));
    if (ok) {
      onLog('info', `已向电脑端 (${hostIp}:${port}) 上报 6 位配对码会话，请在电脑端输入`);
    } else {
      handledOfferReqId = '';
      onLog('warn', `上报 6 位配对码会话失败 (${hostIp}:${port})`);
    }
  } catch (err) {
    handledOfferReqId = '';
    onLog('err', `处理配对请求异常: ${String(err)}`);
  }
}

export async function handlePendingPinConfirmFromPc(
  hostIp: string,
  port: number,
  udid: string,
  notice: PendingPinConfirmNotice,
  onLog: (lvl: 'info' | 'ok' | 'warn' | 'err', msg: string) => void
): Promise<void> {
  const key = `${notice.sessionId}:${notice.confirmSeq}`;
  if (key === handledConfirmKey) {
    return;
  }
  handledConfirmKey = key;
  const confirmReq: PairConfirmReqBody = {
    sessionId: notice.sessionId,
    pcPubHex: notice.pcPubHex,
    pinProofHex: notice.pinProofHex
  };
  const confirmReply = await LanPairHandler.handlePairConfirm(JSON.stringify(confirmReq));
  try {
    const parsed = JSON.parse(confirmReply.body) as Record<string, Object>;
    const ok = parsed['ok'] === true;
    const ackBody: PairConfirmAckBody = {
      deviceUdid: udid.trim() || 'ohos_device',
      sessionId: notice.sessionId,
      confirmSeq: notice.confirmSeq,
      ok,
      phoneProofHex: ok ? String(parsed['phoneProofHex'] ?? '') : '',
      error: ok ? '' : String(parsed['error'] ?? '配对码校验失败')
    };
    await postJsonToPc(`http://${hostIp}:${port}/api/pair/confirm-ack`, JSON.stringify(ackBody));
    if (ok) {
      stopPairFastPoll();
      onLog('ok', `6 位码安全配对成功 (${hostIp}:${port})`);
    } else {
      onLog('warn', `电脑端 6 位码验证未通过：${String(parsed['error'] ?? '')}`);
    }
  } catch (err) {
    onLog('err', `回传配对确认异常: ${String(err)}`);
  }
}
