import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import { CoreBridge } from '../native/CoreBridge';
import { HuksVault } from '../security/HuksVault';
import { SyncPayload } from '../sync/SyncClient';
import { ArkDockDb } from '../storage/ArkDockDb';
import { checkStoreUpdates, seedStoreCatalog } from '../store/StoreMaintenance';
import { CacheManager } from '../local/CacheManager';
import { HdcClient } from '../hdc/HdcClient';
import { DevEcoOAuthService } from '../provision/DevEcoOAuthService';
import { AppLogEntry, StoreApp } from '../model/UiModels';
import { IndexUiState } from '../state/IndexUiState';
import {
  applyInstalledVersionsToApps,
  loadStoreAndManagedSnapshot,
  persistSyncedPayloadToStorage
} from './StoreDbService';
import {
  AutoPairResult,
  fetchAndMapAgcDevices,
  fetchAndMapCloudCerts,
  fetchHuaweiDeveloperProfile
} from './CloudAccountService';
import {
  formatSyncSummary,
  loadHydratedSettings
} from './LocalFileActionsService';
import { runHuaweiOAuthLogin } from './IndexWorkflows';

export interface IndexFormBridge {
  setCurrentTab: (v: number) => void;
  setManualPort: (v: string) => void;
  setLocalHapPath: (v: string) => void;
  setLocalCoexistBundle: (v: string) => void;
  setQueueSeg: (v: number) => void;
  pairSyncedP12: (oauth: DevEcoOAuthService, p12Path: string, cerPath: string) => Promise<AutoPairResult>;
}

export class IndexController {
  private readonly ui: IndexUiState;
  private readonly form: IndexFormBridge;
  private installedVersionMap: Map<string, string> = new Map<string, string>();
  private scanSequence: number = 0;
  private snapshotSequence: number = 0;
  private logSeq: number = 1;
  private toastTimerId: number = -1;
  private hdcClientCache: HdcClient | null = null;
  private oauthServiceCache: DevEcoOAuthService | null = null;

  constructor(ui: IndexUiState, form: IndexFormBridge) {
    this.ui = ui;
    this.form = form;
  }

  appendLog(level: 'info' | 'ok' | 'warn' | 'err', message: string): void {
    const d = new Date();
    const time = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}:${String(d.getSeconds()).padStart(2, '0')}`;
    const next: Array<AppLogEntry> = [{ id: this.logSeq++, time, level, message }];
    for (let i = 0; i < this.ui.appLogs.length && i < 79; i++) {
      next.push(this.ui.appLogs[i]);
    }
    this.ui.appLogs = next;
  }

  refreshCacheStats(): void {
    this.ui.cacheStats = CacheManager.getCacheStats(AppStorage.get<string>('sandboxFilesDir') ?? '');
  }

  applyThemePref(pref: string, persist: boolean): void {
    this.ui.themePref = pref;
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ctx) {
      try {
        const appCtx = ctx.getApplicationContext();
        if (pref === 'light') {
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
        } else if (pref === 'dark') {
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
        } else {
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
        }
      } catch (err) {
        this.appendLog('info', `主题切换不支持当前环境: ${String(err)}`);
      }
    }
    const isDark = pref === 'dark' || (pref === 'system' &&
      ctx?.config?.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    AppStorage.setOrCreate('isDarkMode', isDark);
    const mainWin = AppStorage.get<window.Window>('mainWindow');
    if (mainWin) {
      try {
        mainWin.setWindowBackgroundColor(isDark ? '#0E1420' : '#F3F6FB');
        if (deviceInfo.deviceType !== '2in1') {
          mainWin.setWindowSystemBarProperties({
            statusBarColor: '#00000000',
            navigationBarColor: '#00000000',
            statusBarContentColor: isDark ? '#F8FAFC' : '#0F172A',
            navigationBarContentColor: isDark ? '#F8FAFC' : '#0F172A'
          }).catch(() => {});
        }
      } catch {
        // ignore if window not ready
      }
    }
    if (persist && ArkDockDb.isReady()) {
      void ArkDockDb.setSetting('themePref', pref);
    }
  }

  private inferToastTone(msg: string): 'info' | 'ok' | 'warn' | 'err' {
    if (/失败|错误|异常|未通过|拒绝|无效|不能为空|无法/.test(msg)) {
      return 'err';
    }
    if (/离线|请先|未探测|未找到|未检测到|不在|仍在|为空|暂无|已取消|已移除|已删除|已重置/.test(msg)) {
      return 'warn';
    }
    if (/成功|已连通|已连接|已完成|已刷新|已同步|已启动|已扫描|已订阅|已清理|已复制|已导出|已保存|已切换|已清空|已开启|已加入/.test(msg)) {
      return 'ok';
    }
    return 'info';
  }

  showToast(msg: string, tone?: 'info' | 'ok' | 'warn' | 'err'): void {
    const resolvedTone = tone ?? this.inferToastTone(msg);
    this.ui.toastTone = resolvedTone;
    this.ui.toastText = msg;
    this.appendLog(resolvedTone, msg);
    if (this.toastTimerId >= 0) {
      clearTimeout(this.toastTimerId);
    }
    this.toastTimerId = setTimeout(() => {
      this.ui.toastText = '';
      this.toastTimerId = -1;
    }, 3500);
  }

  showStaleSelection(): void {
    this.ui.selectedApp = null;
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (!ctx) return;
    try {
      this.showToast(ctx.resourceManager.getStringSync($r('app.string.store_recheck').id), 'warn');
    } catch (err) {
      this.appendLog('err', `store_recheck: ${String(err)}`);
    }
  }

  refreshSealedCredsState(): void {
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!filesDir) {
      return;
    }
    this.ui.sealedCreds = HuksVault.listSealedCredentials(`${filesDir}/huks_vault`);
    if (this.ui.sealedCreds.length > 0) {
      this.ui.huksSynced = true;
    }
  }

  getHdcClient(): HdcClient | null {
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!filesDir) {
      return null;
    }
    if (!this.hdcClientCache) {
      this.hdcClientCache = new HdcClient(filesDir);
    }
    return this.hdcClientCache;
  }

  getOAuthService(): DevEcoOAuthService | null {
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!filesDir) {
      return null;
    }
    if (!this.oauthServiceCache) {
      this.oauthServiceCache = new DevEcoOAuthService(filesDir);
    }
    return this.oauthServiceCache;
  }

  setInstalledVersionMap(nextMap: Map<string, string>): void {
    this.scanSequence++;
    if (!this.ui.busyStoreCheck && !this.ui.repoRefreshing && this.ui.apps.some((a: StoreApp) =>
      (a.installedVersion || '') !== (nextMap.get(a.bundleName) || ''))) this.ui.storeNotice = '';
    this.installedVersionMap = nextMap;
    this.syncInstalledVersionsToStore();
  }

  recordInstalledBundleVersion(bundleName: string, version: string): void {
    const bn = (bundleName || '').trim();
    const ver = (version || '').trim();
    if (!bn || !ver) {
      return;
    }
    this.installedVersionMap.set(bn, ver);
    this.ui.storeNotice = '';
    this.syncInstalledVersionsToStore();
  }

  getInstalledVersion(bundleName: string): string {
    return this.installedVersionMap.get((bundleName || '').trim()) ?? '';
  }

  syncInstalledVersionsToStore(): void {
    const bundles: Array<string> = [];
    this.installedVersionMap.forEach((_v: string, k: string) => {
      bundles.push(k);
    });
    this.ui.installedBundles = bundles;
    this.ui.apps = applyInstalledVersionsToApps(this.ui.apps, this.installedVersionMap);
  }

  async reloadStoreAndManagedFromDb(): Promise<void> {
    const seq = ++this.snapshotSequence;
    const snap = await loadStoreAndManagedSnapshot(this.installedVersionMap, this.scanSequence === 0);
    if (!snap || this.snapshotSequence !== seq) {
      return;
    }
    if (this.scanSequence === 0) this.installedVersionMap = snap.installedVersionMap;
    if (!this.ui.busyStoreCheck && !this.ui.repoRefreshing) this.ui.storeNotice = '';
    if (snap.repos) {
      this.ui.repos = snap.repos;
    }
    this.ui.apps = snap.apps;
    if (snap.managedApps) {
      this.ui.managedApps = snap.managedApps;
    }
    this.ui.localSignHistory = snap.localSignHistory;
    this.syncInstalledVersionsToStore();
    this.refreshCacheStats();
  }

  async hydrateFromDb(onPostHydrateScan?: () => void): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ctx && !ArkDockDb.isReady()) {
      await ArkDockDb.init(ctx);
    }
    this.refreshSealedCredsState();
    this.refreshCacheStats();
    if (!ArkDockDb.isReady()) {
      return;
    }
    const s = await loadHydratedSettings();
    this.applyThemePref(s.themePref, false);
    this.ui.keepOriginalBundle = s.keepOriginalBundle;
    this.ui.useInstallCache = s.useInstallCache;
    if (s.oauthSite) this.ui.oauthSite = s.oauthSite;
    if (s.accountName) this.ui.accountName = s.accountName;
    const cachedAvatar = await ArkDockDb.getSetting('accountAvatarUrl', '');
    if (cachedAvatar) this.ui.accountAvatarUrl = cachedAvatar;
    if (s.certSha256) this.ui.certSha256 = s.certSha256;
    if (s.realName === 'true' || s.realName === 'false') this.ui.realName = s.realName === 'true';
    if (s.boundDeviceUdid) {
      this.ui.fullDeviceUdid = s.boundDeviceUdid;
      this.ui.boundDeviceUdid = s.boundDeviceUdid;
      AppStorage.setOrCreate('fullDeviceUdid', s.boundDeviceUdid);
      AppStorage.setOrCreate('boundDeviceUdid', s.boundDeviceUdid);
    }
    if (s.lanPairKey && s.lanPairKey.length === 64) {
      AppStorage.setOrCreate('lanPairKey', s.lanPairKey);
    }
    if (s.hdcdPort) {
      this.ui.hdcdPort = s.hdcdPort;
      this.form.setManualPort(s.hdcdPort);
    }
    const portNum = Number(this.ui.hdcdPort);
    if (portNum > 0 && portNum <= 65535) {
      const hdc = this.getHdcClient();
      this.ui.hdcdOnline = hdc ? await hdc.probePort(portNum) : CoreBridge.probeLoopbackHdc(portNum);
      this.appendLog(this.ui.hdcdOnline ? 'ok' : 'warn', this.ui.hdcdOnline ? `无线调试端口 :${portNum} 在线` : `无线调试端口 :${portNum} 离线`);
    }
    const oauth = this.getOAuthService();
    if (oauth) {
      try {
        const st = oauth.getSessionStatus();
        if (st.ok && st.hasSession) {
          this.ui.loggedIn = true;
          if (st.userId) this.ui.accountUserId = st.userId;
          if (st.userName && (!this.ui.accountName || this.ui.accountName === '未登录' || this.ui.accountName.includes('****'))) {
            this.ui.accountName = st.userName;
          } else if (!this.ui.accountName && st.userId) {
            this.ui.accountName = st.userId;
          }
          if (st.realName) this.ui.realName = st.realName === '1' || st.realName.toLowerCase() === 'true';
          void this.refreshDeveloperProfile();
          void this.refreshCloudCerts(true);
          void this.refreshAgcDevices(true);
        }
      } catch (err) {
        this.appendLog('info', `尚未读取到 OAuth 会话: ${String(err)}`);
      }
    }
    await seedStoreCatalog();
    await this.reloadStoreAndManagedFromDb();
    if (this.ui.hdcdOnline && onPostHydrateScan) {
      onPostHydrateScan();
    }
  }

  async refreshDeveloperProfile(): Promise<void> {
    const oauth = this.getOAuthService();
    if (!oauth) return;
    const prof = await fetchHuaweiDeveloperProfile(oauth.getSessionPath());
    if (!prof.ok) return;
    if (prof.displayName && (!prof.displayName.includes('****') || !this.ui.accountName || this.ui.accountName === '未登录')) {
      this.ui.accountName = prof.displayName;
      if (ArkDockDb.isReady()) {
        await ArkDockDb.setSetting('accountName', prof.displayName);
      }
    }
    if (prof.avatarUrl) {
      this.ui.accountAvatarUrl = prof.avatarUrl;
      if (ArkDockDb.isReady()) {
        await ArkDockDb.setSetting('accountAvatarUrl', prof.avatarUrl);
      }
    }
  }

  async refreshCloudCerts(silent: boolean = false): Promise<void> {
    const oauth = this.getOAuthService();
    if (!oauth || this.ui.busyCertRefresh) return;
    this.ui.busyCertRefresh = true;
    try {
      const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
      const res = await fetchAndMapCloudCerts(oauth, filesDir, this.ui.certSha256,
        (p12: string, cer: string) => this.form.pairSyncedP12(oauth, p12, cer));
      if (res.ok) {
        this.ui.certs = res.certs;
        if (!silent) this.showToast(`已从华为 AGC 刷新 ${this.ui.certs.length} 张云端调试证书`);
      } else if (!silent) {
        this.showToast(`拉取云端证书失败: ${res.error}`);
      }
    } finally {
      this.ui.busyCertRefresh = false;
    }
  }

  async refreshOAuthToken(): Promise<void> {
    const oauth = this.getOAuthService();
    if (!oauth || this.ui.busyOAuth) return;
    this.ui.busyOAuth = true;
    try {
      const res = await oauth.refreshSession();
      if (res.ok) {
        this.ui.loggedIn = true;
        this.ui.lastSyncSummary = '已通过 jwtToken 静默刷新华为 OAuth Token';
        this.showToast('华为 OAuth Token 静默刷新成功');
        await this.refreshCloudCerts(true);
      } else {
        this.showToast(`刷新 Token 失败: ${res.error || '请重新完成浏览器 OAuth 登录'}`);
      }
    } finally {
      this.ui.busyOAuth = false;
    }
  }

  async refreshAgcDevices(silent: boolean = false): Promise<void> {
    const oauth = this.getOAuthService();
    if (!oauth || this.ui.busyDeviceRefresh) return;
    this.ui.busyDeviceRefresh = true;
    try {
      const res = await fetchAndMapAgcDevices(oauth);
      if (res.ok) {
        this.ui.agcDevices = res.devices;
        if (!silent) this.showToast(`已从华为 AGC 同步 ${this.ui.agcDevices.length} 台调试设备`);
      } else if (!silent) {
        this.showToast(`拉取 AGC 设备列表失败: ${res.error}`);
      }
    } finally {
      this.ui.busyDeviceRefresh = false;
    }
  }

  async loginHuaweiOAuth(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const oauth = this.getOAuthService();
    if (!ctx || !oauth || this.ui.busyOAuth) return;
    this.ui.busyOAuth = true;
    this.showToast(`正在拉起系统浏览器进行华为开发者 OAuth 登录 (${this.ui.oauthSite})…`);
    try {
      const out = await runHuaweiOAuthLogin(ctx, oauth, this.ui.oauthSite, this.ui.accountName, (m: string) => {
        this.ui.lastSyncSummary = m;
      });
      if (out.ok) {
        this.ui.loggedIn = true;
        this.ui.accountName = out.userName;
        this.ui.realName = out.realName;
        this.ui.lastSyncSummary = out.summary;
        await this.refreshDeveloperProfile();
        await this.refreshCloudCerts(true);
        await this.refreshAgcDevices(true);
      }
      this.showToast(out.toast);
    } finally {
      this.ui.busyOAuth = false;
    }
  }

  async persistSyncedPayload(payload: SyncPayload | null): Promise<number> {
    const shouldSyncCreds = Boolean(
      payload &&
      payload.syncCredentials !== false &&
      (payload.syncCredentials === true ||
        payload.p12Base64 ||
        payload.cerBase64 ||
        payload.p7bBase64 ||
        payload.devecoSessionJson)
    );
    if (payload) {
      if (shouldSyncCreds) {
        if (payload.userName) this.ui.accountName = payload.userName;
        if (payload.devecoSessionJson) {
          try {
            const sess = JSON.parse(payload.devecoSessionJson) as Record<string, string>;
            if (sess['userId']) this.ui.accountUserId = sess['userId'];
            if (!payload.userName && sess['userName']) this.ui.accountName = sess['userName'];
          } catch (err) {
            this.appendLog('info', `解析同步会话 JSON 失败: ${String(err)}`);
          }
        }
        if (payload.realName !== undefined) this.ui.realName = payload.realName;
        if (payload.certSha256) {
          this.ui.certSha256 = payload.certSha256;
        }
        this.ui.loggedIn = true;
      }
      if (payload.deviceUdid) {
        this.ui.fullDeviceUdid = payload.deviceUdid;
        this.ui.boundDeviceUdid = payload.deviceUdid;
        AppStorage.setOrCreate('fullDeviceUdid', payload.deviceUdid);
        AppStorage.setOrCreate('boundDeviceUdid', payload.deviceUdid);
      }
      this.ui.lastSyncSummary = formatSyncSummary(payload, this.ui.boundDeviceUdid);
    }
    const sealedCount = await persistSyncedPayloadToStorage(
      payload,
      AppStorage.get<string>('sandboxFilesDir') ?? '',
      this.ui.accountName,
      this.ui.certSha256,
      this.ui.realName,
      shouldSyncCreds
    );
    this.refreshSealedCredsState();
    await this.reloadStoreAndManagedFromDb();
    if (shouldSyncCreds) {
      this.ui.huksSynced = true;
    }
    if (shouldSyncCreds && (payload?.devecoSessionJson || payload?.p12Base64)) {
      void this.refreshDeveloperProfile();
      void this.refreshCloudCerts(true);
    }
    return sealedCount;
  }

  async runStoreTask(scan?: () => Promise<void>): Promise<void> {
    if (this.ui.busyStoreCheck || this.ui.repoRefreshing) return;
    if (!ArkDockDb.isReady()) {
      this.ui.storeNotice = '商店正在初始化，请稍后重试';
      return;
    }
    if (this.ui.busyDownloadId || this.ui.busyOnDeviceInstall) {
      this.showToast('正在下载或安装应用，请稍后');
      return;
    }
    this.ui.busyStoreCheck = true;
    const progress = (message: string): void => { this.ui.storeNotice = message; };
    try {
      const prev = this.scanSequence;
      if (scan && this.ui.hdcdOnline) {
        progress('正在读取已安装版本…');
        await scan();
      }
      const snapshot = applyInstalledVersionsToApps(this.ui.apps, this.installedVersionMap);
      const res = await checkStoreUpdates(snapshot, progress);
      this.ui.apps = applyInstalledVersionsToApps(res.apps, this.installedVersionMap);
      let message = res.message;
      if (scan && this.scanSequence === prev && this.installedVersionMap.size) {
        message += ' · 按记录';
      }
      const now = new Date();
      this.ui.storeNotice = `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}  ${message}`;
      this.appendLog('info', message);
    } catch {
      this.ui.storeNotice = '检查未完成，请稍后重试';
    } finally {
      this.ui.busyStoreCheck = false;
    }
  }
}
