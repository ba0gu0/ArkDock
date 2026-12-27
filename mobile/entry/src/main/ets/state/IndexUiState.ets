import { HapMetaResult } from '../native/CoreBridge';
import { DbLocalSignRecord } from '../storage/ArkDockDb';
import { IncomingHapGuide } from '../services/LanHapPullService';
import {
  AgcDeviceItem,
  AppLogEntry,
  CertSlot,
  ManagedApp,
  QueueItem,
  RepoItem,
  SandboxCacheStats,
  StoreApp
} from '../model/UiModels';

@Observed
export class IndexUiState {
  currentTab: number = 0;
  loggedIn: boolean = false;
  realName: boolean = false;
  oauthSite: string = 'CN';
  accountName: string = '未登录';
  accountUserId: string = '';
  accountAvatarUrl: string = '';
  certSha256: string = '';
  huksSynced: boolean = false;
  hdcdOnline: boolean = false;
  hdcdPort: string = '41823';
  scanHint: string = '支持本机回环探测、UDP 8710 与系统 mDNS 自动发现';
  busyDiscoverHdcd: boolean = false;
  hdcdDiscoverProgress: number = 0;
  hdcdDiscoverStage: string = '';
  pcOnline: boolean = false;
  pcActiveLabel: string = '';
  pcTransport: string = '';
  pcConnectState: string = 'idle';
  pcConnectProgress: number = 0;
  pcConnectStage: string = '';
  pcConnectDetail: string = '';
  deviceModelName: string = 'HarmonyOS 设备';
  winWidth: number = 390;
  winHeight: number = 844;

  themePref: string = 'system';
  keepOriginalBundle: boolean = true;
  useInstallCache: boolean = true;

  selectedApp: StoreApp | null = null;
  showRepoModal: boolean = false;
  showHdcdModal: boolean = false;
  showConflictModal: boolean = false;
  showSignOutModal: boolean = false;
  showDeleteCertModal: boolean = false;
  activeSettingSheet: string = '';
  showLogModal: boolean = false;
  showXiaoyiDiagModal: boolean = false;
  showArksyncModal: boolean = false;
  showDesktopSyncModal: boolean = false;
  showRenewSheet: boolean = false;
  showOnboarding: boolean = false;
  pendingDeleteCert: CertSlot | null = null;
  incomingHap: IncomingHapGuide | null = null;
  selfUpdateBusy: boolean = false;
  selfUpdateState: string = 'idle';
  selfUpdateLatest: string = '';
  selfUpdateTag: string = '';
  selfUpdateUrl: string = '';
  selfUpdateSha256: string = '';
  selfUpdateSize: string = '';
  selfUpdateMessage: string = '';

  conflictBundle: string = '';
  conflictProvisionType: string = 'debug';
  conflictExistingVersion: string = '';
  pendingInstallHapPath: string = '';
  pendingInstallIsSelf: boolean = false;

  busyArksync: boolean = false;
  busyDownloadId: string = '';
  busyInstallAppId: string = '';
  sealedCreds: Array<string> = [];
  lastInspectMeta: HapMetaResult | null = null;
  localSignHistory: Array<DbLocalSignRecord> = [];
  repoRefreshing: boolean = false;
  busyStoreCheck: boolean = false;
  refreshingRepoId: string = '';
  repoSyncNotice: string = '';
  repoSyncFailed: boolean = false;
  storeNotice: string = '';
  busyScanManaged: boolean = false;
  busyBatchRenew: boolean = false;
  boundDeviceUdid: string = '';
  fullDeviceUdid: string = '';
  busyOAuth: boolean = false;
  busyCertRefresh: boolean = false;
  busyDeviceRefresh: boolean = false;
  busyOnDeviceInstall: boolean = false;
  onDeviceStageText: string = '';
  downloadPercent: number = -1;
  downloadSpeedText: string = '';
  downloadSizeText: string = '';
  installResultState: string = 'idle';
  installResultTitle: string = '';
  installResultAppName: string = '';
  installResultBundle: string = '';
  installResultVersion: string = '';
  installResultDetail: string = '';
  lastSyncSummary: string = '支持有线 USB 与无线调试无缝切换';
  toastText: string = '';
  toastTone: 'info' | 'ok' | 'warn' | 'err' = 'info';
  appLogs: Array<AppLogEntry> = [];
  cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  installedBundles: Array<string> = [];

  repos: RepoItem[] = [
    {
      id: 'official-arkdock',
      name: 'ArkDock 官方开源主源',
      url: 'https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json',
      builtin: true
    }
  ];
  certs: CertSlot[] = [];
  agcDevices: AgcDeviceItem[] = [];
  apps: StoreApp[] = [];
  queue: QueueItem[] = [];
  managedApps: ManagedApp[] = [];

  isWideLayout(): boolean {
    const aspect = this.winWidth / Math.max(this.winHeight, 1);
    return this.winWidth >= 560 || (this.winWidth >= 450 && aspect >= 0.65);
  }

  formFactorLabel(): string {
    const minSide = Math.min(this.winWidth, this.winHeight);
    const maxSide = Math.max(this.winWidth, this.winHeight, 1);
    if (minSide >= 560) {
      return '折叠屏展开';
    }
    if (minSide >= 420 && (minSide / maxSide) >= 0.58) {
      return '阔屏适配';
    }
    return '直板单手';
  }

  getExpiringCount(): number {
    return this.managedApps.filter((m: ManagedApp) => m.daysLeft <= 7).length;
  }
}
