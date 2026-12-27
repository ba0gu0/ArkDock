import { deviceInfo } from '@kit.BasicServicesKit';
import { DesktopPeerInfo, getSelfSignatureIdentity } from '../sync/SyncClient';
import { LanSyncServer } from '../sync/LanSyncServer';
import { IncomingSyncEnvelope, SyncPreviewInfo } from '../sync/SyncCoordinator';
import { ArkDockDb, DbLocalSignRecord } from '../storage/ArkDockDb';
import { DevEcoOAuthService } from '../provision/DevEcoOAuthService';
import { CertSlot, ManagedApp, QueueItem, RepoItem, StoreApp } from '../model/UiModels';
import { IndexModalStack } from '../components/IndexModalStack';
import { IndexTabBody } from '../components/IndexTabBody';
import { InstallProgressOverlay } from '../components/InstallProgressBanner';
import { LanPairPinOverlay } from '../components/LanPairPinOverlay';
import { SyncConfirmOverlay } from '../components/SyncConfirmOverlay';
import { OnboardingOverlay } from '../components/OnboardingOverlay';
import { BottomNavBar, SideRailView, WorkspaceTopBar } from '../components/IndexNavChrome';
import { IndexUiState } from '../state/IndexUiState';
import { IndexController, IndexFormBridge } from '../services/IndexController';
import { IndexInstallController } from '../services/IndexInstallController';
import { IndexSyncBridge, IndexSyncController } from '../services/IndexSyncController';
import { IndexActionBridge, IndexActionController } from '../services/IndexActionController';
import { IndexUpdateController } from '../services/IndexUpdateController';
import { PendingHapTransferNotice } from '../services/LanHapPullService';
import { AutoPairResult } from '../services/CloudAccountService';

@Entry
@Component
struct Index {
  @State ui: IndexUiState = new IndexUiState();
  @StorageProp('sideCutoutLeft') sideCutoutLeft: number = 0;
  @StorageProp('sideCutoutRight') sideCutoutRight: number = 0;
  @StorageProp('statusBarTop') statusBarTop: number = 0;
  @State @Watch('onTabChanged') currentTab: number = 0;
  @State queueSeg: number = 1;
  @State manualPortInput: string = '41823';
  @State storeSearch: string = '';
  @State categoryFilter: string = 'all';
  @State statusFilter: string = 'all';
  @State newRepoName: string = '';
  @State newRepoUrl: string = '';
  @State localHapPath: string = '';
  @State localCoexistBundle: string = '';

  @State discoveredDesktops: Array<DesktopPeerInfo> = [];
  @State busyConnectLan: boolean = false;
  @State pendingEnvelope: IncomingSyncEnvelope | null = null;
  @State pendingPreview: SyncPreviewInfo | null = null;
  @State busySyncAction: boolean = false;
  @StorageLink('pendingSyncSeq') @Watch('onPendingSyncSeqChanged') pendingSyncSeq: number = 0;
  @StorageLink('incomingPairSeq') @Watch('onIncomingPairChanged') incomingPairSeq: number = 0;
  @StorageLink('incomingHapSeq') @Watch('onIncomingHapChanged') incomingHapSeq: number = 0;
  @StorageProp('activeLanPairPin') activeLanPairPin: string = '';
  @StorageProp('lanPairKey') @Watch('onLanPairKeyChanged') lanPairKey: string = '';
  private readonly selfVersionName: string = getSelfSignatureIdentity().versionName || '2.0.0';
  private lastHandledSyncSeq: number = 0;
  private lastHandledPairSeq: number = 0;
  private lastHandledHapSeq: number = 0;
  private lastAutoScanAt: number = 0;

  private readonly formBridge: IndexFormBridge = {
    setCurrentTab: (v: number): void => { this.currentTab = v; },
    setManualPort: (v: string): void => { this.manualPortInput = v; },
    setLocalHapPath: (v: string): void => { this.localHapPath = v; },
    setLocalCoexistBundle: (v: string): void => { this.localCoexistBundle = v; },
    setQueueSeg: (v: number): void => { this.queueSeg = v; },
    pairSyncedP12: (oauth: DevEcoOAuthService, p12: string, cer: string): Promise<AutoPairResult> =>
      this.tryPairSyncedP12(oauth, p12, cer)
  };
  private readonly syncBridge: IndexSyncBridge = {
    getManualPort: (): string => this.manualPortInput,
    setManualPort: (v: string): void => { this.manualPortInput = v; },
    getDiscoveredDesktops: (): Array<DesktopPeerInfo> => this.discoveredDesktops,
    setDiscoveredDesktops: (v: Array<DesktopPeerInfo>): void => { this.discoveredDesktops = v; },
    getBusyConnectLan: (): boolean => this.busyConnectLan,
    setBusyConnectLan: (v: boolean): void => { this.busyConnectLan = v; },
    getPendingEnvelope: (): IncomingSyncEnvelope | null => this.pendingEnvelope,
    setPendingEnvelope: (v: IncomingSyncEnvelope | null): void => { this.pendingEnvelope = v; },
    setPendingPreview: (v: SyncPreviewInfo | null): void => { this.pendingPreview = v; },
    getBusySyncAction: (): boolean => this.busySyncAction,
    setBusySyncAction: (v: boolean): void => { this.busySyncAction = v; },
    onIncomingPcHap: (h: string, p: number, u: string, k: string, n: PendingHapTransferNotice): void => { void this.upd.handleIncomingPcHap(h, p, u, k, n); }
  };
  private readonly actionBridge: IndexActionBridge = {
    setCurrentTab: (v: number): void => { this.currentTab = v; },
    getLocalHapPath: (): string => this.localHapPath,
    setLocalHapPath: (v: string): void => { this.localHapPath = v; },
    getLocalCoexistBundle: (): string => this.localCoexistBundle,
    setLocalCoexistBundle: (v: string): void => { this.localCoexistBundle = v; },
    getNewRepoName: (): string => this.newRepoName,
    setNewRepoName: (v: string): void => { this.newRepoName = v; },
    getNewRepoUrl: (): string => this.newRepoUrl,
    setNewRepoUrl: (v: string): void => { this.newRepoUrl = v; }
  };
  private ctrl: IndexController = new IndexController(this.ui, this.formBridge);
  private inst: IndexInstallController = new IndexInstallController(this.ui, this.ctrl, this.formBridge);
  private sync: IndexSyncController = new IndexSyncController(this.ui, this.ctrl, this.inst, this.syncBridge);
  private act: IndexActionController = new IndexActionController(this.ui, this.ctrl, this.inst, this.actionBridge);
  private upd: IndexUpdateController = new IndexUpdateController(this.ui, this.ctrl, this.inst, this.actionBridge);

  aboutToAppear(): void {
    // 确保控制器持有 @State 响应式代理对象，避免子控制器修改 ui 字段不触发重渲染
    this.ctrl = new IndexController(this.ui, this.formBridge);
    this.inst = new IndexInstallController(this.ui, this.ctrl, this.formBridge);
    this.sync = new IndexSyncController(this.ui, this.ctrl, this.inst, this.syncBridge);
    this.act = new IndexActionController(this.ui, this.ctrl, this.inst, this.actionBridge);
    this.upd = new IndexUpdateController(this.ui, this.ctrl, this.inst, this.actionBridge);
    try {
      this.ui.deviceModelName = deviceInfo.marketName || deviceInfo.productModel || 'HarmonyOS 设备';
    } catch (err) {
      this.ui.deviceModelName = 'HarmonyOS 设备';
      this.ctrl.appendLog('info', `读取设备型号失败: ${String(err)}`);
    }
    void this.ctrl.hydrateFromDb(() => {
      void this.inst.scanInstalledDebugApps(true);
      void this.sync.checkFirstRunOnboarding();
    }).then(() => {
      this.sync.startDesktopHeartbeat();
      this.onIncomingPairChanged();
      this.onIncomingHapChanged();
    });
    LanSyncServer.setDesktopFoundListener((peers: Array<DesktopPeerInfo>) => {
      this.sync.handleUdpPeersUpdated(peers);
    });
    this.onPendingSyncSeqChanged();
  }

  aboutToDisappear(): void { this.sync.stopDesktopHeartbeat(); }

  onPageShow(): void {
    this.sync.startDesktopHeartbeat();
    void this.sync.reprobeHdcdSilently();
  }

  onPageHide(): void { this.sync.stopDesktopHeartbeat(); }

  private triggerAutoDeviceAppScan(): void {
    const now = Date.now();
    if (!this.ui.hdcdOnline || this.ui.repoRefreshing || this.ui.busyStoreCheck || this.ui.busyScanManaged || now - this.lastAutoScanAt < 6000) {
      return;
    }
    this.lastAutoScanAt = now;
    void this.inst.scanInstalledDebugApps(true);
  }

  private onTabChanged(): void {
    if (this.currentTab === 1 || this.currentTab === 2) {
      this.triggerAutoDeviceAppScan();
    }
  }

  onBackPress(): boolean {
    if (this.ui.busyOnDeviceInstall || this.ui.busyDownloadId.length > 0) {
      this.ctrl.showToast('正在执行下载/签名安装，请稍候完成');
      return true;
    }
    if (this.ui.installResultState !== 'idle') { this.inst.dismissInstallResult(); return true; }
    if (this.activeLanPairPin.length > 0) { LanSyncServer.cancelActivePinPair(); return true; }
    if (this.pendingEnvelope !== null && !this.busySyncAction) { void this.sync.handleRejectEnvelope(); return true; }
    if (this.ui.showXiaoyiDiagModal) { this.ui.showXiaoyiDiagModal = false; return true; }
    if (this.ui.showRenewSheet) { this.ui.showRenewSheet = false; return true; }
    if (this.ui.showDesktopSyncModal) { this.ui.showDesktopSyncModal = false; return true; }
    if (this.ui.showLogModal) { this.ui.showLogModal = false; return true; }
    if (this.ui.activeSettingSheet.length > 0) { this.ui.activeSettingSheet = ''; return true; }
    if (this.ui.showDeleteCertModal) { this.ui.showDeleteCertModal = false; return true; }
    if (this.ui.showSignOutModal) { this.ui.showSignOutModal = false; return true; }
    if (this.ui.showConflictModal) { this.ui.showConflictModal = false; return true; }
    if (this.ui.showRepoModal) { this.ui.showRepoModal = false; return true; }
    if (this.ui.showHdcdModal) { this.ui.showHdcdModal = false; return true; }
    if (this.ui.selectedApp !== null) { this.ui.selectedApp = null; return true; }
    if (this.ui.showOnboarding) { this.ui.showOnboarding = false; return true; }
    if (this.currentTab !== 0) { this.currentTab = 0; return true; }
    return false;
  }

  private async tryPairSyncedP12(oauth: DevEcoOAuthService, syncedP12: string, syncedCer: string): Promise<AutoPairResult> {
    const savedPwd = ArkDockDb.isReady() ? (await ArkDockDb.getSetting('syncedKeystorePwd', '')).trim() : '';
    const savedAlias = ArkDockDb.isReady() ? (await ArkDockDb.getSetting('syncedKeyAlias', '')).trim() : '';
    const pwd = savedPwd.length > 0 ? savedPwd : 'ArkDockDebug123!';
    const alias = savedAlias.length > 0 ? savedAlias : 'debugkey';
    const pair = await oauth.pairLocalKeystore(syncedP12, pwd, alias, pwd, syncedCer);
    return { ok: pair.ok, matched: pair.matched, certId: pair.certId, certName: pair.certName, pubKeySha256: pair.pubKeySha256 };
  }

  private onIncomingPairChanged(): void {
    if (this.incomingPairSeq <= 0 || this.incomingPairSeq === this.lastHandledPairSeq) return;
    const uri = AppStorage.get<string>('incomingPairUri') ?? '';
    if (!uri) return;
    this.lastHandledPairSeq = this.incomingPairSeq;
    void this.sync.handleIncomingPairUri(uri);
  }

  private onIncomingHapChanged(): void {
    if (this.incomingHapSeq <= 0 || this.incomingHapSeq === this.lastHandledHapSeq) return;
    const hapPath = AppStorage.get<string>('incomingHapPath') ?? '';
    if (!hapPath) return;
    this.lastHandledHapSeq = this.incomingHapSeq;
    this.act.handleIncomingHapPath(hapPath);
  }

  private onLanPairKeyChanged(): void {
    if (this.lanPairKey.length === 64) {
      if (this.ui.pcConnectState === 'success' && this.ui.pcConnectStage.includes('等待')) {
        this.ui.pcConnectStage = '局域网安全配对完成';
        this.ui.pcConnectDetail = '已建立加密同步通道，后续电脑 IP 变化重扫可直接重连';
      }
      void this.sync.refreshDesktopLiveness(false);
    }
  }

  private onPendingSyncSeqChanged(): void {
    if (this.pendingSyncSeq <= 0 || this.pendingSyncSeq === this.lastHandledSyncSeq) return;
    const raw = AppStorage.get<string>('pendingSyncEnvelopeJson') ?? '';
    if (!raw) return;
    this.lastHandledSyncSeq = this.pendingSyncSeq;
    this.sync.handlePendingSyncEnvelope(raw);
  }

  @Builder
  MainWorkspace() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        WorkspaceTopBar({
          rail: this.ui.isWideLayout(),
          currentTab: this.currentTab,
          onOpenXiaoyiHelp: () => { this.ui.showXiaoyiDiagModal = true; }
        })

        IndexTabBody({
          currentTab: this.currentTab, deviceModelName: this.ui.deviceModelName,
          hdcdOnline: this.ui.hdcdOnline, hdcdPort: this.ui.hdcdPort, huksSynced: this.ui.huksSynced,
          pcOnline: this.ui.pcOnline, pcTransport: this.ui.pcTransport,
          loggedIn: this.ui.loggedIn, accountName: this.ui.accountName,
          accountUserId: this.ui.accountUserId, accountAvatarUrl: this.ui.accountAvatarUrl,
          realName: this.ui.realName, oauthSite: this.ui.oauthSite,
          certSha256: this.ui.certSha256, fullDeviceUdid: this.ui.fullDeviceUdid,
          sealedCreds: this.ui.sealedCreds, certs: this.ui.certs, agcDevices: this.ui.agcDevices,
          apps: this.ui.apps, repos: this.ui.repos,
          storeNotice: this.ui.storeNotice, storeBusy: this.ui.busyStoreCheck || this.ui.repoRefreshing,
          onCheckUpdates: () => { void this.ctrl.runStoreTask(() => this.inst.scanInstalledDebugApps(true)); },
          queueCount: this.ui.queue.length, managedApps: this.ui.managedApps,
          wideLayout: this.ui.isWideLayout(), compactLayout: this.ui.winHeight < 440,
          busyScanManaged: this.ui.busyScanManaged, busyBatchRenew: this.ui.busyBatchRenew,
          busyDownloadId: this.ui.busyDownloadId, busyInstallAppId: this.ui.busyInstallAppId,
          busyOnDeviceInstall: this.ui.busyOnDeviceInstall, busyOAuth: this.ui.busyOAuth,
          busyCertRefresh: this.ui.busyCertRefresh, busyDeviceRefresh: this.ui.busyDeviceRefresh,
          selfVersionName: this.selfVersionName, selfUpdateLatest: this.ui.selfUpdateLatest, selfUpdateBusy: this.ui.selfUpdateBusy,
          themePref: this.ui.themePref, useInstallCache: this.ui.useInstallCache, cacheTotalLabel: this.ui.cacheStats.totalLabel,
          onDeviceStageText: this.ui.onDeviceStageText, keepOriginalBundle: this.ui.keepOriginalBundle,
          lastInspectMeta: this.ui.lastInspectMeta, localSignHistory: this.ui.localSignHistory,
          installedBundles: this.ui.installedBundles,
          storeSearch: $storeSearch, categoryFilter: $categoryFilter,
          statusFilter: $statusFilter,
          localHapPath: this.localHapPath,
          onEditPath: (path: string) => { this.act.editLocalPath(path); },
          localCoexistBundle: $localCoexistBundle,
          onOpenHdcdConfig: () => { this.manualPortInput = this.ui.hdcdPort; this.ui.showHdcdModal = true; },
          onOpenRenewSheet: () => { this.ui.showRenewSheet = true; this.triggerAutoDeviceAppScan(); },
          onOpenDesktopSync: () => { this.sync.resetConnectCard(); this.ui.showDesktopSyncModal = true; void this.sync.refreshDesktopLiveness(true); },
          onQuickScanQr: () => { this.sync.resetConnectCard(); void this.sync.handleScanQrPair(); },
          onOpenOnboarding: () => { this.ui.showOnboarding = true; },
          onNavigateTab: (t: number) => { this.currentTab = t; },
          onNavigateStoreUpdatable: () => {
            this.storeSearch = ''; this.categoryFilter = 'all';
            this.statusFilter = 'updatable'; this.currentTab = 1;
          },
          onQuickPickLocalHap: () => { this.currentTab = 2; void this.inst.handlePickLocalHap(); },
          onQuickScanInstalled: () => { void this.inst.scanInstalledDebugApps(false); },
          onOpenLogConsole: () => { this.ui.showLogModal = true; },
          onOpenSettingSheet: (sheet: string) => {
            if (sheet === 'cache') this.ctrl.refreshCacheStats();
            this.ui.activeSettingSheet = sheet;
            if (sheet === 'update' && !this.ui.selfUpdateBusy && this.ui.selfUpdateState === 'idle') {
              void this.upd.handleCheckSelfUpdate(this.selfVersionName);
            }
          },
          onSelectApp: (app: StoreApp) => { this.ui.selectedApp = app; },
          onTriggerInstall: (app: StoreApp) => { void this.inst.triggerInstall(app); },
          onLaunchBundle: (bn: string) => { void this.inst.handleLaunchBundle(bn); },
          onOpenRepoModal: () => { this.ui.repoSyncNotice = ''; this.ui.repoSyncFailed = false; this.ui.showRepoModal = true; },
          onPickLocalHap: () => { void this.inst.handlePickLocalHap(); },
          onInspectLocalPath: () => { this.act.handleInspectLocalPath(); },
          onRewriteCoexist: () => { void this.act.handleRewriteCoexist(); },
          onEnqueueLocal: () => { this.act.handleEnqueueLocal(); },
          onSignAndInstallLocal: () => { void this.act.handleSignAndInstallLocal(); },
          onShareLocalHap: () => { void this.act.handleShareLocalHap(); },
          onClearHistory: async () => { await ArkDockDb.clearLocalSignHistory(); this.ui.localSignHistory = []; this.ctrl.showToast('已清空本地自签历史'); },
          onLoadHistoryItem: (rec: DbLocalSignRecord) => { this.act.handleLoadHistoryItem(rec); },
          onReinstallHistoryItem: (rec: DbLocalSignRecord) => { void this.act.handleReinstallHistoryItem(rec); },
          onShareHistoryItem: (rec: DbLocalSignRecord) => { void this.act.handleShareHistoryItem(rec); },
          onDeleteHistoryItem: (rec: DbLocalSignRecord) => { void this.act.handleDeleteHistoryItem(rec); },
          onChangeOAuthSite: (site: string) => {
            this.ui.oauthSite = site;
            if (ArkDockDb.isReady()) void ArkDockDb.setSetting('oauthSite', site);
            this.ctrl.showToast(`已切换 OAuth 站点为 ${site}`);
          },
          onLoginOAuth: () => { void this.ctrl.loginHuaweiOAuth(); },
          onCancelOAuth: () => { const o = this.ctrl.getOAuthService(); if (o) { o.cancelLogin(); this.ui.busyOAuth = false; this.ctrl.showToast('已取消 OAuth 登录'); } },
          onOpenSignOut: () => { this.ui.showSignOutModal = true; },
          onRefreshCerts: () => { void this.ctrl.refreshCloudCerts(false); },
          onRefreshDevices: () => { void this.ctrl.refreshAgcDevices(false); },
          onDeleteCert: (c: CertSlot) => { if (c.id) { this.ui.pendingDeleteCert = c; this.ui.showDeleteCertModal = true; } }
        })
      }.width('100%').height('100%')

      if (!this.ui.isWideLayout()) {
        BottomNavBar({
          currentTab: $currentTab,
          queueBadgeCount: this.ui.queue.length + this.ui.getExpiringCount()
        })
      }
    }.layoutWeight(1).height('100%').padding({ top: this.statusBarTop }).backgroundColor($r('app.color.bg_page'))
  }

  build() {
    Stack() {
      Row() {
        if (this.ui.isWideLayout()) {
          SideRailView({
            currentTab: $currentTab,
            compact: this.ui.winHeight < 380,
            queueBadgeCount: this.ui.queue.length + this.ui.getExpiringCount()
          })
        }
        this.MainWorkspace()
      }
      .width('100%').height('100%')
      .onAreaChange((_, n: Area) => {
        this.ui.winWidth = Number(n.width);
        this.ui.winHeight = Number(n.height);
        AppStorage.setOrCreate('isWideLayout', this.ui.isWideLayout());
      })

      IndexModalStack({
        selectedApp: this.ui.selectedApp, busyDownloadId: this.ui.busyDownloadId, busyOnDeviceInstall: this.ui.busyOnDeviceInstall,
        showHdcdModal: this.ui.showHdcdModal, scanHint: this.ui.scanHint, busyDiscoverHdcd: this.ui.busyDiscoverHdcd,
        hdcdDiscoverProgress: this.ui.hdcdDiscoverProgress, hdcdDiscoverStage: this.ui.hdcdDiscoverStage,
        hdcdOnline: this.ui.hdcdOnline, hdcdPort: this.ui.hdcdPort,
        fullDeviceUdid: this.ui.fullDeviceUdid, manualPortInput: $manualPortInput,
        showRepoModal: this.ui.showRepoModal, repos: this.ui.repos, repoRefreshing: this.ui.repoRefreshing,
        refreshingRepoId: this.ui.refreshingRepoId, repoSyncNotice: this.ui.repoSyncNotice, repoSyncFailed: this.ui.repoSyncFailed,
        newRepoName: $newRepoName, newRepoUrl: $newRepoUrl, showConflictModal: this.ui.showConflictModal,
        conflictBundle: this.ui.conflictBundle, conflictProvisionType: this.ui.conflictProvisionType,
        conflictExistingVersion: this.ui.conflictExistingVersion, showSignOutModal: this.ui.showSignOutModal,
        showDeleteCertModal: this.ui.showDeleteCertModal, pendingDeleteCert: this.ui.pendingDeleteCert,
        filesDir: AppStorage.get<string>('sandboxFilesDir') ?? '',
        activeSettingSheet: this.ui.activeSettingSheet, themePref: this.ui.themePref, keepOriginalBundle: this.ui.keepOriginalBundle,
        useInstallCache: this.ui.useInstallCache, cacheStats: this.ui.cacheStats, managedCount: this.ui.managedApps.length,
        historyCount: this.ui.localSignHistory.length, selfUpdateBusy: this.ui.selfUpdateBusy, selfUpdateState: this.ui.selfUpdateState,
        selfUpdateLatest: this.ui.selfUpdateLatest, selfUpdateMessage: this.ui.selfUpdateMessage, incomingHap: this.ui.incomingHap,
        showLogModal: this.ui.showLogModal, showXiaoyiDiagModal: this.ui.showXiaoyiDiagModal, activeTab: this.currentTab,
        storeAppCount: this.ui.apps.length, updatableCount: this.ui.apps.filter((a: StoreApp) => Boolean(a.hasUpdate)).length,
        storeNotice: this.ui.storeNotice, loggedIn: this.ui.loggedIn, oauthSite: this.ui.oauthSite,
        localHapSummary: this.ui.lastInspectMeta?.ok
          ? `${this.ui.lastInspectMeta.bundleName} v${this.ui.lastInspectMeta.versionName} (${this.ui.lastInspectMeta.aclRiskLevel})`
          : this.localHapPath,
        debugCertCount: this.ui.certs.filter((c: CertSlot) => c.certType === '1' || !c.certType).length, appLogs: this.ui.appLogs,
        showDesktopSyncModal: this.ui.showDesktopSyncModal, lastSyncSummary: this.ui.lastSyncSummary,
        discoveredDesktops: this.discoveredDesktops, busyConnectLan: this.busyConnectLan,
        lanPaired: this.lanPairKey.length === 64, selfVersionName: this.selfVersionName,
        pcOnline: this.ui.pcOnline, pcActiveLabel: this.ui.pcActiveLabel, pcTransport: this.ui.pcTransport,
        pcConnectState: this.ui.pcConnectState, pcConnectProgress: this.ui.pcConnectProgress,
        pcConnectStage: this.ui.pcConnectStage, pcConnectDetail: this.ui.pcConnectDetail,
        showRenewSheet: this.ui.showRenewSheet, queueSeg: $queueSeg, queue: this.ui.queue, managedApps: this.ui.managedApps,
        busyScanManaged: this.ui.busyScanManaged, onDeviceStageText: this.ui.onDeviceStageText,
        onCloseSelectedApp: () => { this.ui.selectedApp = null; },
        onDownloadAndInspect: (app: StoreApp) => { void this.act.handleDownloadAndInspect(app); },
        onTriggerInstall: (app: StoreApp) => { void this.inst.triggerInstall(app); },
        onOpenHdcdConfig: () => { this.manualPortInput = this.ui.hdcdPort; this.ui.showHdcdModal = true; }, onOpenSystemAbout: () => { void this.sync.handleOpenSystemAbout(); },
        onOpenDevOptions: () => { void this.sync.handleOpenDevOptions(); },
        onAutoDiscoverHdcd: () => { void this.sync.handleAutoDiscoverHdcd(); },
        onHandshakeAndSavePort: () => { void this.sync.handleHandshakeAndSavePort(); },
        onCloseHdcdModal: () => { this.ui.showHdcdModal = false; },
        onRefreshAllRepos: () => { void this.act.handleRefreshRepos(); },
        onRefreshSingleRepo: (r: RepoItem) => { void this.act.handleRefreshRepos(r); },
        onRemoveRepo: (r: RepoItem) => { void this.act.handleRemoveRepo(r); },
        onImportLocalJson: () => { void this.act.handleImportLocalJson(); },
        onAddCustomRepo: () => { void this.act.handleAddCustomRepo(); },
        onCloseRepoModal: () => { this.ui.showRepoModal = false; },
        onInstallCoexist: () => { void this.act.handleInstallCoexist(); },
        onRecheckAfterUninstall: () => { void this.act.handleRecheckAfterUninstall(); },
        onForceOverwrite: () => { void this.act.handleForceOverwrite(); },
        onCloseConflictModal: () => { this.ui.showConflictModal = false; },
        onKeepLocalKeySignOut: () => { void this.act.handleKeepLocalKeySignOut(); },
        onWipeAccountSignOut: () => { void this.act.handleWipeAccountSignOut(); },
        onCloseSignOutModal: () => { this.ui.showSignOutModal = false; },
        onConfirmDeleteCert: (target: CertSlot) => { void this.act.handleConfirmDeleteCert(target); },
        onCloseDeleteCertModal: () => { this.ui.showDeleteCertModal = false; this.ui.pendingDeleteCert = null; },
        onToast: (msg: string) => { this.ctrl.showToast(msg); },
        onChangeTheme: (pref: string) => {
          this.ctrl.applyThemePref(pref, true);
          this.ctrl.showToast(`主题已切换为：${pref === 'light' ? '浅色' : pref === 'dark' ? '深色' : '跟随系统'}`);
        },
        onChangeBundlePolicy: (keepOriginal: boolean) => {
          this.ui.keepOriginalBundle = keepOriginal;
          if (ArkDockDb.isReady()) void ArkDockDb.setSetting('keepOriginalBundle', keepOriginal ? 'true' : 'false');
          this.ctrl.showToast(`默认包名策略：${keepOriginal ? '保留原包名' : '自动共存包名'}`);
        },
        onToggleUseCache: (isOn: boolean) => {
          this.ui.useInstallCache = isOn;
          if (ArkDockDb.isReady()) void ArkDockDb.setSetting('useInstallCache', isOn ? 'true' : 'false');
          this.ctrl.showToast(`安装复用本地缓存已${isOn ? '开启' : '关闭'}`);
        },
        onClearCache: () => { this.inst.handleClearCache(); }, onCloseSettingsModal: () => { this.ui.activeSettingSheet = ''; },
        onCheckSelfUpdate: () => { void this.upd.handleCheckSelfUpdate(this.selfVersionName); },
        onDownloadSelfUpdate: () => { void this.upd.handleDownloadSelfUpdate(); },
        onInstallIncomingHap: () => { this.upd.handleInstallIncomingHapNow(); },
        onOpenIncomingHapLocalSign: () => { this.upd.handleOpenIncomingHapInLocalSign(); },
        onCloseIncomingHap: () => { this.ui.incomingHap = null; },
        onClearLogs: () => { this.ui.appLogs = []; this.ctrl.showToast('已清空运行日志'); }, onCloseLogModal: () => { this.ui.showLogModal = false; },
        onCloseXiaoyiDiagModal: () => { this.ui.showXiaoyiDiagModal = false; }, onRefreshMdns: () => { this.sync.handleRefreshMdns(); },
        onScanQrPair: () => { void this.sync.handleScanQrPair(); }, onRegisterDesktopPeer: (peer: DesktopPeerInfo) => { void this.sync.handleRegisterDesktopPeer(peer); },
        onResetLanPairKey: () => { void this.sync.handleResetLanPairKey(); }, onCloseDesktopSyncModal: () => { this.sync.resetConnectCard(); this.ui.showDesktopSyncModal = false; },
        onRemoveQueueItem: (bn: string) => { this.ui.queue = this.ui.queue.filter((q: QueueItem) => q.bundleName !== bn); },
        onExecuteQueueAll: () => { void this.inst.executeQueueAll(); },
        onScanInstalledApps: () => { void this.inst.scanInstalledDebugApps(false); },
        onBatchRenewExpiring: () => { void this.inst.handleBatchRenewExpiring(); },
        onManualRenewApp: (m: ManagedApp) => { void this.inst.handleManualRenewApp(m); },
        onRemoveManagedApp: (bn: string) => { void this.act.handleRemoveManagedApp(bn); },
        onToggleAutoRenew: (idx: number, isOn: boolean) => { this.act.handleToggleAutoRenew(idx, isOn); },
        onCloseRenewSheet: () => { this.ui.showRenewSheet = false; }
      })

      if (this.ui.showOnboarding) {
        OnboardingOverlay({
          hdcdOnline: this.ui.hdcdOnline,
          hdcdPort: this.ui.hdcdPort,
          busyDiscoverHdcd: this.ui.busyDiscoverHdcd,
          hdcdDiscoverProgress: this.ui.hdcdDiscoverProgress,
          hdcdDiscoverStage: this.ui.hdcdDiscoverStage,
          onOpenSystemAbout: () => { void this.sync.handleOpenSystemAbout(); },
          onOpenDevOptions: () => { void this.sync.handleOpenDevOptions(); },
          onAutoDiscoverHdcd: () => { void this.sync.handleAutoDiscoverHdcd(); },
          onOpenDesktopSync: () => { this.sync.resetConnectCard(); this.ui.showDesktopSyncModal = true; void this.sync.refreshDesktopLiveness(true); },
          onLoginHuawei: () => { this.currentTab = 3; void this.ctrl.loginHuaweiOAuth(); },
          onFinish: () => { this.sync.finishOnboarding(); }
        })
      }

      if ((this.ui.busyOnDeviceInstall || this.ui.busyDownloadId.length > 0 ||
        this.ui.busyInstallAppId.length > 0 || this.ui.onDeviceStageText.length > 0 ||
        this.ui.installResultState !== 'idle') &&
        !this.ui.showConflictModal) {
        InstallProgressOverlay({
          stageText: this.ui.onDeviceStageText || (this.ui.busyDownloadId.length > 0 ? '正在下载安装包…' : '正在签名并安装…'),
          isStoreDownload: this.ui.busyDownloadId.length > 0, isInstalling: this.ui.busyOnDeviceInstall || this.ui.busyInstallAppId.length > 0 || this.ui.installResultState !== 'idle',
          downloadPercent: this.ui.downloadPercent, downloadSpeedText: this.ui.downloadSpeedText, downloadSizeText: this.ui.downloadSizeText,
          resultState: this.ui.installResultState,
          resultTitle: this.ui.installResultTitle,
          resultAppName: this.ui.installResultAppName,
          resultBundle: this.ui.installResultBundle,
          resultVersion: this.ui.installResultVersion,
          resultDetail: this.ui.installResultDetail,
          onLaunchInstalled: (bn: string) => { void this.inst.handleLaunchBundle(bn); },
          onConfirmClose: () => { this.inst.dismissInstallResult(); }
        })
      }

      if (this.pendingEnvelope !== null && this.pendingPreview !== null) {
        SyncConfirmOverlay({
          preview: this.pendingPreview, busy: this.busySyncAction,
          onConfirm: () => { if (this.pendingEnvelope) void this.sync.runEnvelopeSync(this.pendingEnvelope, true); },
          onReject: () => { void this.sync.handleRejectEnvelope(); }
        })
      }

      if (this.activeLanPairPin.length > 0) {
        LanPairPinOverlay({ pin6: this.activeLanPairPin, onCancel: () => { LanSyncServer.cancelActivePinPair(); } })
      }

      if (this.ui.toastText.length > 0) {
        Column() {
          Row({ space: 8 }) {
            Row()
              .width(7).height(7).borderRadius(4)
              .backgroundColor(
                this.ui.toastTone === 'ok' ? $r('app.color.success')
                  : this.ui.toastTone === 'warn' ? $r('app.color.warn')
                    : this.ui.toastTone === 'err' ? $r('app.color.danger')
                      : $r('app.color.brand')
              )
            Text(this.ui.toastText)
              .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor($r('app.color.toast_text'))
              .constraintSize({ maxWidth: '78%' })
          }
          .alignItems(VerticalAlign.Center)
          .backgroundColor($r('app.color.toast_bg'))
          .border({ width: 1, color: $r('app.color.toast_border') })
          .padding({ left: 14, right: 16, top: 10, bottom: 10 }).borderRadius(22)
          .shadow({ radius: 16, color: 'rgba(15, 23, 42, 0.14)', offsetX: 0, offsetY: 6 })
          .onClick(() => { this.ui.toastText = ''; })
        }
        .width('100%').height('100%').padding({ top: this.statusBarTop + 12, left: 18, right: 18 })
        .alignItems(HorizontalAlign.Center).justifyContent(FlexAlign.Start)
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%').height('100%')
    .padding({ left: this.sideCutoutLeft, right: this.sideCutoutRight })
    .backgroundColor($r('app.color.bg_page'))
  }
}
