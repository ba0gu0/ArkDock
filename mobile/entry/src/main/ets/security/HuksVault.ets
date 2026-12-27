import { huks } from '@kit.UniversalKeystoreKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

const KEY_ALIAS_PREFIX = 'arkdock_vault_aes256_';
const GCM_NONCE_LEN = 12;
const GCM_AAD = new Uint8Array([65, 114, 107, 68, 111, 99, 107, 86, 97, 117, 108, 116]); // "ArkDockVault"

interface SealedEnvelope {
  v: number;
  nonceB64: string;
  cipherB64: string;
}

export class HuksVault {
  static keyAliasForUser(userId: string): string {
    return `${KEY_ALIAS_PREFIX}${userId}`;
  }

  static async ensureUserKey(userId: string): Promise<void> {
    const alias = HuksVault.keyAliasForUser(userId);
    const properties: Array<huks.HuksParam> = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      {
        tag: huks.HuksTag.HUKS_TAG_PURPOSE,
        value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT
      },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE }
    ];
    try {
      const exists = await huks.isKeyItemExist(alias, { properties: [] });
      if (!exists) {
        await huks.generateKeyItem(alias, { properties });
      }
    } catch {
      try {
        await huks.generateKeyItem(alias, { properties });
      } catch (err) {
        console.error(`[HuksVault] generateKeyItem failed: ${String(err)}`);
      }
    }
  }

  static async deleteUserKey(userId: string): Promise<void> {
    const alias = HuksVault.keyAliasForUser(userId);
    try {
      await huks.deleteKeyItem(alias, { properties: [] });
    } catch {
      // Key already absent
    }
  }

  private static generateNonce(): Uint8Array {
    const nonce = new Uint8Array(GCM_NONCE_LEN);
    const now = Date.now();
    for (let i = 0; i < GCM_NONCE_LEN; i++) {
      nonce[i] = ((now >> ((i % 4) * 8)) ^ Math.floor(Math.random() * 256)) & 0xff;
    }
    return nonce;
  }

  static async encryptBytes(userId: string, plain: Uint8Array): Promise<string> {
    await HuksVault.ensureUserKey(userId);
    const alias = HuksVault.keyAliasForUser(userId);
    const nonce = HuksVault.generateNonce();
    const initProps: Array<huks.HuksParam> = [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT },
      { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
      { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
      { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
      { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: GCM_AAD }
    ];
    try {
      const handle = (await huks.initSession(alias, { properties: initProps })).handle;
      const fin = await huks.finishSession(handle, { properties: initProps, inData: plain });
      const b64 = new util.Base64Helper();
      const env: SealedEnvelope = {
        v: 1,
        nonceB64: b64.encodeToStringSync(nonce),
        cipherB64: b64.encodeToStringSync(fin.outData ?? new Uint8Array(0))
      };
      return JSON.stringify(env);
    } catch (err) {
      throw new Error(`HUKS 加密失败: ${String(err)}`);
    }
  }

  static async decryptBytes(userId: string, sealedJson: string): Promise<Uint8Array | null> {
    try {
      const env = JSON.parse(sealedJson) as SealedEnvelope;
      const b64 = new util.Base64Helper();
      const nonce = b64.decodeSync(env.nonceB64);
      const cipher = b64.decodeSync(env.cipherB64);
      const alias = HuksVault.keyAliasForUser(userId);
      const initProps: Array<huks.HuksParam> = [
        { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
        { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
        { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT },
        { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
        { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
        { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
        { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: GCM_AAD }
      ];
      const handle = (await huks.initSession(alias, { properties: initProps })).handle;
      const fin = await huks.finishSession(handle, { properties: initProps, inData: cipher });
      return fin.outData ?? null;
    } catch {
      return null;
    }
  }

  static async sealCredentialFile(userId: string, vaultDir: string, name: string, plainB64: string): Promise<boolean> {
    if (!plainB64) {
      return false;
    }
    try {
      try {
        fs.mkdirSync(vaultDir);
      } catch {
        // already exists
      }
      const b64 = new util.Base64Helper();
      const raw = b64.decodeSync(plainB64);
      const sealed = await HuksVault.encryptBytes(userId, raw);
      const path = `${vaultDir}/${name}.huks.json`;
      const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(f.fd, sealed);
      } finally {
        fs.closeSync(f);
      }
      return true;
    } catch {
      return false;
    }
  }

  static async readCredentialFile(userId: string, vaultDir: string, name: string): Promise<Uint8Array | null> {
    try {
      const path = `${vaultDir}/${name}.huks.json`;
      const sealed = fs.readTextSync(path);
      return await HuksVault.decryptBytes(userId, sealed);
    } catch {
      return null;
    }
  }

  static listSealedCredentials(vaultDir: string): Array<string> {
    const names: Array<string> = ['debug_keystore_p12', 'debug_cert_cer', 'debug_profile_p7b'];
    const found: Array<string> = [];
    if (!vaultDir) {
      return found;
    }
    for (let i = 0; i < names.length; i++) {
      const path = `${vaultDir}/${names[i]}.huks.json`;
      try {
        if (fs.accessSync(path)) {
          found.push(names[i]);
        }
      } catch {
        // file absent
      }
    }
    return found;
  }
}
