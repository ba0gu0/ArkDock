import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

// X.509 SubjectPublicKeyInfo DER header for uncompressed P-256 (prime256v1) 65-byte public key
const P256_SPKI_HEADER: Array<number> = [
  0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86,
  0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
  0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03,
  0x42, 0x00
];

export interface EphemeralEcdhKeyPair {
  priKey: cryptoFramework.PriKey;
  pubUncompressedHex: string;
}

export interface PinPairDerivations {
  pinProofHex: string;
  phoneProofHex: string;
  lanPairKeyHex: string;
}

export class LanPairCrypto {
  static bytesToHex(bytes: Uint8Array): string {
    const hexChars = '0123456789abcdef';
    let out = '';
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i];
      out += hexChars.charAt((b >>> 4) & 0x0f) + hexChars.charAt(b & 0x0f);
    }
    return out;
  }

  static hexToBytes(hex: string): Uint8Array | null {
    const clean = hex.trim().toLowerCase();
    if (clean.length === 0 || (clean.length % 2) !== 0) {
      return null;
    }
    const out = new Uint8Array(clean.length / 2);
    for (let i = 0; i < out.length; i++) {
      const hi = parseInt(clean.charAt(i * 2), 16);
      const lo = parseInt(clean.charAt(i * 2 + 1), 16);
      if (Number.isNaN(hi) || Number.isNaN(lo)) {
        return null;
      }
      out[i] = (hi << 4) | lo;
    }
    return out;
  }

  static constantTimeEqual(a: string, b: string): boolean {
    if (a.length !== b.length) {
      return false;
    }
    let diff = 0;
    for (let i = 0; i < a.length; i++) {
      diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
    }
    return diff === 0;
  }

  static async randomBytes(len: number): Promise<Uint8Array> {
    try {
      // @SuppressWarnings syscap
      const rand = cryptoFramework.createRandom();
      // @SuppressWarnings syscap
      const blob = await rand.generateRandom(len);
      return blob.data;
    } catch (err) {
      throw new Error(`生成随机数失败: ${String(err)}`);
    }
  }

  static async randomHex(byteLen: number): Promise<string> {
    const bytes = await LanPairCrypto.randomBytes(byteLen);
    return LanPairCrypto.bytesToHex(bytes);
  }

  static async generatePin6(): Promise<string> {
    const bytes = await LanPairCrypto.randomBytes(4);
    const num = (
      ((bytes[0] << 24) >>> 0) |
      ((bytes[1] << 16) >>> 0) |
      ((bytes[2] << 8) >>> 0) |
      (bytes[3] >>> 0)
    ) >>> 0;
    return String(100000 + (num % 900000));
  }

  static async generateEcdhKeyPair(): Promise<EphemeralEcdhKeyPair> {
    try {
      // @SuppressWarnings syscap
      const gen = cryptoFramework.createAsyKeyGenerator('ECC256');
      // @SuppressWarnings syscap
      const kp = await gen.generateKeyPair();
      // @SuppressWarnings syscap
      const spki = kp.pubKey.getEncoded().data;
      if (spki.length < 65 || spki[spki.length - 65] !== 0x04) {
        throw new Error(`ECC256 SPKI 公钥格式异常 (len=${spki.length})`);
      }
      const uncompressed = spki.slice(spki.length - 65);
      // @SuppressWarnings syscap
      return {
        priKey: kp.priKey,
        pubUncompressedHex: LanPairCrypto.bytesToHex(uncompressed)
      };
    } catch (err) {
      throw new Error(`生成 ECDH 密钥对失败: ${String(err)}`);
    }
  }

  static async computeEcdhSharedSecret(
    priKey: cryptoFramework.PriKey,
    peerPubUncompressedHex: string
  ): Promise<Uint8Array> {
    const peerPub = LanPairCrypto.hexToBytes(peerPubUncompressedHex);
    if (!peerPub || peerPub.length !== 65 || peerPub[0] !== 0x04) {
      throw new Error('对端 P-256 公钥格式无效（需要 65 字节非压缩点）');
    }
    const spki = new Uint8Array(P256_SPKI_HEADER.length + 65);
    for (let i = 0; i < P256_SPKI_HEADER.length; i++) {
      spki[i] = P256_SPKI_HEADER[i];
    }
    spki.set(peerPub, P256_SPKI_HEADER.length);
    try {
      // @SuppressWarnings syscap
      const gen = cryptoFramework.createAsyKeyGenerator('ECC256');
      // @SuppressWarnings syscap
      const peerPair = await gen.convertKey({ data: spki }, null);
      // @SuppressWarnings syscap
      const agreement = cryptoFramework.createKeyAgreement('ECC256');
      // @SuppressWarnings syscap
      const secretBlob = await agreement.generateSecret(priKey, peerPair.pubKey);
      return secretBlob.data;
    } catch (err) {
      throw new Error(`计算 ECDH 共享密钥失败: ${String(err)}`);
    }
  }

  static async hmacSha256Bytes(keyBytes: Uint8Array, message: string): Promise<Uint8Array> {
    try {
      // @SuppressWarnings syscap
      const symKeyGen = cryptoFramework.createSymKeyGenerator('HMAC');
      // @SuppressWarnings syscap
      const symKey = await symKeyGen.convertKey({ data: keyBytes });
      // @SuppressWarnings syscap
      const mac = cryptoFramework.createMac('SHA256');
      // @SuppressWarnings syscap
      await mac.init(symKey);
      const encoder = new util.TextEncoder();
      const msgBytes = encoder.encodeInto(message);
      // @SuppressWarnings syscap
      await mac.update({ data: msgBytes });
      // @SuppressWarnings syscap
      const out = await mac.doFinal();
      return out.data;
    } catch (err) {
      throw new Error(`HMAC-SHA256 计算失败: ${String(err)}`);
    }
  }

  static async hmacSha256Hex(keyBytes: Uint8Array, message: string): Promise<string> {
    const out = await LanPairCrypto.hmacSha256Bytes(keyBytes, message);
    return LanPairCrypto.bytesToHex(out);
  }

  static async derivePinPairSecrets(
    priKey: cryptoFramework.PriKey,
    pcPubHex: string,
    pin6: string,
    saltHex: string
  ): Promise<PinPairDerivations> {
    const sharedSecret = await LanPairCrypto.computeEcdhSharedSecret(priKey, pcPubHex);
    const pinProofHex = await LanPairCrypto.hmacSha256Hex(sharedSecret, `ARKDOCK_PIN_PROOF:${pin6}:${saltHex}`);
    const phoneProofHex = await LanPairCrypto.hmacSha256Hex(sharedSecret, `ARKDOCK_PHONE_PROOF:${pin6}:${saltHex}`);
    const lanPairKeyHex = await LanPairCrypto.hmacSha256Hex(sharedSecret, `ARKDOCK_PAIR_KEY:${pin6}:${saltHex}`);
    return { pinProofHex, phoneProofHex, lanPairKeyHex };
  }

  static async computeHandshakeHmac(
    lanPairKeyHex: string,
    pcNonce: string,
    deviceUdid: string,
    phoneNonce: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('lanPairKey 长度无效');
    }
    return await LanPairCrypto.hmacSha256Hex(
      keyBytes,
      `ARKDOCK_HANDSHAKE:${pcNonce}:${deviceUdid}:${phoneNonce}`
    );
  }

  static async computePullHmac(
    lanPairKeyHex: string,
    deviceUdid: string,
    phoneNonce: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('lanPairKey 长度无效');
    }
    return await LanPairCrypto.hmacSha256Hex(
      keyBytes,
      `ARKDOCK_PULL:${deviceUdid}:${phoneNonce}`
    );
  }

  static async computeQrReconnectHmac(
    lanPairKeyHex: string,
    deviceUdid: string,
    qrToken: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('lanPairKey 长度无效');
    }
    return await LanPairCrypto.hmacSha256Hex(
      keyBytes,
      `ARKDOCK_QR_RECONNECT:${deviceUdid}:${qrToken}`
    );
  }

  static async computeQrPcProofHmac(
    lanPairKeyHex: string,
    deviceUdid: string,
    qrToken: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('lanPairKey 长度无效');
    }
    return await LanPairCrypto.hmacSha256Hex(
      keyBytes,
      `ARKDOCK_QR_PC_OK:${deviceUdid}:${qrToken}`
    );
  }

  static async computeHapPullHmac(
    lanPairKeyHex: string,
    deviceUdid: string,
    transferId: string,
    nonce: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('lanPairKey 长度无效');
    }
    return await LanPairCrypto.hmacSha256Hex(
      keyBytes,
      `ARKDOCK_HAP_PULL:${deviceUdid}:${transferId}:${nonce}`
    );
  }

  static async computeHapAckHmac(
    lanPairKeyHex: string,
    deviceUdid: string,
    transferId: string,
    nonce: string,
    status: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('lanPairKey 长度无效');
    }
    return await LanPairCrypto.hmacSha256Hex(
      keyBytes,
      `ARKDOCK_HAP_ACK:${deviceUdid}:${transferId}:${nonce}:${status}`
    );
  }

  static async openEncryptedEnvelope(
    lanPairKeyHex: string,
    sessionNonce: string,
    ivB64: string,
    ctB64: string,
    tagB64: string
  ): Promise<string> {
    const keyBytes = LanPairCrypto.hexToBytes(lanPairKeyHex);
    if (!keyBytes || keyBytes.length !== 32) {
      throw new Error('本机未配置有效的 lanPairKey');
    }
    const sessionKey = await LanPairCrypto.hmacSha256Bytes(keyBytes, `ARKDOCK_SESSION:${sessionNonce}`);
    try {
      const b64 = new util.Base64Helper();
      const iv = b64.decodeSync(ivB64);
      const ct = b64.decodeSync(ctB64);
      const tag = b64.decodeSync(tagB64);
      if (iv.length !== 12 || tag.length !== 16) {
        throw new Error('AES-GCM IV 或认证标签长度无效');
      }
      const encoder = new util.TextEncoder();
      const aad = encoder.encodeInto(sessionNonce);
      // @SuppressWarnings syscap
      const symKeyGen = cryptoFramework.createSymKeyGenerator('AES256');
      // @SuppressWarnings syscap
      const symKey = await symKeyGen.convertKey({ data: sessionKey });
      // @SuppressWarnings syscap
      const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
      const gcmParams: cryptoFramework.GcmParamsSpec = {
        algName: 'GcmParamsSpec',
        iv: { data: iv },
        aad: { data: aad },
        authTag: { data: tag }
      };
      // @SuppressWarnings syscap
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, gcmParams);
      // @SuppressWarnings syscap
      const plainBlob = await cipher.doFinal({ data: ct });
      const decoder = util.TextDecoder.create('utf-8');
      return decoder.decodeToString(plainBlob.data);
    } catch (err) {
      throw new Error(`AES-GCM 解密校验失败: ${String(err)}`);
    }
  }
}
