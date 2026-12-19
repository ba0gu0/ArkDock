/**
 * [INPUT]: 无外部运行依赖，纯 ArkTS 类型契约定义
 * [OUTPUT]: 导出后端无关的 ProvisionProvider 抽象接口及凭据库、证书/Profile 校验与重签材料类型
 * [POS]: poc/poc1-hdc-connect 凭据提供层接口边界（DIP），彻底解耦云端签发渠道与端侧重签/安装引擎
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

export interface GenCsrResult {
  ok: boolean;
  reusedExisting: boolean;
  elapsedMs: number;
  keystoreFile: string;
  csrOutPath: string;
  pubKeySha256: string;
  csrPem: string;
  error: string;
}

export interface CertInspectInfo {
  ok: boolean;
  certCount: number;
  isValidChain: boolean;
  subject: string;
  issuer: string;
  serialHex: string;
  notBeforeEpoch: number;
  notAfterEpoch: number;
  notBeforeIso: string;
  notAfterIso: string;
  validDays: number;
  pubKeySha256: string;
  checkedKeystore: boolean;
  matchesKeystore: boolean;
  error: string;
}

export interface ProfileInspectInfo {
  ok: boolean;
  signatureValid: boolean;
  uuid: string;
  type: string;
  distributionType: string;
  developerId: string;
  bundleName: string;
  appIdentifier: string;
  apl: string;
  appFeature: string;
  notBeforeEpoch: number;
  notAfterEpoch: number;
  notBeforeIso: string;
  notAfterIso: string;
  validDays: number;
  deviceIds: string[];
  allowedAcls: string[];
  restrictedPermissions: string[];
  devCertPubKeySha256: string;
  checkedCert: boolean;
  matchesCert: boolean;
  error: string;
}

export interface StoredProfileEntry {
  bundleName: string;
  filePath: string;
  importedAtMs: number;
  sourceFileName: string;
}

export interface VaultMeta {
  keyAlias: string;
  keystoreFile: string;
  keystorePwd: string;
  csrFile: string;
  pubKeySha256: string;
  deviceUdid: string;
  remoteDeviceId: string;
  certFile: string;
  remoteCertId: string;
  certImportedAtMs: number;
  profiles: StoredProfileEntry[];
}

export interface EvaluatedProfile {
  bundleName: string;
  filePath: string;
  importedAtMs: number;
  sourceFileName: string;
  info: ProfileInspectInfo;
  containsDeviceUdid: boolean;
}

export interface VaultSnapshot {
  credsDir: string;
  hasKey: boolean;
  hasCsr: boolean;
  csrFile: string;
  pubKeySha256: string;
  deviceUdid: string;
  recommendedPrefix: string;
  hasCert: boolean;
  certFile: string;
  certInfo: CertInspectInfo | null;
  profiles: EvaluatedProfile[];
}

export interface SigningMaterial {
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
  appCertFile: string;
  profileFile: string;
  bundleName: string;
}

export interface ArtifactImportResult {
  ok: boolean;
  kind: 'cer' | 'p7b' | 'unknown';
  savedPath: string;
  summary: string;
  warnings: string[];
  certInfo?: CertInspectInfo;
  profileInfo?: ProfileInspectInfo;
  error: string;
}

export interface ProvisionCertRequest {
  csrPem: string;
  pubKeySha256: string;
}

export interface ProvisionProfileRequest {
  bundleName: string;
  deviceUdid: string;
  certPubKeySha256: string;
}

export interface ProvisionProvider {
  readonly id: string;
  readonly displayName: string;
  prepareLocalKeyAndCsr(overwrite?: boolean): Promise<GenCsrResult>;
  saveDeviceUdid(udid: string): void;
  importArtifact(filePath: string, sourceName: string): Promise<ArtifactImportResult>;
  getVaultSnapshot(deviceUdidOverride?: string): Promise<VaultSnapshot>;
  resolveSigningMaterial(bundleName: string): Promise<SigningMaterial | null>;
}
