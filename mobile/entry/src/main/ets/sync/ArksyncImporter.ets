import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { parseSyncJson, SyncPayload } from './SyncClient';

const ARKSYNC_MAGIC: Array<number> = [65, 82, 75, 83, 89, 78, 67, 1]; // "ARKSYNC\x01"
const ARKSYNC_HEADER_SIZE = 8 + 16 + 4 + 12 + 16 + 4; // 60 bytes

export interface ArksyncDecryptResult {
  ok: boolean;
  payload: SyncPayload | null;
  rawJson: string;
  error: string;
}

export interface ArksyncEncryptResult {
  ok: boolean;
  filePath: string;
  error: string;
}

function readBe32(buf: Uint8Array, offset: number): number {
  return (
    ((buf[offset] << 24) >>> 0) |
    ((buf[offset + 1] << 16) >>> 0) |
    ((buf[offset + 2] << 8) >>> 0) |
    (buf[offset + 3] >>> 0)
  ) >>> 0;
}

function readAllBytes(filePath: string): Uint8Array | null {
  try {
    const stat = fs.statSync(filePath);
    if (stat.size <= 0 || stat.size > 16 * 1024 * 1024) {
      return null;
    }
    const f = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const ab = new ArrayBuffer(stat.size);
      const n = fs.readSync(f.fd, ab);
      return new Uint8Array(ab, 0, n);
    } finally {
      fs.closeSync(f);
    }
  } catch {
    return null;
  }
}

/**
 * 通道 B (.arksync) 离线加密凭据包解密器：
 * 与桌面端 core/src/sync/sync_crypto.cpp 字节级完全兼容
 * - Header: "ARKSYNC\x01"(8) + salt(16) + iterations(BE32) + nonce(12) + tag(16) + ctLen(BE32)
 * - KDF: PBKDF2-HMAC-SHA256 (32 bytes)
 * - Cipher: AES-256-GCM (NoPadding, no AAD)
 */
export class ArksyncImporter {
  static async decryptFileWithPin(filePath: string, pin6: string): Promise<ArksyncDecryptResult> {
    if (!filePath || !pin6 || pin6.length !== 6) {
      return { ok: false, payload: null, rawJson: '', error: '请提供有效的 .arksync 路径与 6 位 PIN 码' };
    }
    const blob = readAllBytes(filePath);
    if (!blob || blob.byteLength < ARKSYNC_HEADER_SIZE) {
      return { ok: false, payload: null, rawJson: '', error: '无法读取 .arksync 文件或文件已损坏' };
    }
    for (let i = 0; i < ARKSYNC_MAGIC.length; i++) {
      if (blob[i] !== ARKSYNC_MAGIC[i]) {
        return { ok: false, payload: null, rawJson: '', error: '文件魔数不匹配（非有效 .arksync 容器）' };
      }
    }

    let off = 8;
    const salt = blob.slice(off, off + 16);
    off += 16;
    const iterations = readBe32(blob, off);
    off += 4;
    const nonce = blob.slice(off, off + 12);
    off += 12;
    const tag = blob.slice(off, off + 16);
    off += 16;
    const ctLen = readBe32(blob, off);
    off += 4;

    if (iterations < 10000 || off + ctLen !== blob.byteLength) {
      return { ok: false, payload: null, rawJson: '', error: '.arksync 容器头长度或迭代次数无效' };
    }
    const ciphertext = blob.slice(off, off + ctLen);

    try {
      // 1. PBKDF2-HMAC-SHA256 派生 32 字节密钥
      const encoder = new util.TextEncoder();
      const pinBytes = encoder.encodeInto(pin6);
      // @SuppressWarnings syscap
      const kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
      const kdfSpec: cryptoFramework.PBKDF2Spec = {
        algName: 'PBKDF2',
        password: pinBytes,
        salt,
        iterations,
        keySize: 32
      };
      // @SuppressWarnings syscap
      const keyBlob = await kdf.generateSecret(kdfSpec);

      // 2. AES-256-GCM 解密校验
      // @SuppressWarnings syscap
      const symKeyGen = cryptoFramework.createSymKeyGenerator('AES256');
      // @SuppressWarnings syscap
      const symKey = await symKeyGen.convertKey(keyBlob);
      // @SuppressWarnings syscap
      const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
      const gcmParams: cryptoFramework.GcmParamsSpec = {
        algName: 'GcmParamsSpec',
        iv: { data: nonce },
        aad: { data: new Uint8Array(0) },
        authTag: { data: tag }
      };
      // @SuppressWarnings syscap
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, gcmParams);
      // @SuppressWarnings syscap
      const plainBlob = await cipher.doFinal({ data: ciphertext });
      const decoder = util.TextDecoder.create('utf-8');
      const rawJson = decoder.decodeToString(plainBlob.data);
      const payload = parseSyncJson(rawJson);
      if (!payload) {
        return { ok: false, payload: null, rawJson, error: '解密后的凭据 JSON 格式异常' };
      }
      return { ok: true, payload, rawJson, error: '' };
    } catch {
      return { ok: false, payload: null, rawJson: '', error: 'PIN 码错误或 .arksync 完整性校验失败' };
    }
  }

  static async encryptPayloadWithPin(
    rawJson: string,
    pin6: string,
    outPath: string
  ): Promise<ArksyncEncryptResult> {
    if (!rawJson || !pin6 || pin6.length !== 6 || !outPath) {
      return { ok: false, filePath: '', error: '请提供有效的同步数据与 6 位 PIN 码' };
    }
    try {
      // @SuppressWarnings syscap
      const rand = cryptoFramework.createRandom();
      // @SuppressWarnings syscap
      const salt = (await rand.generateRandom(16)).data;
      // @SuppressWarnings syscap
      const nonce = (await rand.generateRandom(12)).data;
      const iterations = 100000;

      const encoder = new util.TextEncoder();
      const pinBytes = encoder.encodeInto(pin6);
      const plainBytes = encoder.encodeInto(rawJson);

      // @SuppressWarnings syscap
      const kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
      const kdfSpec: cryptoFramework.PBKDF2Spec = {
        algName: 'PBKDF2',
        password: pinBytes,
        salt,
        iterations,
        keySize: 32
      };
      // @SuppressWarnings syscap
      const keyBlob = await kdf.generateSecret(kdfSpec);
      // @SuppressWarnings syscap
      const symKeyGen = cryptoFramework.createSymKeyGenerator('AES256');
      // @SuppressWarnings syscap
      const symKey = await symKeyGen.convertKey(keyBlob);

      // @SuppressWarnings syscap
      const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
      const gcmParams: cryptoFramework.GcmParamsSpec = {
        algName: 'GcmParamsSpec',
        iv: { data: nonce },
        aad: { data: new Uint8Array(0) },
        authTag: { data: new Uint8Array(16) }
      };
      // @SuppressWarnings syscap
      await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, gcmParams);
      // @SuppressWarnings syscap
      const encBlob = await cipher.doFinal({ data: plainBytes });
      const encBytes = encBlob.data;
      if (encBytes.length < 16) {
        return { ok: false, filePath: '', error: 'AES-GCM 加密输出异常' };
      }
      const ctLen = encBytes.length - 16;
      const ciphertext = encBytes.slice(0, ctLen);
      const tag = encBytes.slice(ctLen);

      const out = new Uint8Array(ARKSNC_HEADER_SIZE_VAL + ctLen);
      for (let i = 0; i < ARKSYNC_MAGIC.length; i++) {
        out[i] = ARKSYNC_MAGIC[i];
      }
      out.set(salt, 8);
      writeBe32(out, 24, iterations);
      out.set(nonce, 28);
      out.set(tag, 40);
      writeBe32(out, 56, ctLen);
      out.set(ciphertext, 60);

      const f = fs.openSync(outPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(f.fd, out.buffer);
      } finally {
        fs.closeSync(f);
      }
      return { ok: true, filePath: outPath, error: '' };
    } catch (err) {
      return { ok: false, filePath: '', error: `加密导出失败: ${String(err)}` };
    }
  }
}

const ARKSNC_HEADER_SIZE_VAL = ARKSYNC_HEADER_SIZE;

function writeBe32(buf: Uint8Array, offset: number, val: number): void {
  buf[offset] = (val >>> 24) & 0xff;
  buf[offset + 1] = (val >>> 16) & 0xff;
  buf[offset + 2] = (val >>> 8) & 0xff;
  buf[offset + 3] = val & 0xff;
}
