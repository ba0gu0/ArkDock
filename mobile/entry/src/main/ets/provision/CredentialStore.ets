/**
 * [INPUT]: 依赖 @kit.CoreFileKit、@kit.ArkTS、@kit.PerformanceAnalysisKit、libpoc1probe.so 与 ProvisionTypes
 * [OUTPUT]: 导出 CredentialStore，管理端侧单 .p12/.cer + 多 bundleName .p7b 凭据池及密码学绑定校验
 * [POS]: poc/poc1-hdc-connect 凭据存储与校验核心，服务所有 ProvisionProvider 实现、EntryAbility 与重签流水线
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import poc1probe from 'libpoc1probe.so';
import {
  ArtifactImportResult,
  CertInspectInfo,
  EvaluatedProfile,
  GenCsrResult,
  ProfileInspectInfo,
  SigningMaterial,
  StoredProfileEntry,
  VaultMeta,
  VaultSnapshot
} from './ProvisionTypes';

const DOMAIN = 0xD001;
const TAG = 'ArkDockCredStore';
const DEFAULT_KEY_ALIAS = 'arkdock_debug_key';
const DEFAULT_CSR_SUBJECT = 'C=CN,O=ArkDock,OU=Personal,CN=ArkDock Debug Key';

interface GenCsrConfigPayload {
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
  subject: string;
  csrOutPath: string;
  overwrite: boolean;
}

interface InspectCertConfigPayload {
  cerPath: string;
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
}

export class CredentialStore {
  private readonly credsDir: string;
  private readonly profilesDir: string;
  private readonly metaPath: string;

  constructor(filesDir: string) {
    this.credsDir = `${filesDir}/creds`;
    this.profilesDir = `${this.credsDir}/profiles`;
    this.metaPath = `${this.credsDir}/vault_meta.json`;
    this.ensureDirs();
  }

  public getCredsDir(): string {
    return this.credsDir;
  }

  // ==========================================================================
  // 目录与元数据持久化
  // ==========================================================================

  private ensureDirs(): void {
    try {
      if (!fileIo.accessSync(this.credsDir)) {
        fileIo.mkdirSync(this.credsDir);
      }
    } catch (_) {
      // 目录已存在时忽略
    }
    try {
      if (!fileIo.accessSync(this.profilesDir)) {
        fileIo.mkdirSync(this.profilesDir);
      }
    } catch (_) {
      // 目录已存在时忽略
    }
  }

  private generateRandomPassphrase(): string {
    const raw = util.generateRandomUUID(true).replace(/-/g, '').slice(0, 16);
    return `Adk1!${raw}`;
  }

  private createDefaultMeta(): VaultMeta {
    return {
      keyAlias: DEFAULT_KEY_ALIAS,
      keystoreFile: `${this.credsDir}/arkdock.p12`,
      keystorePwd: this.generateRandomPassphrase(),
      csrFile: `${this.credsDir}/arkdock.csr`,
      pubKeySha256: '',
      deviceUdid: '',
      remoteDeviceId: '',
      certFile: `${this.credsDir}/arkdock_debug.cer`,
      remoteCertId: '',
      certImportedAtMs: 0,
      profiles: []
    };
  }

  public loadMeta(): VaultMeta {
    this.ensureDirs();
    try {
      if (fileIo.accessSync(this.metaPath)) {
        const raw = fileIo.readTextSync(this.metaPath);
        const parsed = JSON.parse(raw) as VaultMeta;
        if (parsed && parsed.keystoreFile && parsed.keystorePwd) {
          if (!Array.isArray(parsed.profiles)) {
            parsed.profiles = [];
          }
          if (typeof parsed.remoteCertId !== 'string') {
            parsed.remoteCertId = '';
          }
          if (typeof parsed.remoteDeviceId !== 'string') {
            parsed.remoteDeviceId = '';
          }
          return parsed;
        }
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'loadMeta fallback to default: %{public}s', JSON.stringify(err));
    }
    const created = this.createDefaultMeta();
    this.saveMeta(created);
    return created;
  }

  private saveMeta(meta: VaultMeta): void {
    this.ensureDirs();
    const f = fileIo.openSync(
      this.metaPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.writeSync(f.fd, JSON.stringify(meta, null, 2));
    } finally {
      fileIo.closeSync(f);
    }
  }

  public saveDeviceUdid(udid: string): void {
    const clean = udid.trim().toUpperCase();
    if (clean.length < 16) {
      return;
    }
    const meta = this.loadMeta();
    meta.deviceUdid = clean;
    this.saveMeta(meta);
  }

  public saveRemoteBindings(remoteCertId?: string, remoteDeviceId?: string): void {
    const meta = this.loadMeta();
    if (remoteCertId !== undefined) {
      meta.remoteCertId = remoteCertId;
    }
    if (remoteDeviceId !== undefined) {
      meta.remoteDeviceId = remoteDeviceId;
    }
    this.saveMeta(meta);
  }

  public static computeRecommendedPrefix(udid: string): string {
    const clean = udid.trim().toLowerCase().replace(/[^0-9a-f]/g, '');
    if (clean.length >= 6) {
      return `dev.arkdock.u${clean.slice(0, 6)}`;
    }
    return 'dev.arkdock.u1';
  }

  private sanitizeFileName(name: string): string {
    const safe = name.replace(/[^a-zA-Z0-9._-]/g, '_');
    return safe.length > 0 ? safe : 'unnamed';
  }

  private fileExistsNonEmpty(path: string): boolean {
    try {
      if (!fileIo.accessSync(path)) return false;
      const st = fileIo.statSync(path);
      return st.size > 0;
    } catch (_) {
      return false;
    }
  }

  private copyFileAtomic(srcPath: string, dstPath: string): void {
    if (srcPath === dstPath) return;
    fileIo.copyFileSync(srcPath, dstPath);
  }

  // ==========================================================================
  // 1. 端侧零 JVM 生成/复用 ECDSA P-256 .p12 + .csr
  // ==========================================================================

  public async prepareLocalKeyAndCsr(overwrite: boolean = false): Promise<GenCsrResult> {
    const meta = this.loadMeta();
    if (overwrite) {
      meta.keystorePwd = this.generateRandomPassphrase();
      meta.pubKeySha256 = '';
      meta.certImportedAtMs = 0;
    }

    const payload: GenCsrConfigPayload = {
      keystoreFile: meta.keystoreFile,
      keystorePwd: meta.keystorePwd,
      keyAlias: meta.keyAlias,
      keyPwd: meta.keystorePwd,
      subject: DEFAULT_CSR_SUBJECT,
      csrOutPath: meta.csrFile,
      overwrite
    };

    const raw = await poc1probe.generateKeyAndCsrAsync(JSON.stringify(payload));
    const parsed = JSON.parse(raw) as GenCsrResult;
    if (parsed.ok) {
      meta.pubKeySha256 = parsed.pubKeySha256;
      this.saveMeta(meta);
    }
    return parsed;
  }

  // ==========================================================================
  // 2. 自动识别、密码学校验并入库下载的 .cer / .p7b 文件
  // ==========================================================================

  public async importArtifact(
    filePath: string,
    sourceName: string
  ): Promise<ArtifactImportResult> {
    const meta = this.loadMeta();
    const warnings: string[] = [];

    if (!this.fileExistsNonEmpty(filePath)) {
      return {
        ok: false,
        kind: 'unknown',
        savedPath: '',
        summary: '',
        warnings,
        error: `待导入凭据文件不存在或为空: ${filePath}`
      };
    }

    const lowerName = sourceName.toLowerCase();
    const tryProfileFirst = lowerName.endsWith('.p7b') || lowerName.endsWith('.profile');
    const tryCertFirst = lowerName.endsWith('.cer') || lowerName.endsWith('.crt') || lowerName.endsWith('.pem');

    // 按扩展名或二进制结构自动判定 .cer vs .p7b
    if (tryCertFirst || !tryProfileFirst) {
      const certRes = await this.inspectCertAgainstMeta(filePath, meta);
      if (certRes.ok) {
        return this.commitCertArtifact(filePath, meta, certRes, warnings);
      }
      if (tryCertFirst) {
        return {
          ok: false,
          kind: 'cer',
          savedPath: '',
          summary: '',
          warnings,
          certInfo: certRes,
          error: `解析 .cer 失败: ${certRes.error}`
        };
      }
    }

    const expectedFp = meta.pubKeySha256;
    const profRaw = await poc1probe.inspectProfileAsync(filePath, expectedFp);
    const profRes = JSON.parse(profRaw) as ProfileInspectInfo;
    if (profRes.ok) {
      return this.commitProfileArtifact(filePath, sourceName, meta, profRes, warnings);
    }

    // 兜底再次尝试 .cer（应对无扩展名文件）
    if (tryProfileFirst) {
      const certRes = await this.inspectCertAgainstMeta(filePath, meta);
      if (certRes.ok) {
        return this.commitCertArtifact(filePath, meta, certRes, warnings);
      }
    }

    return {
      ok: false,
      kind: 'unknown',
      savedPath: filePath,
      summary: '',
      warnings,
      error: `无法识别为有效 .cer 或 .p7b（${sourceName}）：${profRes.error}`
    };
  }

  private async inspectCertAgainstMeta(cerPath: string, meta: VaultMeta): Promise<CertInspectInfo> {
    const hasKey = this.fileExistsNonEmpty(meta.keystoreFile);
    const cfg: InspectCertConfigPayload = {
      cerPath,
      keystoreFile: hasKey ? meta.keystoreFile : '',
      keystorePwd: hasKey ? meta.keystorePwd : '',
      keyAlias: hasKey ? meta.keyAlias : '',
      keyPwd: hasKey ? meta.keystorePwd : ''
    };
    const raw = await poc1probe.inspectCertAsync(JSON.stringify(cfg));
    return JSON.parse(raw) as CertInspectInfo;
  }

  private commitCertArtifact(
    downloadedPath: string,
    meta: VaultMeta,
    certRes: CertInspectInfo,
    warnings: string[]
  ): ArtifactImportResult {
    if (!certRes.isValidChain) {
      warnings.push(`证书链长度=${certRes.certCount}（hapsigner 要求 2~3 级 PEM 链）`);
    }
    if (certRes.checkedKeystore && !certRes.matchesKeystore) {
      warnings.push('⚠️ 此 .cer 的公钥与本机 arkdock.p12 不匹配！请确认申请时上传的是本机生成的 CSR。');
      const quarantinePath = `${this.credsDir}/unmatched_last.cer`;
      this.copyFileAtomic(downloadedPath, quarantinePath);
      return {
        ok: false,
        kind: 'cer',
        savedPath: quarantinePath,
        summary: `拦截到不匹配的 .cer（有效期 ${certRes.validDays} 天，已隔离，未覆盖当前有效证书）`,
        warnings,
        certInfo: certRes,
        error: '证书公钥与本地 .p12 私钥不匹配'
      };
    }

    this.copyFileAtomic(downloadedPath, meta.certFile);
    meta.certImportedAtMs = Date.now();
    this.saveMeta(meta);

    const summary =
      `✅ 已捕获并校验调试证书 .cer（链长 ${certRes.certCount}，有效期 ${certRes.validDays} 天至 ${certRes.notAfterIso}` +
      (certRes.checkedKeystore ? '，与本地 .p12 私钥 100% 匹配' : '') +
      '）';
    hilog.info(DOMAIN, TAG, 'IMPORTED_CER=%{public}s', summary);

    return {
      ok: true,
      kind: 'cer',
      savedPath: meta.certFile,
      summary,
      warnings,
      certInfo: certRes,
      error: ''
    };
  }

  private commitProfileArtifact(
    downloadedPath: string,
    suggestedName: string,
    meta: VaultMeta,
    profRes: ProfileInspectInfo,
    warnings: string[]
  ): ArtifactImportResult {
    if (!profRes.signatureValid) {
      warnings.push('⚠️ .p7b PKCS#7 签名校验未通过');
    }
    if (profRes.checkedCert && !profRes.matchesCert) {
      warnings.push('⚠️ 此 .p7b 绑定的调试证书与本机 .p12 公钥不一致！申请 Profile 时请勾选对应本机 CSR 的调试证书。');
    }
    if (meta.deviceUdid.length > 0 && profRes.deviceIds.length > 0) {
      const upperUdid = meta.deviceUdid.toUpperCase();
      const matchedDevice = profRes.deviceIds.some((id: string) => id.toUpperCase() === upperUdid);
      if (!matchedDevice) {
        warnings.push(`⚠️ 此 .p7b 设备列表 (${profRes.deviceIds.length} 台) 不含本机 UDID (${upperUdid.slice(0, 10)}...)`);
      }
    }

    const bundleKey = profRes.bundleName.length > 0 ? profRes.bundleName : this.sanitizeFileName(suggestedName);
    const dstPath = `${this.profilesDir}/${this.sanitizeFileName(bundleKey)}.p7b`;
    this.copyFileAtomic(downloadedPath, dstPath);

    const entry: StoredProfileEntry = {
      bundleName: bundleKey,
      filePath: dstPath,
      importedAtMs: Date.now(),
      sourceFileName: suggestedName
    };
    const filtered = meta.profiles.filter((p: StoredProfileEntry) => p.bundleName !== bundleKey);
    filtered.unshift(entry);
    meta.profiles = filtered;
    this.saveMeta(meta);

    const summary =
      `✅ 已捕获 Profile .p7b：bundle=${bundleKey}，type=${profRes.type}，` +
      `有效期 ${profRes.validDays} 天至 ${profRes.notAfterIso}，绑定设备 ${profRes.deviceIds.length} 台` +
      (profRes.checkedCert ? (profRes.matchesCert ? '，与本地密钥匹配' : '，⚠️证书不匹配') : '');
    hilog.info(DOMAIN, TAG, 'IMPORTED_P7B=%{public}s', summary);

    return {
      ok: true,
      kind: 'p7b',
      savedPath: dstPath,
      summary,
      warnings,
      profileInfo: profRes,
      error: ''
    };
  }

  // ==========================================================================
  // 3. 凭据池完整快照与重签材料解析（供 T3.2 / T2.1 实测调用）
  // ==========================================================================

  public async getVaultSnapshot(deviceUdidOverride?: string): Promise<VaultSnapshot> {
    const meta = this.loadMeta();
    const effUdid = (deviceUdidOverride && deviceUdidOverride.trim().length > 0)
      ? deviceUdidOverride.trim().toUpperCase()
      : meta.deviceUdid;

    const hasKey = this.fileExistsNonEmpty(meta.keystoreFile);
    const hasCsr = this.fileExistsNonEmpty(meta.csrFile);
    const hasCert = this.fileExistsNonEmpty(meta.certFile);

    let certInfo: CertInspectInfo | null = null;
    if (hasCert) {
      certInfo = await this.inspectCertAgainstMeta(meta.certFile, meta);
    }

    const expectedFp = certInfo?.pubKeySha256 || meta.pubKeySha256;
    const evaluatedProfiles: EvaluatedProfile[] = [];
    for (const p of meta.profiles) {
      if (!this.fileExistsNonEmpty(p.filePath)) {
        continue;
      }
      const raw = await poc1probe.inspectProfileAsync(p.filePath, expectedFp);
      const info = JSON.parse(raw) as ProfileInspectInfo;
      const containsDeviceUdid = effUdid.length > 0
        ? info.deviceIds.some((id: string) => id.toUpperCase() === effUdid)
        : false;
      evaluatedProfiles.push({
        bundleName: info.bundleName || p.bundleName,
        filePath: p.filePath,
        importedAtMs: p.importedAtMs,
        sourceFileName: p.sourceFileName,
        info,
        containsDeviceUdid
      });
    }

    return {
      credsDir: this.credsDir,
      hasKey,
      hasCsr,
      csrFile: meta.csrFile,
      pubKeySha256: meta.pubKeySha256,
      deviceUdid: effUdid,
      recommendedPrefix: CredentialStore.computeRecommendedPrefix(effUdid),
      hasCert,
      certFile: meta.certFile,
      certInfo,
      profiles: evaluatedProfiles
    };
  }

  public async resolveSigningMaterial(bundleName: string): Promise<SigningMaterial | null> {
    const meta = this.loadMeta();
    if (!this.fileExistsNonEmpty(meta.keystoreFile) || !this.fileExistsNonEmpty(meta.certFile)) {
      return null;
    }

    let targetProfile: StoredProfileEntry | undefined = undefined;
    if (bundleName.length > 0) {
      targetProfile = meta.profiles.find((p: StoredProfileEntry) => p.bundleName === bundleName);
    } else if (meta.profiles.length > 0) {
      targetProfile = meta.profiles[0];
    }

    if (!targetProfile || !this.fileExistsNonEmpty(targetProfile.filePath)) {
      return null;
    }

    return {
      keystoreFile: meta.keystoreFile,
      keystorePwd: meta.keystorePwd,
      keyAlias: meta.keyAlias,
      keyPwd: meta.keystorePwd,
      appCertFile: meta.certFile,
      profileFile: targetProfile.filePath,
      bundleName: targetProfile.bundleName
    };
  }
}
