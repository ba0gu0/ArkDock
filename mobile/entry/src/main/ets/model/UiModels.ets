export interface StoreApp {
  id: string;
  name: string;
  category?: string;
  iconUrl?: string;
  highlights?: Array<string>;
  screenshots?: Array<string>;
  bundleName: string;
  version: string;
  compat: 'full' | 'trimmed' | 'manual_acl';
  hasNativeSo: boolean;
  aclNote: string;
  summary: string;
  changelog: string;
  sha256: string;
  sizeLabel: string;
  downloadUrl?: string;
  sourceType?: string;
  repoId?: string;
  repoName?: string;
  installedVersion?: string;
  hasUpdate?: boolean;
  checkedVersion?: string;
  checkedUrl?: string;
  checkNote?: string;
}

export interface QueueItem {
  name: string;
  bundleName: string;
  reason: string;
  isSelf: boolean;
  hapPath?: string;
  version?: string;
}

export interface ManagedApp {
  name: string;
  bundleName: string;
  version: string;
  daysLeft: number;
  autoRenew: boolean;
  isSelf: boolean;
}

export interface RepoItem {
  id?: string;
  name: string;
  url: string;
  builtin: boolean;
  appCount?: number;
  lastSyncedAt?: number;
}

export interface CertSlot {
  id: string;
  name: string;
  fp: string;
  exp: string;
  paired: boolean;
  certType?: string;
  canDirectUse?: boolean;
  sourceLabel?: string;
}

export interface LocalCertMapping {
  certId: string;
  certName: string;
  certSha256: string;
  pubKeySha256: string;
  source: 'arkdock_created' | 'paired_p12';
  updatedAt: number;
}

export interface AgcDeviceItem {
  id: string;
  deviceName: string;
  udid: string;
  shortUdid: string;
  deviceType: string;
}

export interface AppLogEntry {
  id: number;
  time: string;
  level: 'info' | 'ok' | 'warn' | 'err';
  message: string;
}

export interface SandboxCacheStats {
  fileCount: number;
  totalBytes: number;
  totalLabel: string;
}
