import { AppLogEntry, CertSlot, ManagedApp, QueueItem, RepoItem, SandboxCacheStats, StoreApp } from '../model/UiModels';
import { DiagnosticReportService } from '../services/DiagnosticReportService';
import { DesktopPeerInfo } from '../sync/SyncClient';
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

  @Prop showSettingsModal: boolean = false;
  @Prop themePref: string = 'system';
  @Prop keepOriginalBundle: boolean = true;
  @Prop useInstallCache: boolean = true;
  @Prop cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  @Prop managedCount: number = 0;
  @Prop historyCount: number = 0;

  @Prop showLogModal: boolean = false;
  @Prop showXiaoyiDiagModal: boolean = false;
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

  onOpenSystemAbout: () => void = () => {};
  onOpenDevOptions: () => void = () => {};
  onAutoDiscoverHdcd: () => void = () => {};
  onHandshakeAndSavePort: () => void = () => {};
  onCloseHdcdModal: () => void = () => {};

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
  onCloseSettingsModal: () => void = () => {};

  onClearLogs: () => void = () => {};
  onCloseLogModal: () => void = () => {};
  onOpenXiaoyiDiag: () => void = () => {};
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
      appVersion: this.selfVersionName,
      hdcdOnline: this.hdcdOnline,
      hdcdPort: this.hdcdPort,
      fullDeviceUdid: this.fullDeviceUdid,
      lanPaired: this.lanPaired,
      pcOnline: this.pcOnline,
      pcActiveLabel: this.pcActiveLabel,
      lastSyncSummary: this.lastSyncSummary,
      repoCount: this.repos.length,
      managedCount: this.managedCount,
      historyCount: this.historyCount,
      logs: this.appLogs
    });
  }

  private exportMobileDiagFile(): void {
    const report = this.buildCurrentDiagReport();
    const outPath = DiagnosticReportService.exportToSandboxFile(this.filesDir, report);
    if (outPath) {
      DiagnosticReportService.copyToClipboard(report);
      this.onToast(`已导出诊断文件并同步复制内容：${outPath}`);
    } else {
      this.onToast('导出诊断文件失败');
    }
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
          busyDownloadId: this.busyDownloadId,
          busyOnDeviceInstall: this.busyOnDeviceInstall,
          onDownloadAndInspect: (app: StoreApp) => { this.onDownloadAndInspect(app); },
          onTriggerInstall: (app: StoreApp) => { this.onTriggerInstall(app); },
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
          newRepoName: $newRepoName,
          newRepoUrl: $newRepoUrl,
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
      if (this.showSettingsModal) {
        SettingsModalView({
          themePref: this.themePref,
          keepOriginalBundle: this.keepOriginalBundle,
          useInstallCache: this.useInstallCache,
          cacheStats: this.cacheStats,
          repoCount: this.repos.length,
          managedCount: this.managedCount,
          historyCount: this.historyCount,
          onChangeTheme: (pref: string) => { this.onChangeTheme(pref); },
          onChangeBundlePolicy: (keepOriginal: boolean) => { this.onChangeBundlePolicy(keepOriginal); },
          onToggleUseCache: (isOn: boolean) => { this.onToggleUseCache(isOn); },
          onClearCache: () => { this.onClearCache(); },
          onCopyDiagForXiaoyi: () => { this.onOpenXiaoyiDiag(); },
          onExportDiagFile: () => { this.exportMobileDiagFile(); },
          onClose: () => { this.onCloseSettingsModal(); }
        })
      }
      if (this.showLogModal) {
        LogConsoleModal({
          logs: this.appLogs,
          onCopyForXiaoyi: () => { this.onOpenXiaoyiDiag(); },
          onClearLogs: () => { this.onClearLogs(); },
          onClose: () => { this.onCloseLogModal(); }
        })
      }
      if (this.showXiaoyiDiagModal) {
        XiaoyiDiagModal({
          reportText: this.buildCurrentDiagReport(),
          filesDir: this.filesDir,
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
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(this.hasAnyModalOpen() ? HitTestMode.Default : HitTestMode.None)
  }

  private hasAnyModalOpen(): boolean {
    return this.selectedApp !== null ||
      this.showHdcdModal ||
      this.showRepoModal ||
      this.showConflictModal ||
      this.showSignOutModal ||
      (this.showDeleteCertModal && this.pendingDeleteCert !== null) ||
      this.showSettingsModal ||
      this.showLogModal ||
      this.showXiaoyiDiagModal ||
      this.showDesktopSyncModal ||
      this.showRenewSheet;
  }
}
