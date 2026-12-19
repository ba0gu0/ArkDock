import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { ArkDockDb } from '../storage/ArkDockDb';
import { LanPairCrypto } from './LanPairCrypto';

interface ActivePinPairSession {
  sessionId: string;
  pin6: string;
  saltHex: string;
  priKey: cryptoFramework.PriKey;
  expiresAtMs: number;
  attempts: number;
}

export interface LanHttpReply {
  statusLine: string;
  body: string;
  decryptedEnvelope?: string;
}

export class LanPairHandler {
  private static activePair: ActivePinPairSession | null = null;
  private static validSessionNonces: Map<string, number> = new Map<string, number>();

  static cancelActivePinPair(): void {
    LanPairHandler.activePair = null;
    AppStorage.setOrCreate('activeLanPairPin', '');
    AppStorage.setOrCreate('activeLanPairExpiresAt', 0);
  }

  private static async resolveLanPairKey(): Promise<string> {
    const cached = AppStorage.get<string>('lanPairKey') ?? '';
    if (cached.length === 64) {
      return cached;
    }
    if (ArkDockDb.isReady()) {
      const fromDb = await ArkDockDb.getSetting('lanPairKey', '');
      if (fromDb.length === 64) {
        AppStorage.setOrCreate('lanPairKey', fromDb);
        return fromDb;
      }
    }
    return '';
  }

  static async handlePairInit(): Promise<LanHttpReply> {
    try {
      const kp = await LanPairCrypto.generateEcdhKeyPair();
      const pin6 = await LanPairCrypto.generatePin6();
      const saltHex = await LanPairCrypto.randomHex(16);
      const sessionId = await LanPairCrypto.randomHex(16);
      const expiresAtMs = Date.now() + 60000;
      const expiresAtSec = Math.floor(expiresAtMs / 1000);
      LanPairHandler.activePair = {
        sessionId,
        pin6,
        saltHex,
        priKey: kp.priKey,
        expiresAtMs,
        attempts: 0
      };
      AppStorage.setOrCreate('activeLanPairPin', pin6);
      AppStorage.setOrCreate('activeLanPairExpiresAt', expiresAtSec);
      return {
        statusLine: '200 OK',
        body: JSON.stringify({
          ok: true,
          sessionId,
          phonePubHex: kp.pubUncompressedHex,
          saltHex,
          expiresAt: expiresAtSec
        })
      };
    } catch (err) {
      return {
        statusLine: '500 Internal Server Error',
        body: JSON.stringify({ ok: false, error: `生成 6 位配对码失败: ${String(err)}` })
      };
    }
  }

  static async handlePairConfirm(bodyText: string): Promise<LanHttpReply> {
    try {
      const req = JSON.parse(bodyText) as Record<string, Object>;
      const sessionId = req['sessionId'] ? String(req['sessionId']) : '';
      const pcPubHex = req['pcPubHex'] ? String(req['pcPubHex']) : '';
      const pinProofHex = req['pinProofHex'] ? String(req['pinProofHex']) : '';
      const sess = LanPairHandler.activePair;
      if (!sess || sess.sessionId !== sessionId) {
        return {
          statusLine: '400 Bad Request',
          body: JSON.stringify({ ok: false, error: '配对会话不存在或已失效，请重新发起配对' })
        };
      }
      if (Date.now() > sess.expiresAtMs) {
        LanPairHandler.cancelActivePinPair();
        return {
          statusLine: '410 Gone',
          body: JSON.stringify({ ok: false, error: '6 位配对码已过期，请重新发起配对' })
        };
      }
      const derived = await LanPairCrypto.derivePinPairSecrets(sess.priKey, pcPubHex, sess.pin6, sess.saltHex);
      if (!LanPairCrypto.constantTimeEqual(derived.pinProofHex, pinProofHex.toLowerCase())) {
        sess.attempts += 1;
        if (sess.attempts >= 3) {
          LanPairHandler.cancelActivePinPair();
          return {
            statusLine: '403 Forbidden',
            body: JSON.stringify({ ok: false, error: '配对码连续错误 3 次，会话已锁定，请重新发起配对' })
          };
        }
        return {
          statusLine: '403 Forbidden',
          body: JSON.stringify({ ok: false, error: `配对码不正确（剩余 ${3 - sess.attempts} 次机会）` })
        };
      }
      AppStorage.setOrCreate('lanPairKey', derived.lanPairKeyHex);
      if (ArkDockDb.isReady()) {
        await ArkDockDb.setSetting('lanPairKey', derived.lanPairKeyHex);
      }
      LanPairHandler.cancelActivePinPair();
      return {
        statusLine: '200 OK',
        body: JSON.stringify({ ok: true, phoneProofHex: derived.phoneProofHex })
      };
    } catch (err) {
      return {
        statusLine: '400 Bad Request',
        body: JSON.stringify({ ok: false, error: `确认配对失败: ${String(err)}` })
      };
    }
  }

  static async handleHandshake(bodyText: string): Promise<LanHttpReply> {
    try {
      const req = JSON.parse(bodyText) as Record<string, Object>;
      const deviceUdid = req['deviceUdid'] ? String(req['deviceUdid']) : '';
      const pcNonce = req['pcNonce'] ? String(req['pcNonce']) : '';
      if (!deviceUdid || pcNonce.length < 16) {
        return {
          statusLine: '400 Bad Request',
          body: JSON.stringify({ ok: false, error: '握手参数不完整' })
        };
      }
      const lanPairKey = await LanPairHandler.resolveLanPairKey();
      if (lanPairKey.length !== 64) {
        return {
          statusLine: '403 Forbidden',
          body: JSON.stringify({
            ok: false,
            error: '手机端尚未配对 lanPairKey，请先完成 6 位码配对或 USB 首次同步'
          })
        };
      }
      const phoneNonce = await LanPairCrypto.randomHex(16);
      const hmacHex = await LanPairCrypto.computeHandshakeHmac(lanPairKey, pcNonce, deviceUdid, phoneNonce);
      const now = Date.now();
      LanPairHandler.validSessionNonces.forEach((exp: number, k: string) => {
        if (exp < now) {
          LanPairHandler.validSessionNonces.delete(k);
        }
      });
      LanPairHandler.validSessionNonces.set(`${pcNonce}:${phoneNonce}`, now + 120000);
      return {
        statusLine: '200 OK',
        body: JSON.stringify({ ok: true, phoneNonce, hmacHex })
      };
    } catch (err) {
      return {
        statusLine: '500 Internal Server Error',
        body: JSON.stringify({ ok: false, error: `挑战握手异常: ${String(err)}` })
      };
    }
  }

  static async handleEncryptedSync(bodyText: string): Promise<LanHttpReply> {
    try {
      const req = JSON.parse(bodyText) as Record<string, Object>;
      if (req['encrypted'] !== true) {
        return {
          statusLine: '403 Forbidden',
          body: JSON.stringify({
            ok: false,
            error: '拒绝明文局域网同步，请升级桌面端并完成 6 位码配对'
          })
        };
      }
      const nonce = req['nonce'] ? String(req['nonce']) : '';
      const ivB64 = req['ivB64'] ? String(req['ivB64']) : '';
      const ctB64 = req['ctB64'] ? String(req['ctB64']) : '';
      const tagB64 = req['tagB64'] ? String(req['tagB64']) : '';
      const exp = LanPairHandler.validSessionNonces.get(nonce) ?? 0;
      if (!nonce || exp < Date.now()) {
        return {
          statusLine: '403 Forbidden',
          body: JSON.stringify({ ok: false, error: '会话 Nonce 无效或已过期，请重新握手' })
        };
      }
      LanPairHandler.validSessionNonces.delete(nonce);
      const lanPairKey = await LanPairHandler.resolveLanPairKey();
      if (lanPairKey.length !== 64) {
        return {
          statusLine: '403 Forbidden',
          body: JSON.stringify({ ok: false, error: '手机端缺少 lanPairKey' })
        };
      }
      const plainJson = await LanPairCrypto.openEncryptedEnvelope(lanPairKey, nonce, ivB64, ctB64, tagB64);
      return {
        statusLine: '200 OK',
        body: '{"ok":true}',
        decryptedEnvelope: plainJson
      };
    } catch (err) {
      return {
        statusLine: '403 Forbidden',
        body: JSON.stringify({ ok: false, error: `加密同步包验签或解密失败: ${String(err)}` })
      };
    }
  }
}
