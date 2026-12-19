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

export interface StartLoopbackPayload {
  countryCode: string;
  timeoutSec: number;
}

export interface PairKeystorePayload {
  sessionPath: string;
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
  outCerPath: string;
}

export interface RegisterDevicePayload {
  sessionPath: string;
  udid: string;
  deviceType: string;
  deviceName: string;
}

export interface IssueCertPayload {
  sessionPath: string;
  csrPem: string;
  certName: string;
  outCerPath: string;
}

export interface IssueProfilePayload {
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
  aclPermissions?: string[];
  deviceType?: string;
  deviceName?: string;
  keystoreFile?: string;
  keystorePwd?: string;
  keyAlias?: string;
  keyPwd?: string;
  reuseExistingLocalCert?: boolean;
  deleteRemoteProfileAfterDownload?: boolean;
}

export interface AutoSignNativePayload {
  sessionPath: string;
  workDir: string;
  deviceUdid: string;
  deviceType: string;
  deviceName: string;
  inputHapPath: string;
  outputHapPath: string;
  newBundleName: string;
  aclPermissions: string[];
  keystoreFile: string;
  keystorePwd: string;
  keyAlias: string;
  keyPwd: string;
  certNamePrefix: string;
  reuseExistingLocalCert: boolean;
  deleteRemoteProfileAfterDownload: boolean;
}
