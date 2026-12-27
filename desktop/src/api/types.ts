export interface DeviceInfo {
  udid: string;
  shortUdid: string;
  connectKey: string;
  transport: "usb" | "wireless";
  availableTransports: string[];
  usbKey?: string;
  wirelessAddr?: string;
  model: string;
  apiVersion: string;
  connected: boolean;
  hdcPath: string;
  bootstrapped: boolean;
  arkdockVersion?: string;
  arkdockVersionCode?: number;
  firstTransport?: string;
  lastTransport?: string;
  transportSwitched: boolean;
  lastSyncedAt?: number;
}

export interface BundledMobileInfo {
  versionName: string;
  versionCode?: number;
  hapPath?: string;
  source?: string;
}

export interface MobileHapSyncResult {
  status: "updated" | "up_to_date" | "unconfigured" | "no_asset";
  localVersion: string;
  remoteVersion: string;
  source: string;
  hapPath?: string;
  sha256?: string;
  message: string;
}

export interface KnownDeviceRecord {
  udid: string;
  shortUdid: string;
  model: string;
  apiVersion: string;
  bootstrapped: boolean;
  firstTransport?: string;
  lastTransport: string;
  lastWirelessAddr?: string;
  lastSyncedAt?: number;
  lastSeenAt: number;
}

export interface SourceAppItem {
  id: string;
  name: string;
  category?: string;
  stars?: number;
  iconUrl?: string;
  originalBundleName: string;
  summary: string;
  highlights?: string[];
  screenshots?: string[];
  sourceRepo: string;
  license: string;
  versionName: string;
  versionCode: number;
  minApiVersion: number;
  signCompatibility: "full" | "trimmed" | "manual_acl";
  hasNativeSo: boolean;
  aclNote: string;
  changelog: string;
  sha256: string;
  sizeBytes: number;
  repoName?: string;
  repoUrl?: string;
  updateUrl?: string;
  assetPattern?: string;
  sourceKind?: string;
  probeLevel?: string;
  latestVersion?: string;
  resolvedDownloadUrl?: string;
  resolvedAssetName?: string;
  installedOnDevice?: boolean;
  installedVersion?: string;
  hasUpdate?: boolean;
  upstreamVersionNoHap?: string;
  checkStatus?: "idle" | "ok" | "error";
  checkError?: string;
}

export interface RepoReadmeResult {
  repoSlug: string;
  repoUrl: string;
  rawBaseUrl: string;
  filename: string;
  content: string;
  fromCache?: boolean;
  cachedAt?: number;
}

export interface CacheStats {
  cacheDir: string;
  fileCount: number;
  totalBytes: number;
  totalMb: number;
}

export interface RepoSubscription {
  name: string;
  url: string;
  apps: number;
  updated: string;
  builtin: boolean;
}

export interface SingleSourceSyncResult {
  url: string; name: string; ok: boolean; appCount: number;
  preservedHistory: boolean; updated: string; error?: string | null;
}

export interface SourceSyncResponse {
  repos: RepoSubscription[]; apps: SourceAppItem[]; results: SingleSourceSyncResult[];
  succeeded: number; failed: number; summary: string;
}

export interface ManagedAppRecord {
  displayName: string;
  bundleName: string;
  versionName: string;
  daysLeft: number;
  status: "ok" | "soon" | "expired" | "self";
  sourceType: string;
  autoRenew: boolean;
  cacheMb: number;
}

export interface CollisionCheckResult {
  action: "direct_install" | "same_cert_upgrade" | "conflict_require_gate";
  existingVersion?: string;
  existingProvisionType?: string;
  existingDistributionType?: string | null;
  sameAccountCert?: boolean;
  suggestedCoexistBundle: string;
  reason: string;
}

export interface BootstrapSyncResult {
  taskId: string;
  channel: string;
  syncMode: string;
  transport: string;
  requireConfirm: boolean;
  ackStatus: string;
  logs: string[];
}

export interface LanPeerInfo {
  deviceUdid: string;
  shortUdid: string;
  model: string;
  ip: string;
  port: number;
  paired: boolean;
  hasLanPairKey?: boolean;
  appVersion?: string;
  appVersionCode?: number;
  channel?: string;
  lastSeenAt: number;
}

export interface LanPinPairInitResult {
  sessionId: string;
  phonePubHex: string;
  saltHex: string;
  expiresAt: number;
}

export interface LanPinPairConfirmResult {
  ok: boolean;
  deviceUdid: string;
  message: string;
}

export interface LanQrBeaconEvent {
  deviceUdid: string;
  model: string;
  ip: string;
  port: number;
  alreadyPaired: boolean;
  hasLanPairKey: boolean;
}

export interface LanSyncStatus {
  running: boolean;
  lanIp: string;
  lanIps?: string[];
  lanPort: number;
  discoveryPort: number;
  peers: LanPeerInfo[];
}

export interface QrPairTokenInfo {
  token: string;
  expiresAt: number;
  ttlSecs: number;
  ips: string[];
  port: number;
}

export interface LocalSessionSummary {
  loggedIn: boolean;
  userId?: string;
  teamId?: string;
  userName: string;
  avatarUrl?: string;
  realName: boolean;
  countryCode: string;
  certSha256: string;
  certValidDays: number;
  hasP12: boolean;
  sessionPath?: string;
}

export interface AgcCertItem {
  id: string;
  certName: string;
  certType: string;
  certObjectId: string;
  sha256: string;
  expireTime: string;
  paired: boolean;
  canDirectUse?: boolean;
  mappingSource?: string;
}

export interface AgcCertListResult {
  certs: AgcCertItem[];
  debugCertCount: number;
  maxDebugCerts: number;
  quotaFull: boolean;
  hasUsableLocalCert?: boolean;
  needsSlotResolution?: boolean;
  refreshedToken: boolean;
}

export interface AgcDeviceItem {
  id: string;
  deviceName: string;
  udid: string;
  shortUdid: string;
  deviceType: string;
}

export interface AgcPairP12Result {
  ok: boolean;
  matched: boolean;
  pubKeySha256: string;
  certId: string;
  certName: string;
  certPath: string;
  remoteDebugCertCount: number;
  error: string;
  session: LocalSessionSummary;
}

export interface DiscoveredWirelessHdc {
  addr: string;
  ip: string;
  port: number;
  name: string;
  source: string;
  alreadyConnected: boolean;
}

export interface SyncDebugAppsResult {
  apps: ManagedAppRecord[];
  newlyAdded: number;
  scannedTotal: number;
}

export interface BatchRenewResult {
  apps: ManagedAppRecord[];
  renewedCount: number;
  targetDays: number;
  message: string;
}

export interface HapPermissionInfo {
  name: string;
  level: "normal" | "auto_acl" | "manual_acl";
}

export interface HapInspectMeta {
  bundleName: string;
  versionName: string;
  versionCode: number;
  minCompatibleVersionCode?: number;
  hasNativeSo?: boolean;
  fileSizeMb?: number;
  permissions?: HapPermissionInfo[];
  autoAclList?: string[];
  manualAclList?: string[];
}

export interface BootstrapProgressEvent {
  pct: number;
  title: string;
  log: string;
  phase?: "running" | "waiting_confirm" | "waiting_ack" | "done" | "error";
}

export interface InstallProgressEvent {
  bundleName: string;
  displayName: string;
  stageIndex: number;
  totalStages: number;
  stageLabel: string;
  detail: string;
  pct: number;
  status: "running" | "done" | "error";
  deviceUdid: string;
  connectKey: string;
  transferPct?: number;
  transferSpeed?: string;
  transferSize?: string;
}

export interface InstallPipelineResult {
  bundleName: string;
  displayName: string;
  deviceUdid: string;
  connectKey: string;
  installedOnDevice: boolean;
  pushedToPhone?: boolean;
  summary: string;
}

export interface UpdateAssetCandidate {
  name: string;
  downloadUrl: string;
  score: number;
  sizeBytes?: number;
}

export interface UpdateProbeResult {
  level: string;
  provider: string;
  sourceUrl: string;
  repoSlug?: string;
  assetPattern?: string;
  currentVersionHint?: string;
  latestVersion: string;
  downloadUrl: string;
  assetName: string;
  etag?: string;
  lastModified?: string;
  contentLength?: number;
  sha256Url?: string;
  releaseNotes?: string;
  hasUpdate: boolean;
  upstreamVersionNoHap?: string;
  candidates: UpdateAssetCandidate[];
}

export interface TrackedUpdateItem {
  id: string;
  name: string;
  bundleName: string;
  sourceUrl: string;
  level: string;
  provider: string;
  repoSlug?: string;
  assetPattern?: string;
  installedVersion: string;
  latestVersion: string;
  latestDownloadUrl: string;
  latestAssetName: string;
  etag?: string;
  lastModified?: string;
  contentLength?: number;
  hasUpdate: boolean;
  lastCheckedAt: number;
  lastError?: string;
}

export interface HdcToolchainInfo {
  available: boolean;
  bundled: boolean;
  path: string;
}

export interface AppPreferences {
  dualTransportPref: string;
  autoReconnectWireless: boolean;
  localKeepOriginalBundle: boolean;
  useInstallCache: boolean;
}

export interface LocalSignInstallFootprint {
  deviceUdid: string;
  deviceModel: string;
  installedVersion: string;
  installedAt: number;
}

export interface LocalSignHistoryView {
  signedBundleName: string;
  originalBundleName: string;
  displayName: string;
  versionName: string;
  versionCode: number;
  fileSizeMb: number;
  hasNativeSo: boolean;
  autoAclCount: number;
  manualAclCount: number;
  sourcePath: string;
  cachedHapPath: string;
  sourceExists: boolean;
  cacheExists: boolean;
  keepOriginalBundle: boolean;
  lastSignedAt: number;
  deviceStatus:
    | "installed_same"
    | "installed_older"
    | "installed_newer"
    | "installed_diff"
    | "not_installed"
    | "offline";
  installedVersionOnDevice?: string | null;
  installedDevices: LocalSignInstallFootprint[];
}

export interface DatabaseInfo {
  path: string;
  sqliteVersion: string;
  schemaVersion: string;
  sizeKb: number;
  knownDevicesCount: number;
  reposCount: number;
  managedAppsCount: number;
  localSignHistoryCount: number;
  migratedFiles: string[];
}

export interface DevecoOAuthInfo {
  ideDetected: boolean;
  ideVersion: string;
  countryCode: string;
  devecoUserId: string;
  hasSessionFile: boolean;
  sessionPath: string;
  sessionUserName: string;
  note: string;
}

export interface DevecoCertCandidate {
  projectName: string;
  projectDir: string;
  configName: string;
  signType: string;
  keyAlias: string;
  signAlg: string;
  storeFile: string;
  certPath: string;
  profilePath: string;
  storeFileExists: boolean;
  certFileExists: boolean;
  profileFileExists: boolean;
  decrypted: boolean;
  p12Unlocked: boolean;
  verifyDetail: string;
  passwordLen: number;
}

export interface DevecoScanResult {
  oauth: DevecoOAuthInfo;
  certs: DevecoCertCandidate[];
}

export interface DevecoImportCertResult {
  ok: boolean;
  pairedWithAgc: boolean;
  certId: string;
  certName: string;
  message: string;
  session: LocalSessionSummary;
}

export interface DevecoImportOAuthResult {
  imported: boolean;
  countryCode: string;
  devecoUserId: string;
  message: string;
  session: LocalSessionSummary;
}
