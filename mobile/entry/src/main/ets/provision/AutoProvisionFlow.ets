/**
 * [INPUT]: 依赖 @kit.CoreFileKit、@kit.ArkTS、@kit.PerformanceAnalysisKit、CredentialStore、OAuthClient、ProvisionApiAdapter 与 ProvisionTypes
 * [OUTPUT]: 导出 AutoProvisionFlow（实现 ProvisionProvider），编排 OAuth 缓存 -> 首张 .cer 申请/复用 -> 基于证书签发 .p7b -> 强校验入库全流程
 * [POS]: poc/poc1-hdc-connect 自动签发流程总编排器，输出可直接喂给 T2.2+T2.1+T1.2 重签安装流水线的 SigningMaterial
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CredentialStore } from './CredentialStore';
import { InteractiveAuthHandler, OAuthClient } from './OAuthClient';
import { OAuthTokenStore } from './OAuthTokenStore';
import { AccountStatusInfo, ProvisionApiAdapter } from './ProvisionApiAdapter';
import {
  ArtifactImportResult,
  EvaluatedProfile,
  GenCsrResult,
  ProvisionProvider,
  SigningMaterial,
  VaultSnapshot
} from './ProvisionTypes';

const DOMAIN = 0xD001;
const TAG = 'ArkDockAutoProvision';
const DEFAULT_RENEWAL_THRESHOLD_DAYS = 14;
const SECONDS_PER_DAY = 86400;

export type ProvisionStage =
  | 'oauth_token'
  | 'account_check'
  | 'local_key_csr'
  | 'first_debug_cert'
  | 'device_register'
  | 'issue_p7b_profile'
  | 'resolve_material';

export interface ProvisionStepEvent {
  stage: ProvisionStage;
  status: 'running' | 'reused' | 'done' | 'failed';
  detail: string;
}

export interface AutoProvisionAppRequest {
  /** 派生后的目标应用包名，例如 dev.arkdock.u1.clashh */
  bundleName: string;
  /** 应用展示名，用于在云端创建/标识 Profile */
  appName: string;
  /** 目标真机 64 位 UDID（可由 T1.2 bm get --udid 自动获取） */
  deviceUdid: string;
  /** 设备展示名 */
  deviceName?: string;
  /** 首次申请调试证书时的展示名称 */
  certName?: string;
  /** 证书或 Profile 距过期不足该天数时触发自动续签（默认 14 天） */
  renewalThresholdDays?: number;
  /** 强制重新向云端签发 .p7b（忽略本地已有缓存） */
  forceReissueProfile?: boolean;
  /** 当本地无有效 Token 且无法静默刷新时的交互式授权回调 */
  onNeedInteractiveAuth?: InteractiveAuthHandler;
}

export interface AutoProvisionAppResult {
  ok: boolean;
  reusedCert: boolean;
  reusedProfile: boolean;
  account: AccountStatusInfo | null;
  material: SigningMaterial | null;
  snapshot: VaultSnapshot | null;
  events: ProvisionStepEvent[];
  error: string;
}

export class AutoProvisionFlow implements ProvisionProvider {
  public readonly id: string = 'auto_oauth_provision_flow';
  public readonly displayName: string = '全自动 OAuth 凭据与单证书多 Profile 签发流';

  private readonly store: CredentialStore;
  private readonly oauthClient: OAuthClient;
  private readonly adapter: ProvisionApiAdapter;
  private readonly b64 = new util.Base64Helper();

  constructor(
    store: CredentialStore,
    oauthClient: OAuthClient,
    adapter: ProvisionApiAdapter
  ) {
    this.store = store;
    this.oauthClient = oauthClient;
    this.adapter = adapter;
  }

  public getStore(): CredentialStore {
    return this.store;
  }

  public getOAuthClient(): OAuthClient {
    return this.oauthClient;
  }

  public getAdapter(): ProvisionApiAdapter {
    return this.adapter;
  }

  // ==========================================================================
  // ProvisionProvider 基础能力透传
  // ==========================================================================

  public async prepareLocalKeyAndCsr(overwrite: boolean = false): Promise<GenCsrResult> {
    return this.store.prepareLocalKeyAndCsr(overwrite);
  }

  public saveDeviceUdid(udid: string): void {
    this.store.saveDeviceUdid(udid);
  }

  public async importArtifact(filePath: string, sourceName: string): Promise<ArtifactImportResult> {
    return this.store.importArtifact(filePath, sourceName);
  }

  public async getVaultSnapshot(deviceUdidOverride?: string): Promise<VaultSnapshot> {
    return this.store.getVaultSnapshot(deviceUdidOverride);
  }

  public async resolveSigningMaterial(bundleName: string): Promise<SigningMaterial | null> {
    return this.store.resolveSigningMaterial(bundleName);
  }

  // ==========================================================================
  // 临时文件写入与有效期判定辅助
  // ==========================================================================

  private writeBytesFile(path: string, bytes: Uint8Array): void {
    const f = fileIo.openSync(
      path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.writeSync(f.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
    } finally {
      fileIo.closeSync(f);
    }
  }

  private writeTextFile(path: string, text: string): void {
    const f = fileIo.openSync(
      path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.writeSync(f.fd, text);
    } finally {
      fileIo.closeSync(f);
    }
  }

  private removeQuietly(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (_) {
      // 忽略清理异常
    }
  }

  private remainingDaysUntil(notAfterEpochSec: number): number {
    if (notAfterEpochSec <= 0) {
      return 0;
    }
    const nowSec = Math.floor(Date.now() / 1000);
    return Math.floor((notAfterEpochSec - nowSec) / SECONDS_PER_DAY);
  }

  // ==========================================================================
  // 全自动 6 阶段主状态机：Token -> 账号 -> .p12/.csr -> 首张 .cer -> 设备 -> .p7b
  // ==========================================================================

  public async provisionForApp(
    req: AutoProvisionAppRequest,
    onProgress?: (ev: ProvisionStepEvent) => void
  ): Promise<AutoProvisionAppResult> {
    const events: ProvisionStepEvent[] = [];
    const emit = (stage: ProvisionStage, status: 'running' | 'reused' | 'done' | 'failed', detail: string): void => {
      const ev: ProvisionStepEvent = { stage, status, detail };
      events.push(ev);
      hilog.info(DOMAIN, TAG, '[%{public}s][%{public}s] %{public}s', stage, status, detail);
      if (onProgress) {
        onProgress(ev);
      }
    };

    const thresholdDays = req.renewalThresholdDays ?? DEFAULT_RENEWAL_THRESHOLD_DAYS;
    const cleanUdid = req.deviceUdid.trim().toUpperCase();
    const cleanBundle = req.bundleName.trim();
    let account: AccountStatusInfo | null = null;
    let reusedCert = false;
    let reusedProfile = false;

    try {
      if (cleanBundle.length === 0) {
        throw new Error('目标 bundleName 不能为空');
      }
      if (cleanUdid.length < 16) {
        throw new Error('目标设备 UDID 无效，请先通过本机 HDC 执行 bm get --udid 获取');
      }
      this.store.saveDeviceUdid(cleanUdid);

      // ----------------------------------------------------------------------
      // Stage 1: OAuth Token 缓存检查 / 自动刷新 / 交互式登录
      // ----------------------------------------------------------------------
      emit('oauth_token', 'running', '检查本地 OAuth Token 缓存与有效性...');
      const tokenRec = await this.oauthClient.ensureValidToken(req.onNeedInteractiveAuth);
      const masked = OAuthTokenStore.maskSecret(tokenRec.accessToken);
      emit('oauth_token', 'done', `OAuth Token 就绪 (${masked})`);

      // ----------------------------------------------------------------------
      // Stage 2: 账号与实名状态校验
      // ----------------------------------------------------------------------
      emit('account_check', 'running', `通过 ${this.adapter.name} 查询账号与实名状态...`);
      account = await this.adapter.queryAccountStatus(tokenRec.accessToken);
      this.oauthClient.getTokenStore().updateAccountMeta(account.accountId, account.realNameVerified);
      if (!account.realNameVerified) {
        throw new Error('当前开发者账号尚未完成实名认证，无法签发 365 天正式调试证书');
      }
      emit(
        'account_check',
        'done',
        `账号已实名 (${account.accountType}, 证书已用 ${account.certQuotaUsed}/${account.certQuotaLimit})`
      );

      // ----------------------------------------------------------------------
      // Stage 3: 本地零 JVM 生成/复用 ECDSA P-256 .p12 + .csr
      // ----------------------------------------------------------------------
      emit('local_key_csr', 'running', '准备本地 ECDSA P-256 .p12 私钥与 .csr...');
      const csrRes = await this.store.prepareLocalKeyAndCsr(false);
      if (!csrRes.ok) {
        throw new Error(`本地密钥/CSR 准备失败: ${csrRes.error}`);
      }
      emit(
        'local_key_csr',
        csrRes.reusedExisting ? 'reused' : 'done',
        `${csrRes.reusedExisting ? '复用已有' : '新生成'} .p12/.csr (${csrRes.elapsedMs}ms, fp=${csrRes.pubKeySha256.slice(0, 12)}...)`
      );

      // ----------------------------------------------------------------------
      // Stage 4: 申请或复用第一张调试证书 .cer（单证书复用池，不重复占满 3 个槽位）
      // ----------------------------------------------------------------------
      let snapshot = await this.store.getVaultSnapshot(cleanUdid);
      let meta = this.store.loadMeta();
      const certRemainDays = snapshot.certInfo ? this.remainingDaysUntil(snapshot.certInfo.notAfterEpoch) : 0;
      const localCertUsable =
        snapshot.hasCert &&
        snapshot.certInfo !== null &&
        snapshot.certInfo.ok &&
        snapshot.certInfo.isValidChain &&
        snapshot.certInfo.matchesKeystore &&
        certRemainDays > thresholdDays;

      if (localCertUsable) {
        reusedCert = true;
        emit(
          'first_debug_cert',
          'reused',
          `复用本地首张调试证书 .cer（剩余 ${certRemainDays} 天，与 .p12 私钥匹配，remoteCertId=${meta.remoteCertId || 'local'}）`
        );
      } else {
        emit('first_debug_cert', 'running', '本地无匹配有效 .cer，向云端申请第一张调试证书...');
        const remoteCerts = await this.adapter.listRemoteDebugCerts(tokenRec.accessToken);
        const certName = req.certName ?? `ArkDock_Debug_${cleanUdid.slice(0, 6)}`;
        const issuedCert = await this.adapter.issueDebugCertificate(tokenRec.accessToken, {
          csrPem: csrRes.csrPem,
          pubKeySha256: csrRes.pubKeySha256,
          certName
        });

        const tmpCerPath = `${this.store.getCredsDir()}/tmp_issued_${Date.now()}.cer`;
        try {
          if (issuedCert.certPem.trim().length > 0) {
            this.writeTextFile(tmpCerPath, issuedCert.certPem);
          } else if (issuedCert.certBase64.trim().length > 0) {
            this.writeBytesFile(tmpCerPath, this.b64.decodeSync(issuedCert.certBase64.trim()));
          } else {
            throw new Error('云端返回的 IssueDebugCertResponse 同时缺少 certPem 与 certBase64');
          }

          const certImport = await this.store.importArtifact(tmpCerPath, `${certName}.cer`);
          if (!certImport.ok) {
            throw new Error(`云端签发的 .cer 未通过本地密码学校验: ${certImport.error} ${certImport.warnings.join('; ')}`);
          }
          this.store.saveRemoteBindings(issuedCert.certId, undefined);
          meta = this.store.loadMeta();
          emit(
            'first_debug_cert',
            'done',
            `已签发并校验首张调试证书 certId=${issuedCert.certId} (原云端调试证书数=${remoteCerts.length})：${certImport.summary}`
          );
        } finally {
          this.removeQuietly(tmpCerPath);
        }
      }

      // ----------------------------------------------------------------------
      // Stage 5: 确保当前手机 UDID 已注册至开发者调试设备列表
      // ----------------------------------------------------------------------
      let remoteDeviceId = meta.remoteDeviceId;
      if (remoteDeviceId.length > 0) {
        emit('device_register', 'reused', `复用已登记调试设备 deviceId=${remoteDeviceId} (${cleanUdid.slice(0, 10)}...)`);
      } else {
        emit('device_register', 'running', `校验/注册本机调试设备 UDID=${cleanUdid.slice(0, 10)}...`);
        const dev = await this.adapter.ensureDeviceRegistered(
          tokenRec.accessToken,
          cleanUdid,
          req.deviceName ?? `ArkDock_Device_${cleanUdid.slice(0, 6)}`
        );
        remoteDeviceId = dev.deviceId;
        this.store.saveRemoteBindings(undefined, remoteDeviceId);
        emit('device_register', 'done', `设备登记完成 deviceId=${remoteDeviceId}`);
      }

      // ----------------------------------------------------------------------
      // Stage 6: 基于首张调试证书 + 设备 UDID + bundleName 签发或复用 .p7b
      // ----------------------------------------------------------------------
      snapshot = await this.store.getVaultSnapshot(cleanUdid);
      const existingProf: EvaluatedProfile | undefined = snapshot.profiles.find(
        (p: EvaluatedProfile) => p.bundleName === cleanBundle
      );
      const profRemainDays = existingProf ? this.remainingDaysUntil(existingProf.info.notAfterEpoch) : 0;
      const localProfUsable =
        !req.forceReissueProfile &&
        existingProf !== undefined &&
        existingProf.info.ok &&
        existingProf.info.signatureValid &&
        existingProf.info.matchesCert &&
        existingProf.containsDeviceUdid &&
        profRemainDays > thresholdDays;

      if (localProfUsable) {
        reusedProfile = true;
        emit(
          'issue_p7b_profile',
          'reused',
          `复用本地有效 .p7b (bundle=${cleanBundle}, 剩余 ${profRemainDays} 天, 已含本机 UDID)`
        );
      } else {
        emit('issue_p7b_profile', 'running', `基于首张调试证书签发 .p7b (bundle=${cleanBundle})...`);
        const certFp = snapshot.certInfo?.pubKeySha256 || csrRes.pubKeySha256;
        const issuedProf = await this.adapter.issueDebugProfile(tokenRec.accessToken, {
          bundleName: cleanBundle,
          appName: req.appName,
          certId: meta.remoteCertId,
          certPubKeySha256: certFp,
          deviceId: remoteDeviceId,
          deviceUdid: cleanUdid
        });

        const tmpP7bPath = `${this.store.getCredsDir()}/tmp_issued_${Date.now()}.p7b`;
        try {
          if (issuedProf.p7bBytes && issuedProf.p7bBytes.byteLength > 0) {
            this.writeBytesFile(tmpP7bPath, issuedProf.p7bBytes);
          } else if (issuedProf.p7bBase64 && issuedProf.p7bBase64.trim().length > 0) {
            this.writeBytesFile(tmpP7bPath, this.b64.decodeSync(issuedProf.p7bBase64.trim()));
          } else {
            throw new Error('云端返回的 IssueDebugProfileResponse 同时缺少 p7bBytes 与 p7bBase64');
          }

          const profImport = await this.store.importArtifact(tmpP7bPath, `${cleanBundle}.p7b`);
          if (!profImport.ok || !profImport.profileInfo) {
            throw new Error(`云端签发的 .p7b 解析失败: ${profImport.error}`);
          }
          if (!profImport.profileInfo.signatureValid) {
            throw new Error('云端签发的 .p7b 未通过 PKCS#7 签名校验');
          }
          if (profImport.profileInfo.checkedCert && !profImport.profileInfo.matchesCert) {
            throw new Error('云端签发的 .p7b 与本地调试证书公钥不匹配');
          }
          emit(
            'issue_p7b_profile',
            'done',
            `已签发并验签 .p7b (profileId=${issuedProf.profileId})：${profImport.summary}`
          );
        } finally {
          this.removeQuietly(tmpP7bPath);
        }
      }

      // ----------------------------------------------------------------------
      // Stage 7: 解析最终 SigningMaterial，直接交付 T2.2 + T2.1 + T1.2 重签安装流水线
      // ----------------------------------------------------------------------
      emit('resolve_material', 'running', `组装 ${cleanBundle} 重签材料...`);
      const material = await this.store.resolveSigningMaterial(cleanBundle);
      const finalSnapshot = await this.store.getVaultSnapshot(cleanUdid);
      if (material === null) {
        throw new Error(`凭据组装失败：未找到 ${cleanBundle} 对应的完整 .p12/.cer/.p7b`);
      }
      emit('resolve_material', 'done', `重签材料已就绪：bundle=${material.bundleName}`);

      return {
        ok: true,
        reusedCert,
        reusedProfile,
        account,
        material,
        snapshot: finalSnapshot,
        events,
        error: ''
      };
    } catch (err) {
      const msg = err instanceof Error ? err.message : JSON.stringify(err);
      const lastStage: ProvisionStage = events.length > 0 ? events[events.length - 1].stage : 'oauth_token';
      emit(lastStage, 'failed', msg);
      return {
        ok: false,
        reusedCert,
        reusedProfile,
        account,
        material: null,
        snapshot: null,
        events,
        error: msg
      };
    }
  }
}
