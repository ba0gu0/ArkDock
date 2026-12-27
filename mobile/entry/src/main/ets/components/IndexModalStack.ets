import { AppLogEntry, CertSlot, ManagedApp, QueueItem, RepoItem, SandboxCacheStats, StoreApp } from '../model/UiModels';
import { DiagnosticReportService } from '../services/DiagnosticReportService';
import { IncomingHapGuide } from '../services/LanHapPullService';
import { DesktopPeerInfo } from '../sync/SyncClient';
import { IncomingHapModal } from './IncomingHapModal';
import { SettingsModalView } from './SettingsModalView';
import { LogConsoleModal } from './LogConsoleModal';
import { DesktopSyncModal } from './DesktopSyncModal';
import { XiaoyiDiagModal } from './XiaoyiDiagModal';
import {
  HdcdProbeModal,
  RepoManagerModal,
  StoreAppDetailModal
} from './IndexModals';
import {
  ConflictModal,
  DeleteCertModal,
  RenewQueueModal,
  SignOutModal
} from './IndexActionModals';

@Component
export struct IndexModalStack {
  @Prop selectedApp: StoreApp | null = null;
  @Prop busyDownloadId: string = '';
  @Prop busyOnDeviceInstall: boolean = false;

  @Prop showHdcdModal: boolean = false;
  @Prop scanHint: string = '';
  @Prop busyDiscoverHdcd: boolean = false;
  @Prop hdcdDiscoverProgress: number = 0;
  @Prop hdcdDiscoverStage: string = '';
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '41823';
  @Prop fullDeviceUdid: string = '';
  @Link manualPortInput: string;

  @Prop showRepoModal: boolean = false;
  @Prop repos: RepoItem[] = [];
  @Prop repoRefreshing: boolean = false;
  @Prop refreshingRepoId: string = '';
  @Prop repoSyncNotice: string = '';
  @Prop repoSyncFailed: boolean = false;
  @Link newRepoName: string;
  @Link newRepoUrl: string;

  @Prop showConflictModal: boolean = false;
  @Prop conflictBundle: string = '';
  @Prop conflictProvisionType: string = 'debug';
  @Prop conflictExistingVersion: string = '';

  @Prop showSignOutModal: boolean = false;
  @Prop showDeleteCertModal: boolean = false;
  @Prop pendingDeleteCert: CertSlot | null = null;
  @Prop filesDir: string = '';

  @Prop activeSettingSheet: string = '';
  @Prop themePref: string = 'system';
  @Prop keepOriginalBundle: boolean = true;
  @Prop useInstallCache: boolean = true;
  @Prop cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  @Prop managedCount: number = 0;
  @Prop historyCount: number = 0;
  @Prop selfUpdateBusy: boolean = false;
  @Prop selfUpdateState: string = 'idle';
  @Prop selfUpdateLatest: string = '';
  @Prop selfUpdateMessage: string = '';
  @Prop incomingHap: IncomingHapGuide | null = null;

  @Prop showLogModal: boolean = false;
  @Prop showXiaoyiDiagModal: boolean = false;
  @Prop activeTab: number = 0;
  @Prop storeAppCount: number = 0;
  @Prop updatableCount: number = 0;
  @Prop storeNotice: string = '';
  @Prop localHapSummary: string = '';
  @Prop loggedIn: boolean = false;
  @Prop oauthSite: string = 'CN';
  @Prop debugCertCount: number = 0;
  @Prop appLogs: Array<AppLogEntry> = [];

  @Prop showDesktopSyncModal: boolean = false;
  @Prop lastSyncSummary: string = '';
  @Prop discoveredDesktops: Array<DesktopPeerInfo> = [];
  @Prop busyConnectLan: boolean = false;
  @Prop lanPaired: boolean = false;
  @Prop selfVersionName: string = '2.0.0';
  @Prop pcOnline: boolean = false;
  @Prop pcActiveLabel: string = '';
  @Prop pcTransport: string = '';
  @Prop pcConnectState: string = 'idle';
  @Prop pcConnectProgress: number = 0;
  @Prop pcConnectStage: string = '';
  @Prop pcConnectDetail: string = '';

  @Prop showRenewSheet: boolean = false;
  @Link queueSeg: number;
  @Prop queue: Array<QueueItem> = [];
  @Prop managedApps: Array<ManagedApp> = [];
  @Prop busyScanManaged: boolean = false;
  @Prop onDeviceStageText: string = '';

  onCloseSelectedApp: () => void = () => {};
  onDownloadAndInspect: (app: StoreApp) => void = () => {};
  onTriggerInstall: (app: StoreApp) => void = () => {};
  onOpenHdcdConfig: () => void = () => {};

  onOpenSystemAbout: () => void = () => {};
  onOpenDevOptions: () => void = () => {};
  onAutoDiscoverHdcd: () => void = () => {};
  onHandshakeAndSavePort: () => void = () => {};
  onCloseHdcdModal: () => void = () => {};

  onRefreshAllRepos: () => void = () => {};
  onRefreshSingleRepo: (repo: RepoItem) => void = () => {};
  onRemoveRepo: (repo: RepoItem) => void = () => {};
  onImportLocalJson: () => void = () => {};
  onAddCustomRepo: () => void = () => {};
  onCloseRepoModal: () => void = () => {};

  onInstallCoexist: () => void = () => {};
  onRecheckAfterUninstall: () => void = () => {};
  onForceOverwrite: () => void = () => {};
  onCloseConflictModal: () => void = () => {};

  onKeepLocalKeySignOut: () => void = () => {};
  onWipeAccountSignOut: () => void = () => {};
  onCloseSignOutModal: () => void = () => {};

  onConfirmDeleteCert: (cert: CertSlot) => void = () => {};
  onCloseDeleteCertModal: () => void = () => {};

  onToast: (msg: string) => void = () => {};

  onChangeTheme: (pref: string) => void = () => {};
  onChangeBundlePolicy: (keepOriginal: boolean) => void = () => {};
  onToggleUseCache: (isOn: boolean) => void = () => {};
  onClearCache: () => void = () => {};
  onCheckSelfUpdate: () => void = () => {};
  onDownloadSelfUpdate: () => void = () => {};
  onCloseSettingsModal: () => void = () => {};
  onInstallIncomingHap: () => void = () => {};
  onOpenIncomingHapLocalSign: () => void = () => {};
  onCloseIncomingHap: () => void = () => {};

  onClearLogs: () => void = () => {};
  onCloseLogModal: () => void = () => {};
  onCloseXiaoyiDiagModal: () => void = () => {};

  onRefreshMdns: () => void = () => {};
  onScanQrPair: () => void = () => {};
  onRegisterDesktopPeer: (peer: DesktopPeerInfo) => void = () => {};
  onResetLanPairKey: () => void = () => {};
  onCloseDesktopSyncModal: () => void = () => {};

  onRemoveQueueItem: (bn: string) => void = () => {};
  onExecuteQueueAll: () => void = () => {};
  onScanInstalledApps: () => void = () => {};
  onBatchRenewExpiring: () => void = () => {};
  onManualRenewApp: (m: ManagedApp) => void = () => {};
  onRemoveManagedApp: (bn: string) => void = () => {};
  onToggleAutoRenew: (idx: number, isOn: boolean) => void = () => {};
  onCloseRenewSheet: () => void = () => {};

  private buildCurrentDiagReport(): string {
    return DiagnosticReportService.buildReport({
      activeTab: this.activeTab,
      appVersion: this.selfVersionName,
      hdcdOnline: this.hdcdOnline,
      hdcdPort: this.hdcdPort,
      fullDeviceUdid: this.fullDeviceUdid,
      lanPaired: this.lanPaired,
      pcOnline: this.pcOnline,
      pcActiveLabel: this.pcActiveLabel,
      lastSyncSummary: this.lastSyncSummary,
      repoCount: this.repos.length,
      storeAppCount: this.storeAppCount,
      updatableCount: this.updatableCount,
      storeNotice: this.storeNotice,
      localHapSummary: this.localHapSummary,
      keepOriginalBundle: this.keepOriginalBundle,
      loggedIn: this.loggedIn,
      oauthSite: this.oauthSite,
      debugCertCount: this.debugCertCount,
      selfUpdateLatest: this.selfUpdateLatest,
      managedCount: this.managedCount,
      historyCount: this.historyCount,
      logs: this.appLogs
    });
  }

  build() {
    Stack() {
      if (this.hasAnyModalOpen()) {
        Column()
          .width('100%')
          .height('100%')
          .onClick(() => {})
      }
      if (this.selectedApp !== null) {
        StoreAppDetailModal({
          app: this.selectedApp,
          hdcdOnline: this.hdcdOnline,
          busyDownloadId: this.busyDownloadId,
          busyOnDeviceInstall: this.busyOnDeviceInstall,
          onDownloadAndInspect: (app: StoreApp) => { this.onDownloadAndInspect(app); },
          onTriggerInstall: (app: StoreApp) => { this.onTriggerInstall(app); },
          onOpenHdcdConfig: () => { this.onCloseSelectedApp(); this.onOpenHdcdConfig(); },
          onClose: () => { this.onCloseSelectedApp(); }
        })
      }
      if (this.showHdcdModal) {
        HdcdProbeModal({
          hdcdOnline: this.hdcdOnline,
          hdcdPort: this.hdcdPort,
          scanHint: this.scanHint,
          busyDiscoverHdcd: this.busyDiscoverHdcd,
          hdcdDiscoverProgress: this.hdcdDiscoverProgress,
          hdcdDiscoverStage: this.hdcdDiscoverStage,
          fullDeviceUdid: this.fullDeviceUdid,
          manualPortInput: $manualPortInput,
          onOpenSystemAbout: () => { this.onOpenSystemAbout(); },
          onOpenDevOptions: () => { this.onOpenDevOptions(); },
          onAutoDiscover: () => { this.onAutoDiscoverHdcd(); },
          onHandshakeAndSave: () => { this.onHandshakeAndSavePort(); },
          onClose: () => { this.onCloseHdcdModal(); }
        })
      }
      if (this.showRepoModal) {
        RepoManagerModal({
          repos: this.repos,
          repoRefreshing: this.repoRefreshing,
          refreshingRepoId: this.refreshingRepoId,
          repoSyncNotice: this.repoSyncNotice,
          repoSyncFailed: this.repoSyncFailed,
          newRepoName: $newRepoName,
          newRepoUrl: $newRepoUrl,
          onRefreshAllRepos: () => { this.onRefreshAllRepos(); },
          onRefreshSingleRepo: (repo: RepoItem) => { this.onRefreshSingleRepo(repo); },
          onRemoveRepo: (repo: RepoItem) => { this.onRemoveRepo(repo); },
          onImportLocalJson: () => { this.onImportLocalJson(); },
          onAddAndFetch: () => { this.onAddCustomRepo(); },
          onClose: () => { this.onCloseRepoModal(); }
        })
      }
      if (this.showConflictModal) {
        ConflictModal({
          conflictBundle: this.conflictBundle,
          conflictProvisionType: this.conflictProvisionType,
          conflictExistingVersion: this.conflictExistingVersion,
          onInstallCoexist: () => { this.onInstallCoexist(); },
          onRecheckAfterUninstall: () => { this.onRecheckAfterUninstall(); },
          onForceOverwrite: () => { this.onForceOverwrite(); },
          onClose: () => { this.onCloseConflictModal(); }
        })
      }
      if (this.showSignOutModal) {
        SignOutModal({
          onKeepLocalKey: () => { this.onKeepLocalKeySignOut(); },
          onWipeAccountDir: () => { this.onWipeAccountSignOut(); },
          onClose: () => { this.onCloseSignOutModal(); }
        })
      }
      if (this.showDeleteCertModal && this.pendingDeleteCert !== null) {
        DeleteCertModal({
          cert: this.pendingDeleteCert,
          onConfirmDelete: (c: CertSlot) => { this.onConfirmDeleteCert(c); },
          onClose: () => { this.onCloseDeleteCertModal(); }
        })
      }
      if (this.activeSettingSheet.length > 0) {
        SettingsModalView({
          sheetType: this.activeSettingSheet,
          themePref: this.themePref,
          keepOriginalBundle: this.keepOriginalBundle,
          useInstallCache: this.useInstallCache,
          cacheStats: this.cacheStats,
          repoCount: this.repos.length,
          managedCount: this.managedCount,
          historyCount: this.historyCount,
          selfVersionName: this.selfVersionName,
          selfUpdateBusy: this.selfUpdateBusy,
          selfUpdateState: this.selfUpdateState,
          selfUpdateLatest: this.selfUpdateLatest,
          selfUpdateMessage: this.selfUpdateMessage,
          onChangeTheme: (pref: string) => { this.onChangeTheme(pref); },
          onChangeBundlePolicy: (keepOriginal: boolean) => { this.onChangeBundlePolicy(keepOriginal); },
          onToggleUseCache: (isOn: boolean) => { this.onToggleUseCache(isOn); },
          onClearCache: () => { this.onClearCache(); },
          onCheckSelfUpdate: () => { this.onCheckSelfUpdate(); },
          onDownloadSelfUpdate: () => { this.onDownloadSelfUpdate(); },
          onClose: () => { this.onCloseSettingsModal(); }
        })
      }
      if (this.showLogModal) {
        LogConsoleModal({
          logs: this.appLogs,
          onClearLogs: () => { this.onClearLogs(); },
          onClose: () => { this.onCloseLogModal(); }
        })
      }
      if (this.showXiaoyiDiagModal) {
        XiaoyiDiagModal({
          activeTab: this.activeTab,
          reportText: this.buildCurrentDiagReport(),
          logs: this.appLogs,
          onToast: (msg: string) => { this.onToast(msg); },
          onClose: () => { this.onCloseXiaoyiDiagModal(); }
        })
      }
      if (this.showDesktopSyncModal) {
        DesktopSyncModal({
          hdcdOnline: this.hdcdOnline,
          hdcdPort: this.hdcdPort,
          lanPort: 18997,
          lastSyncSummary: this.lastSyncSummary,
          discoveredDesktops: this.discoveredDesktops,
          busyConnectLan: this.busyConnectLan,
          lanPaired: this.lanPaired,
          selfVersionName: this.selfVersionName,
          pcOnline: this.pcOnline,
          pcActiveLabel: this.pcActiveLabel,
          pcTransport: this.pcTransport,
          pcConnectState: this.pcConnectState,
          pcConnectProgress: this.pcConnectProgress,
          pcConnectStage: this.pcConnectStage,
          pcConnectDetail: this.pcConnectDetail,
          onRefreshMdns: () => { this.onRefreshMdns(); },
          onScanQrPair: () => { this.onScanQrPair(); },
          onRegisterDesktopPeer: (peer: DesktopPeerInfo) => { this.onRegisterDesktopPeer(peer); },
          onResetLanPairKey: () => { this.onResetLanPairKey(); },
          onClose: () => { this.onCloseDesktopSyncModal(); }
        })
      }
      if (this.showRenewSheet) {
        RenewQueueModal({
          queueSeg: $queueSeg,
          queue: this.queue,
          managedApps: this.managedApps,
          cacheStats: this.cacheStats,
          busyOnDeviceInstall: this.busyOnDeviceInstall,
          busyScanManaged: this.busyScanManaged,
          onDeviceStageText: this.onDeviceStageText,
          onRemoveQueueItem: (bn: string) => { this.onRemoveQueueItem(bn); },
          onExecuteQueueAll: () => { this.onExecuteQueueAll(); },
          onScanInstalledApps: () => { this.onScanInstalledApps(); },
          onBatchRenewExpiring: () => { this.onBatchRenewExpiring(); },
          onManualRenewApp: (m: ManagedApp) => { this.onManualRenewApp(m); },
          onRemoveManagedApp: (bn: string) => { this.onRemoveManagedApp(bn); },
          onToggleAutoRenew: (idx: number, isOn: boolean) => { this.onToggleAutoRenew(idx, isOn); },
          onClearCache: () => { this.onClearCache(); },
          onClose: () => { this.onCloseRenewSheet(); }
        })
      }
      if (this.incomingHap !== null) {
        IncomingHapModal({
          guide: this.incomingHap,
          hdcdOnline: this.hdcdOnline,
          busyInstall: this.busyOnDeviceInstall,
          onInstallNow: () => { this.onInstallIncomingHap(); },
          onOpenLocalSign: () => { this.onOpenIncomingHapLocalSign(); },
          onClose: () => { this.onCloseIncomingHap(); }
        })
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(this.hasAnyModalOpen() ? HitTestMode.Default : HitTestMode.None)
  }

  private hasAnyModalOpen(): boolean {
    return this.selectedApp !== null ||
      this.incomingHap !== null ||
      this.showHdcdModal ||
      this.showRepoModal ||
      this.showConflictModal ||
      this.showSignOutModal ||
      (this.showDeleteCertModal && this.pendingDeleteCert !== null) ||
      this.activeSettingSheet.length > 0 ||
      this.showLogModal ||
      this.showXiaoyiDiagModal ||
      this.showDesktopSyncModal ||
      this.showRenewSheet;
  }
}
