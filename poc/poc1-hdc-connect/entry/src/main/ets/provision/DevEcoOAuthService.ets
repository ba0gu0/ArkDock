/**
 * [INPUT]: 依赖 @kit.AbilityKit、@kit.CoreFileKit、@kit.PerformanceAnalysisKit 与 libpoc1probe.so 的 deveco* NAPI 导出
 * [OUTPUT]: 导出 DevEcoOAuthService、DevEco/AGC 强类型响应契约及 UDID 提取工具，封装 HarmonyOS 浏览器拉起 + 两段式回环登录 + AGC 证书/配对/UDID 自签与 Picker URI 沙箱导入能力
 * [POS]: poc/poc1-hdc-connect 端内 DevEco OAuth 与 AGC 自动签名服务层，供 DevEcoProvisionApiAdapter、AutoSignPanel 与 EntryAbility 复用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { common, Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import poc1probe from 'libpoc1probe.so';

const DOMAIN = 0xD001;
const TAG = 'ArkDockDevEcoOAuth';

export interface DevEcoOAuthStartResult {
  ok: boolean;
  authUrl: string;
  port: number;
  error: string;
}

export interface DevEcoSessionStatus {
  ok: boolean;
  hasSession: boolean;
  userId: string;
  teamId: string;
  userName: string;
  countryCode: string;
  realName: string;
  loginHost: string;
  agcSignHost: string;
  agcUpsHost: string;
  updatedAtEpoch: number;
  maskedAccessToken: string;
  error: string;
}

export interface DevEcoCertItem {
  id: string;
  certName: string;
  certType: string;
  certObjectId: string;
  expireTime: string;
}

export interface DevEcoCertListResult {
  ok: boolean;
  certList: DevEcoCertItem[];
  error: string;
}

export interface DevEcoDeleteCertResult {
  ok: boolean;
  certId?: string;
  error: string;
}

export interface DevEcoPairKeystoreResult {
  ok: boolean;
  matched: boolean;
  pubKeySha256: string;
  certId: string;
  certName: string;
  certPath: string;
  remoteDebugCertCount: number;
  error: string;
}

export interface DevEcoDeviceItem {
  id: string;
  deviceName: string;
  udid: string;
  deviceType: string;
}

export interface DevEcoDeviceListResult {
  ok: boolean;
  devices: DevEcoDeviceItem[];
  error: string;
}

export interface DevEcoRegisterDeviceResult {
  ok: boolean;
  newlyRegistered?: boolean;
  deviceId?: string;
  deviceName?: string;
  udid?: string;
  error: string;
}

export interface DevEcoIssueCertResult {
  ok: boolean;
  certId?: string;
  certName?: string;
  certPath?: string;
  certPem?: string;
  error: string;
}

export interface DevEcoIssueProfileResult {
  ok: boolean;
  profileId?: string;
  profilePath?: string;
  remoteCleaned?: boolean;
  p7bBase64?: string;
  error: string;
}

export interface DevEcoAutoSignResult {
  ok: boolean;
  userId?: string;
  teamId?: string;
  certId?: string;
  certName?: string;
  certPath?: string;
  certReused?: boolean;
  deviceId?: string;
  deviceUdid?: string;
  deviceNewlyRegistered?: boolean;
  provisionId?: string;
  profilePath?: string;
  remoteProfileCleaned?: boolean;
  bundleName?: string;
  hapBuildType?: string;
  signingProfileType?: string;
  signedHapPath?: string;
  verified?: boolean;
  outputBytes?: number;
  elapsedMs?: number;
  error: string;
}

export interface HapBasicInfoResult {
  ok: boolean;
  bundleName: string;
  hapBuildType: string;
  versionCode: number;
  versionName: string;
  error: string;
}

interface StartLoopbackPayload {
  countryCode: string;
  timeoutSec: number;
}

interface PairKeystorePayload {
  sessionPath: string;
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
  outCerPath: string;
}

interface RegisterDevicePayload {
  sessionPath: string;
  udid: string;
  deviceType: string;
  deviceName: string;
}

interface IssueCertPayload {
  sessionPath: string;
  csrPem: string;
  certName: string;
  outCerPath: string;
}

interface IssueProfilePayload {
  sessionPath: string;
  certId: string;
  deviceId: string;
  bundleName: string;
  outP7bPath: string;
  deleteRemoteAfterDownload: boolean;
}

export interface AutoSignAppParams {
  deviceUdid: string;
  inputHapPath: string;
  outputHapPath?: string;
  newBundleName?: string;
  deviceType?: string;
  deviceName?: string;
  keystoreFile?: string;
  keystorePwd?: string;
  keyAlias?: string;
  keyPwd?: string;
  reuseExistingLocalCert?: boolean;
  deleteRemoteProfileAfterDownload?: boolean;
}

interface AutoSignNativePayload {
  sessionPath: string;
  workDir: string;
  deviceUdid: string;
  deviceType: string;
  deviceName: string;
  inputHapPath: string;
  outputHapPath: string;
  newBundleName: string;
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
  certNamePrefix: string;
  reuseExistingLocalCert: boolean;
  deleteRemoteProfileAfterDownload: boolean;
}

/**
 * 从 `bm get --udid` 输出中提取 HarmonyOS 64 位十六进制系统 UDID。
 */
export function extractUdidFromBmOutput(output: string): string {
  const match = output.match(/[0-9A-Fa-f]{64}/);
  return match ? match[0].toUpperCase() : '';
}

export class DevEcoOAuthService {
  private readonly filesDir: string;
  private readonly credsDir: string;
  private readonly workDir: string;
  private readonly sessionPath: string;

  constructor(filesDir: string) {
    this.filesDir = filesDir;
    this.credsDir = `${filesDir}/creds`;
    this.workDir = `${this.credsDir}/deveco_autosign`;
    this.sessionPath = `${this.credsDir}/deveco_session.json`;
    this.ensureDir(this.credsDir);
    this.ensureDir(this.workDir);
  }

  public getSessionPath(): string {
    return this.sessionPath;
  }

  public getWorkDir(): string {
    return this.workDir;
  }

  public fileExists(filePath: string): boolean {
    if (filePath.trim().length === 0) {
      return false;
    }
    try {
      return fileIo.accessSync(filePath.trim());
    } catch (_) {
      return false;
    }
  }

  /**
   * 将系统 DocumentViewPicker 返回的只读 URI（如 file://docs/...）以异步流式 FD 拷贝到应用沙箱目录。
   */
  public async importPickedFileToSandbox(uri: string, relativePath: string): Promise<string> {
    const cleanRel = relativePath.replace(/^\/+/, '');
    const destPath = `${this.filesDir}/${cleanRel}`;
    const lastSlash = destPath.lastIndexOf('/');
    if (lastSlash > this.filesDir.length) {
      this.ensureDir(destPath.substring(0, lastSlash));
    }

    const srcFile = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    let dstFile: fileIo.File | null = null;
    try {
      dstFile = await fileIo.open(
        destPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
      );
      await fileIo.copyFile(srcFile.fd, dstFile.fd);
    } finally {
      if (dstFile !== null) {
        try {
          fileIo.closeSync(dstFile.fd);
        } catch (_) {
          // 忽略关闭异常
        }
      }
      try {
        fileIo.closeSync(srcFile.fd);
      } catch (_) {
        // 忽略关闭异常
      }
    }
    return destPath;
  }

  private ensureDir(dirPath: string): void {
    try {
      if (!fileIo.accessSync(dirPath)) {
        fileIo.mkdirSync(dirPath);
      }
    } catch (_) {
      // 目录已存在时忽略
    }
  }

  // ==========================================================================
  // 1. 端侧两段式 OAuth 登录（Native 监听 127.0.0.1 -> 拉起系统浏览器 -> 回环接收）
  // ==========================================================================

  public async startAndLoginInBrowser(
    context: common.UIAbilityContext,
    countryCode: string = 'CN',
    timeoutSec: number = 300,
    onProgress?: (msg: string, authUrl?: string, port?: number) => void
  ): Promise<DevEcoSessionStatus> {
    this.ensureDir(this.credsDir);
    const cfg: StartLoopbackPayload = {
      countryCode,
      timeoutSec
    };
    const startRaw = await poc1probe.devecoStartOAuthLoopbackAsync(JSON.stringify(cfg));
    const startRes = JSON.parse(startRaw) as DevEcoOAuthStartResult;
    if (!startRes.ok || startRes.authUrl.length === 0) {
      return {
        ok: false,
        hasSession: false,
        userId: '',
        teamId: '',
        userName: '',
        countryCode,
        realName: '',
        loginHost: '',
        agcSignHost: '',
        agcUpsHost: '',
        updatedAtEpoch: 0,
        maskedAccessToken: '',
        error: startRes.error || '启动本地回环监听失败'
      };
    }

    if (onProgress) {
      onProgress(
        `回环监听已就绪 (127.0.0.1:${startRes.port})，正在拉起系统浏览器完成华为账号授权...`,
        startRes.authUrl,
        startRes.port
      );
    }

    // 先挂起 Native 等待回调，再拉起浏览器，避免极速回调早于 accept/poll
    const waitPromise = poc1probe.devecoAwaitOAuthLoginAsync(this.sessionPath);

    const browserWant: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: startRes.authUrl
    };
    try {
      await context.startAbility(browserWant);
      hilog.info(DOMAIN, TAG, 'System browser launched for DevEco OAuth port=%{public}d', startRes.port);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.warn(DOMAIN, TAG, 'startAbility browser failed: %{public}s', msg);
      if (onProgress) {
        onProgress(
          `未能自动拉起浏览器（${msg}），请复制下方授权链接手动在系统浏览器打开（建议分屏保持本应用活跃）。`,
          startRes.authUrl,
          startRes.port
        );
      }
    }

    const doneRaw = await waitPromise;
    return JSON.parse(doneRaw) as DevEcoSessionStatus;
  }

  public cancelLogin(): void {
    poc1probe.devecoCancelOAuthLogin();
  }

  public getSessionStatus(): DevEcoSessionStatus {
    const raw = poc1probe.devecoGetSessionStatus(this.sessionPath);
    return JSON.parse(raw) as DevEcoSessionStatus;
  }

  public async refreshSession(): Promise<DevEcoSessionStatus> {
    const raw = await poc1probe.devecoRefreshSessionAsync(this.sessionPath);
    return JSON.parse(raw) as DevEcoSessionStatus;
  }

  // ==========================================================================
  // 2. AGC 调试证书查询 / 删除 / 已有 .p12 公钥配对 / 设备与 Profile 操作
  // ==========================================================================

  public async listCerts(): Promise<DevEcoCertListResult> {
    const raw = await poc1probe.devecoListCertsAsync(this.sessionPath);
    return JSON.parse(raw) as DevEcoCertListResult;
  }

  public async deleteCert(certId: string): Promise<DevEcoDeleteCertResult> {
    const raw = await poc1probe.devecoDeleteCertAsync(this.sessionPath, certId);
    return JSON.parse(raw) as DevEcoDeleteCertResult;
  }

  public async pairLocalKeystore(
    keystoreFile: string,
    keystorePwd: string,
    keyAlias: string = 'debugkey',
    keyPwd: string = '',
    outCerPath?: string
  ): Promise<DevEcoPairKeystoreResult> {
    const targetCer = outCerPath && outCerPath.length > 0 ? outCerPath : `${this.workDir}/arkdock_debug.cer`;
    const payload: PairKeystorePayload = {
      sessionPath: this.sessionPath,
      keystoreFile,
      keystorePwd,
      keyAlias,
      keyPwd: keyPwd.length > 0 ? keyPwd : keystorePwd,
      outCerPath: targetCer
    };
    const raw = await poc1probe.devecoPairKeystoreAsync(JSON.stringify(payload));
    return JSON.parse(raw) as DevEcoPairKeystoreResult;
  }

  public async listDevices(): Promise<DevEcoDeviceListResult> {
    const raw = await poc1probe.devecoListDevicesAsync(this.sessionPath);
    return JSON.parse(raw) as DevEcoDeviceListResult;
  }

  public async registerDevice(
    udid: string,
    deviceName: string,
    deviceType: string = 'phone'
  ): Promise<DevEcoRegisterDeviceResult> {
    const payload: RegisterDevicePayload = {
      sessionPath: this.sessionPath,
      udid,
      deviceType,
      deviceName
    };
    const raw = await poc1probe.devecoRegisterDeviceAsync(JSON.stringify(payload));
    return JSON.parse(raw) as DevEcoRegisterDeviceResult;
  }

  public async issueDebugCert(
    csrPem: string,
    certName: string,
    outCerPath: string
  ): Promise<DevEcoIssueCertResult> {
    const payload: IssueCertPayload = {
      sessionPath: this.sessionPath,
      csrPem,
      certName,
      outCerPath
    };
    const raw = await poc1probe.devecoIssueDebugCertAsync(JSON.stringify(payload));
    return JSON.parse(raw) as DevEcoIssueCertResult;
  }

  public async issueDebugProfile(
    certId: string,
    deviceId: string,
    bundleName: string,
    outP7bPath: string,
    deleteRemoteAfterDownload: boolean = true
  ): Promise<DevEcoIssueProfileResult> {
    const payload: IssueProfilePayload = {
      sessionPath: this.sessionPath,
      certId,
      deviceId,
      bundleName,
      outP7bPath,
      deleteRemoteAfterDownload
    };
    const raw = await poc1probe.devecoIssueDebugProfileAsync(JSON.stringify(payload));
    return JSON.parse(raw) as DevEcoIssueProfileResult;
  }

  // ==========================================================================
  // 3. 端到端自动签发 Debug / Release HAP（绑定系统 UDID）与 HAP 信息检测
  // ==========================================================================

  public async autoSignApp(params: AutoSignAppParams): Promise<DevEcoAutoSignResult> {
    this.ensureDir(this.workDir);
    const trimmedOut = params.outputHapPath ? params.outputHapPath.trim() : '';
    const effectiveOutHap = trimmedOut.length > 0 ? trimmedOut : `${this.workDir}/signed_output.hap`;
    const trimmedAlias = params.keyAlias ? params.keyAlias.trim() : '';
    const payload: AutoSignNativePayload = {
      sessionPath: this.sessionPath,
      workDir: this.workDir,
      deviceUdid: params.deviceUdid.trim().toUpperCase(),
      deviceType: params.deviceType ?? 'phone',
      deviceName: params.deviceName ?? '',
      inputHapPath: params.inputHapPath.trim(),
      outputHapPath: effectiveOutHap,
      newBundleName: params.newBundleName?.trim() ?? '',
      keystoreFile: params.keystoreFile?.trim() ?? '',
      keystorePwd: params.keystorePwd && params.keystorePwd.length > 0 ? params.keystorePwd : 'ArkDockDebug123!',
      keyAlias: trimmedAlias.length > 0 ? trimmedAlias : 'debugkey',
      keyPwd: params.keyPwd ?? '',
      certNamePrefix: 'arkdock',
      reuseExistingLocalCert: params.reuseExistingLocalCert ?? true,
      deleteRemoteProfileAfterDownload: params.deleteRemoteProfileAfterDownload ?? true
    };
    const raw = await poc1probe.devecoAutoSignAppAsync(JSON.stringify(payload));
    return JSON.parse(raw) as DevEcoAutoSignResult;
  }

  public async readHapInfo(hapPath: string): Promise<HapBasicInfoResult> {
    const raw = await poc1probe.readHapInfoAsync(hapPath.trim());
    return JSON.parse(raw) as HapBasicInfoResult;
  }
}
