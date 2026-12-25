import { HapMetaResult } from '../native/CoreBridge';
import { DbLocalSignRecord } from '../storage/ArkDockDb';
import {
  AgcDeviceItem, CertSlot, ManagedApp, RepoItem, StoreApp
} from '../model/UiModels';
import { DashboardTabView } from './DashboardTabView';
import { StoreTabView } from './StoreTabView';
import { LocalSignTabView } from './LocalSignTabView';
import { AccountTabView } from './AccountTabView';

@Component
export struct IndexTabBody {
  @Prop currentTab: number = 0;
  @Prop deviceModelName: string = '';
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '';
  @Prop huksSynced: boolean = false;
  @Prop pcOnline: boolean = false;
  @Prop pcTransport: string = '';
  @Prop loggedIn: boolean = false;
  @Prop accountName: string = '';
  @Prop accountUserId: string = '';
  @Prop accountAvatarUrl: string = '';
  @Prop realName: boolean = false;
  @Prop oauthSite: string = 'CN';
  @Prop certSha256: string = '';
  @Prop fullDeviceUdid: string = '';
  @Prop sealedCreds: Array<string> = [];
  @Prop certs: CertSlot[] = [];
  @Prop agcDevices: AgcDeviceItem[] = [];
  @Prop apps: StoreApp[] = [];
  @Prop repos: RepoItem[] = [];
  @Prop storeNotice: string = '';
  @Prop storeBusy: boolean = false;
  onCheckUpdates: () => void = () => {};
  @Prop queueCount: number = 0;
  @Prop managedApps: ManagedApp[] = [];
  @Prop wideLayout: boolean = false;
  @Prop compactLayout: boolean = false;
  @Prop busyScanManaged: boolean = false;
  @Prop busyBatchRenew: boolean = false;
  @Prop busyDownloadId: string = '';
  @Prop busyInstallAppId: string = '';
  @Prop busyOnDeviceInstall: boolean = false;
  @Prop busyOAuth: boolean = false;
  @Prop busyCertRefresh: boolean = false;
  @Prop busyDeviceRefresh: boolean = false;
  @Prop selfVersionName: string = '2.0.0';
  @Prop selfUpdateLatest: string = '';
  @Prop selfUpdateBusy: boolean = false;
  @Prop themePref: string = 'system';
  @Prop useInstallCache: boolean = true;
  @Prop cacheTotalLabel: string = '0 KB';
  @Prop onDeviceStageText: string = '';
  @Prop keepOriginalBundle: boolean = true;
  @Prop lastInspectMeta: HapMetaResult | null = null;
  @Prop localSignHistory: Array<DbLocalSignRecord> = [];
  @Prop installedBundles: Array<string> = [];

  @Link storeSearch: string;
  @Link categoryFilter: string;
  @Link statusFilter: string;
  @Prop localHapPath: string = '';
  onEditPath: (path: string) => void = () => {};
  @Link localCoexistBundle: string;

  onOpenHdcdConfig: () => void = () => {};
  onOpenRenewSheet: () => void = () => {};
  onOpenDesktopSync: () => void = () => {};
  onQuickScanQr: () => void = () => {};
  onOpenOnboarding: () => void = () => {};
  onNavigateTab: (tabIdx: number) => void = () => {};
  onNavigateStoreUpdatable: () => void = () => {};
  onQuickPickLocalHap: () => void = () => {};
  onQuickScanInstalled: () => void = () => {};
  onOpenLogConsole: () => void = () => {};
  onOpenSettingSheet: (sheet: string) => void = () => {};

  onSelectApp: (app: StoreApp) => void = () => {};
  onTriggerInstall: (app: StoreApp) => void = () => {};
  onLaunchBundle: (bn: string) => void = () => {};
  onOpenRepoModal: () => void = () => {};

  onPickLocalHap: () => void = () => {};
  onInspectLocalPath: () => void = () => {};
  onRewriteCoexist: () => void = () => {};
  onEnqueueLocal: () => void = () => {};
  onSignAndInstallLocal: () => void = () => {};
  onShareLocalHap: () => void = () => {};
  onClearHistory: () => void = () => {};
  onLoadHistoryItem: (rec: DbLocalSignRecord) => void = () => {};
  onReinstallHistoryItem: (rec: DbLocalSignRecord) => void = () => {};
  onShareHistoryItem: (rec: DbLocalSignRecord) => void = () => {};
  onDeleteHistoryItem: (rec: DbLocalSignRecord) => void = () => {};

  onChangeOAuthSite: (site: string) => void = () => {};
  onLoginOAuth: () => void = () => {};
  onCancelOAuth: () => void = () => {};
  onOpenSignOut: () => void = () => {};
  onRefreshCerts: () => void = () => {};
  onRefreshDevices: () => void = () => {};
  onDeleteCert: (c: CertSlot) => void = () => {};

  build() {
    Column() {
      if (this.currentTab === 0) {
        DashboardTabView({
          deviceModel: this.deviceModelName,
          hdcdOnline: this.hdcdOnline,
          hdcdPort: this.hdcdPort,
          huksSynced: this.huksSynced,
          pcOnline: this.pcOnline,
          pcTransport: this.pcTransport,
          realName: this.realName,
          managedApps: this.managedApps,
          expiringCount: this.managedApps.filter((m: ManagedApp) => m.daysLeft <= 7).length,
          queueCount: this.queueCount,
          updatableCount: this.apps.filter((a: StoreApp) => Boolean(a.hasUpdate)).length,
          busyScanManaged: this.busyScanManaged,
          busyBatchRenew: this.busyBatchRenew,
          onOpenHdcdConfig: () => { this.onOpenHdcdConfig(); },
          onOpenRenewSheet: () => { this.onOpenRenewSheet(); },
          onOpenDesktopSync: () => { this.onOpenDesktopSync(); },
          onQuickScanQr: () => { this.onQuickScanQr(); },
          onNavigateTab: (tabIdx: number) => { this.onNavigateTab(tabIdx); },
          onNavigateStoreUpdatable: () => { this.onNavigateStoreUpdatable(); },
          onQuickPickLocalHap: () => { this.onQuickPickLocalHap(); },
          onQuickScanInstalled: () => { this.onQuickScanInstalled(); }
        })
      } else if (this.currentTab === 1) {
        StoreTabView({
          storeSearch: $storeSearch,
          categoryFilter: $categoryFilter,
          statusFilter: $statusFilter,
          apps: this.apps,
          hdcdOnline: this.hdcdOnline,
          notice: this.storeNotice,
          busy: this.storeBusy,
          onCheckUpdates: () => { this.onCheckUpdates(); },
          wideLayout: this.wideLayout,
          compactLayout: this.compactLayout,
          busyDownloadId: this.busyDownloadId,
          busyInstallAppId: this.busyInstallAppId,
          busyOnDeviceInstall: this.busyOnDeviceInstall,
          onSelectApp: (app: StoreApp) => { this.onSelectApp(app); },
          onTriggerInstall: (app: StoreApp) => { this.onTriggerInstall(app); },
          onLaunchApp: (bn: string) => { this.onLaunchBundle(bn); },
          onOpenRepoModal: () => { this.onOpenRepoModal(); }
        })
      } else if (this.currentTab === 2) {
        LocalSignTabView({
          localHapPath: this.localHapPath,
          onEditPath: this.onEditPath,
          localCoexistBundle: $localCoexistBundle,
          lastInspectMeta: this.lastInspectMeta,
          localSignHistory: this.localSignHistory,
          installedBundles: this.installedBundles,
          hdcdOnline: this.hdcdOnline,
          busyOnDeviceInstall: this.busyOnDeviceInstall,
          onDeviceStageText: this.onDeviceStageText,
          keepOriginalBundleDefault: this.keepOriginalBundle,
          onOpenHdcdConfig: () => { this.onOpenHdcdConfig(); },
          onPickLocalHap: () => { this.onPickLocalHap(); },
          onInspectLocalPath: () => { this.onInspectLocalPath(); },
          onRewriteCoexist: () => { this.onRewriteCoexist(); },
          onEnqueueLocal: () => { this.onEnqueueLocal(); },
          onSignAndInstallLocal: () => { this.onSignAndInstallLocal(); },
          onShareLocalHap: () => { this.onShareLocalHap(); },
          onClearHistory: () => { this.onClearHistory(); },
          onLoadHistoryItem: (rec: DbLocalSignRecord) => { this.onLoadHistoryItem(rec); },
          onReinstallHistoryItem: (rec: DbLocalSignRecord) => { this.onReinstallHistoryItem(rec); },
          onShareHistoryItem: (rec: DbLocalSignRecord) => { this.onShareHistoryItem(rec); },
          onLaunchBundle: (bn: string) => { this.onLaunchBundle(bn); },
          onDeleteHistoryItem: (rec: DbLocalSignRecord) => { this.onDeleteHistoryItem(rec); }
        })
      } else {
        AccountTabView({
          loggedIn: this.loggedIn,
          accountName: this.accountName,
          accountUserId: this.accountUserId,
          accountAvatarUrl: this.accountAvatarUrl,
          realName: this.realName,
          oauthSite: this.oauthSite,
          certSha256: this.certSha256,
          fullDeviceUdid: this.fullDeviceUdid,
          hdcdOnline: this.hdcdOnline,
          hdcdPort: this.hdcdPort,
          sealedCreds: this.sealedCreds,
          certs: this.certs,
          agcDevices: this.agcDevices,
          busyOAuth: this.busyOAuth,
          busyCertRefresh: this.busyCertRefresh,
          busyDeviceRefresh: this.busyDeviceRefresh,
          selfVersionName: this.selfVersionName,
          selfUpdateLatest: this.selfUpdateLatest,
          selfUpdateBusy: this.selfUpdateBusy,
          themePref: this.themePref,
          keepOriginalBundle: this.keepOriginalBundle,
          useInstallCache: this.useInstallCache,
          cacheTotalLabel: this.cacheTotalLabel,
          repoCount: this.repos.length,
          onChangeOAuthSite: (site: string) => { this.onChangeOAuthSite(site); },
          onLoginOAuth: () => { this.onLoginOAuth(); },
          onCancelOAuth: () => { this.onCancelOAuth(); },
          onOpenSignOut: () => { this.onOpenSignOut(); },
          onRefreshCerts: () => { this.onRefreshCerts(); },
          onRefreshDevices: () => { this.onRefreshDevices(); },
          onDeleteCert: (c: CertSlot) => { this.onDeleteCert(c); },
          onOpenDesktopSync: () => { this.onOpenDesktopSync(); },
          onOpenHdcdConfig: () => { this.onOpenHdcdConfig(); },
          onOpenRepoModal: () => { this.onOpenRepoModal(); },
          onOpenSettingSheet: (sheet: string) => { this.onOpenSettingSheet(sheet); },
          onOpenLogConsole: () => { this.onOpenLogConsole(); },
          onOpenOnboarding: () => { this.onOpenOnboarding(); }
        })
      }
    }
    .width('100%')
    .padding(this.currentTab === 0 ? 0 : { left: 16, right: 16 })
    .layoutWeight(1)
  }
}
