import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

const TLV_LEN = 16;

interface StoredKeyJson {
  pubB64: string;
  priB64: string;
}

export class HdcCrypto {
  private readonly filesDir: string;
  private readonly b64 = new util.Base64Helper();
  private readonly encoder = new util.TextEncoder();
  private readonly decoder = util.TextDecoder.create('utf-8');

  constructor(filesDir: string) {
    this.filesDir = filesDir;
  }

  public strToBytes(text: string): Uint8Array {
    return this.encoder.encodeInto(text);
  }

  public bytesToStr(bytes: Uint8Array): string {
    return this.decoder.decodeToString(bytes);
  }

  public toBase64(bytes: Uint8Array): string {
    return this.b64.encodeToStringSync(bytes);
  }

  public fromBase64(text: string): Uint8Array {
    return this.b64.decodeSync(text);
  }

  public buildTlv(tag: string, value: string): string {
    const paddedTag = tag.padEnd(TLV_LEN, ' ');
    const paddedLen = String(value.length).padEnd(TLV_LEN, ' ');
    return `${paddedTag}${paddedLen}${value}`;
  }

  public parseTlv(raw: string): Map<string, string> {
    const result = new Map<string, string>();
    let offset = 0;
    while (offset + TLV_LEN * 2 <= raw.length) {
      const tag = raw.slice(offset, offset + TLV_LEN).trim();
      const lenStr = raw.slice(offset + TLV_LEN, offset + TLV_LEN * 2).trim();
      const len = Number(lenStr);
      offset += TLV_LEN * 2;
      if (!Number.isFinite(len) || len < 0 || offset + len > raw.length) {
        break;
      }
      result.set(tag, raw.slice(offset, offset + len));
      offset += len;
    }
    return result;
  }

  public formatPublicKeyPem(spkiDer: Uint8Array): string {
    const rawB64 = this.toBase64(spkiDer);
    const lines: string[] = ['-----BEGIN PUBLIC KEY-----'];
    for (let i = 0; i < rawB64.length; i += 64) {
      lines.push(rawB64.slice(i, i + 64));
    }
    lines.push('-----END PUBLIC KEY-----');
    return `${lines.join('\n')}\n`;
  }

  public async loadOrCreateKeyPair(emit: (msg: string) => void): Promise<cryptoFramework.KeyPair> {
    const keyPath = `${this.filesDir}/hdc_rsa3072.json`;
    let generator: cryptoFramework.AsyKeyGenerator;
    try {
      // @SuppressWarnings syscap
      generator = cryptoFramework.createAsyKeyGenerator('RSA3072|PRIMES_2');
    } catch (err) {
      throw new Error(`初始化 RSA-3072 生成器失败: ${String(err)}`);
    }

    try {
      if (fileIo.accessSync(keyPath)) {
        const text = fileIo.readTextSync(keyPath);
        const saved = JSON.parse(text) as StoredKeyJson;
        const pubBlob: cryptoFramework.DataBlob = { data: this.fromBase64(saved.pubB64) };
        const priBlob: cryptoFramework.DataBlob = { data: this.fromBase64(saved.priB64) };
        // @SuppressWarnings syscap
        const loaded = await generator.convertKey(pubBlob, priBlob);
        emit(`已复用持久化 RSA-3072 密钥对 (keyFile=${text.length}B)`);
        return loaded;
      }
    } catch (err) {
      emit(`读取缓存密钥失败，将重新生成: ${JSON.stringify(err)}`);
    }

    try {
      // @SuppressWarnings syscap
      const pair = await generator.generateKeyPair();
      // @SuppressWarnings syscap
      const pubDer = pair.pubKey.getEncoded().data;
      // @SuppressWarnings syscap
      const priDer = pair.priKey.getEncoded().data;
      const payload: StoredKeyJson = {
        pubB64: this.toBase64(pubDer),
        priB64: this.toBase64(priDer)
      };
      const file = fileIo.openSync(
        keyPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
      );
      try {
        fileIo.writeSync(file.fd, JSON.stringify(payload));
      } finally {
        fileIo.closeSync(file);
      }
      emit(`已生成并持久化新的 RSA-3072 密钥对 (SPKI DER=${pubDer.length}B)`);
      return pair;
    } catch (err) {
      throw new Error(`生成或持久化 RSA-3072 密钥对失败: ${String(err)}`);
    }
  }

  public async signTokenRsaPssSha512Base64(
    priKey: cryptoFramework.PriKey,
    tokenBytes: Uint8Array
  ): Promise<string> {
    try {
      // @SuppressWarnings syscap
      const signer = cryptoFramework.createSign('RSA3072|PSS|SHA512|MGF1_SHA512');
      // @SuppressWarnings syscap
      signer.setSignSpec(cryptoFramework.SignSpecItem.PSS_SALT_LEN_NUM, 64);
      // @SuppressWarnings syscap
      await signer.init(priKey);
      // @SuppressWarnings syscap
      const sigBlob = await signer.sign({ data: tokenBytes });
      return this.toBase64(sigBlob.data);
    } catch (err) {
      throw new Error(`RSA-PSS-SHA512 签名失败: ${String(err)}`);
    }
  }
}
