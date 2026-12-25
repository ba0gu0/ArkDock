import { matchesStoreSelection } from '../store/StoreDownload';
import { refreshStoreCatalogDetailed } from '../store/StoreMaintenance';
import { formatDownloadSize, formatDownloadSpeed, HapDownloadProgress } from '../store/SourceUpdater';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { CoreBridge } from '../native/CoreBridge';
import { HapPicker } from '../local/HapPicker';
import { HuksVault } from '../security/HuksVault';
import { ArkDockDb, DbLocalSignRecord, DbRepoRow } from '../storage/ArkDockDb';
import { CertSlot, ManagedApp, RepoItem, StoreApp } from '../model/UiModels';
import { IndexUiState } from '../state/IndexUiState';
import { IndexController } from './IndexController';
import { IndexInstallController } from './IndexInstallController';
import { addCustomRepoAndFetch, saveAutoRenewPref } from './StoreDbService';
import { checkBundleSignatureCollision } from './DeviceInstallService';
import {
  importLocalJsonRepoFile,
  rewriteAndRecordCoexistHap
} from './LocalFileActionsService';
import {
  createNoCollisionResult,
  runDeleteCloudCert,
  runDownloadAndInspectStoreApp,
  runInspectLocalPath,
  runLoadHistoryRecord
} from './IndexWorkflows';

export interface IndexActionBridge {
  setCurrentTab: (v: number) => void;
  getLocalHapPath: () => string;
  setLocalHapPath: (v: string) => void;
  getLocalCoexistBundle: () => string;
  setLocalCoexistBundle: (v: string) => void;
  getNewRepoName: () => string;
  setNewRepoName: (v: string) => void;
  getNewRepoUrl: () => string;
  setNewRepoUrl: (v: string) => void;
}

export class IndexActionController {
  private readonly ui: IndexUiState;
  private readonly ctrl: IndexController;
  private readonly inst: IndexInstallController;
  private readonly bridge: IndexActionBridge;

  constructor(
    ui: IndexUiState,
    ctrl: IndexController,
    inst: IndexInstallController,
    bridge: IndexActionBridge
  ) {
    this.ui = ui;
    this.ctrl = ctrl;
    this.inst = inst;
    this.bridge = bridge;
  }

  async handleDownloadAndInspect(app: StoreApp): Promise<void> {
    if (this.ui.repoRefreshing || this.ui.busyDownloadId || this.ui.busyOnDeviceInstall) return;
    if (!matchesStoreSelection(app, this.ui.apps)) {
      this.ctrl.showStaleSelection();
      return;
    }
    this.ui.busyDownloadId = app.id;
    this.ui.onDeviceStageText = `正在准备下载 ${app.name}…`;
    this.ui.downloadPercent = -1;
    this.ui.downloadSpeedText = '';
    this.ui.downloadSizeText = '';
    try {
      const out = await runDownloadAndInspectStoreApp(
        app,
        AppStorage.get<string>('sandboxFilesDir') ?? '',
        (stage: string) => { this.ui.onDeviceStageText = stage; },
        (p: HapDownloadProgress) => {
          this.ui.downloadPercent = p.percent;
          this.ui.downloadSpeedText = formatDownloadSpeed(p.speedBytesPerSec);
          this.ui.downloadSizeText = formatDownloadSize(p.receivedBytes, p.totalBytes);
        }
      );
      if (out.ok) {
        this.bridge.setLocalHapPath(out.localPath);
        this.ui.lastInspectMeta = out.meta;
        if (out.coexistBundle) {
          this.bridge.setLocalCoexistBundle(out.coexistBundle);
        }
        this.ui.selectedApp = null;
        this.bridge.setCurrentTab(2);
      }
      this.ctrl.showToast(out.toast);
    } finally {
      this.ui.busyDownloadId = '';
      this.ui.onDeviceStageText = '';
      this.ui.downloadPercent = -1;
      this.ui.downloadSpeedText = '';
      this.ui.downloadSizeText = '';
    }
  }

  editLocalPath(path: string): void {
    if (this.ui.busyOnDeviceInstall || path === this.bridge.getLocalHapPath()) return;
    this.bridge.setLocalHapPath(path);
    this.ui.lastInspectMeta = null;
    this.bridge.setLocalCoexistBundle('');
  }

  handleInspectLocalPath(): void {
    const out = runInspectLocalPath(this.bridge.getLocalHapPath(), this.ui.keepOriginalBundle);
    this.ui.lastInspectMeta = out.meta;
    this.bridge.setLocalCoexistBundle(out.ok ? out.coexistBundle : '');
    this.ctrl.showToast(out.toast);
  }

  async handleRewriteCoexist(): Promise<void> {
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    const targetBn = this.bridge.getLocalCoexistBundle().trim();
    if (!filesDir || !targetBn || !this.ui.lastInspectMeta) {
      this.ctrl.showToast('目标包名不能为空');
      return;
    }
    const res = await rewriteAndRecordCoexistHap(this.bridge.getLocalHapPath(), targetBn, filesDir, this.ui.lastInspectMeta);
    if (res.ok) {
      this.bridge.setLocalHapPath(res.outPath);
      this.ui.localSignHistory = res.history;
      this.ctrl.refreshCacheStats();
    }
    this.ctrl.showToast(res.toastMessage);
  }

  handleEnqueueLocal(): void {
    if (!this.ui.lastInspectMeta || !this.ui.lastInspectMeta.ok) {
      return;
    }
    const bn = this.bridge.getLocalCoexistBundle().trim() || this.ui.lastInspectMeta.bundleName;
    const isCoexist = bn !== this.ui.lastInspectMeta.bundleName;
    this.inst.enqueueBeforeSelf({
      name: isCoexist ? `${bn} (共存版)` : bn,
      bundleName: bn,
      reason: isCoexist ? '本地改包共存' : '本地自签安装包',
      isSelf: bn === 'dev.arkdock.app',
      hapPath: this.bridge.getLocalHapPath(),
      version: this.ui.lastInspectMeta.versionName
    });
  }

  async handleSignAndInstallLocal(): Promise<void> {
    if (!this.ui.lastInspectMeta || !this.ui.lastInspectMeta.ok) {
      return;
    }
    const origBn = this.ui.lastInspectMeta.bundleName;
    const targetBn = this.bridge.getLocalCoexistBundle().trim() || origBn;
    if (targetBn !== origBn) {
      const validFmt = /^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$/.test(targetBn) && targetBn.length >= 7 && targetBn.length <= 128;
      if (!validFmt) {
        this.ctrl.showToast(`包名格式无效：${targetBn}（需以字母开头，仅含字母/数字/下划线与点）`);
        return;
      }
      if (targetBn.length !== origBn.length) {
        this.ctrl.showToast(`共存包名长度需与原包名一致（原 ${origBn.length} 字符，当前 ${targetBn.length} 字符），否则 .abc 字节码修补后将无法启动`);
        return;
      }
    }
    await this.inst.installHapWithCollisionCheck(this.bridge.getLocalHapPath(), targetBn);
    if (this.ui.installResultState === 'success') {
      this.bridge.setLocalHapPath('');
      this.ui.lastInspectMeta = null;
      this.bridge.setLocalCoexistBundle('');
    }
    this.ctrl.refreshCacheStats();
  }

  handleLoadHistoryItem(rec: DbLocalSignRecord): void {
    const out = runLoadHistoryRecord(rec);
    if (out.ok) {
      this.bridge.setLocalHapPath(rec.hapPath);
      this.ui.lastInspectMeta = out.meta;
      this.bridge.setLocalCoexistBundle(out.coexistBundle);
    }
    this.ctrl.showToast(out.toast);
  }

  async handleReinstallHistoryItem(rec: DbLocalSignRecord): Promise<void> {
    let exists = false;
    try {
      exists = Boolean(rec.hapPath) && fs.accessSync(rec.hapPath);
    } catch {
      exists = false;
    }
    if (!exists) {
      this.ctrl.showToast('历史安装包已不在沙箱中，请重新选择 .hap');
      return;
    }
    await this.inst.installHapWithCollisionCheck(rec.hapPath, rec.signedBundleName);
  }

  async handleDeleteHistoryItem(rec: DbLocalSignRecord): Promise<void> {
    if (ArkDockDb.isReady()) {
      await ArkDockDb.deleteLocalSignHistoryItem(rec.id);
    }
    this.ui.localSignHistory = this.ui.localSignHistory.filter((item: DbLocalSignRecord) => item.id !== rec.id);
    this.ctrl.showToast(`已删除历史记录 ${rec.signedBundleName}`);
  }

  handleIncomingHapPath(hapPath: string): void {
    const clean = (hapPath || '').trim();
    if (!clean) return;
    this.bridge.setLocalHapPath(clean);
    this.bridge.setCurrentTab(2);
    const out = runInspectLocalPath(clean, this.ui.keepOriginalBundle);
    this.ui.lastInspectMeta = out.meta;
    this.bridge.setLocalCoexistBundle(out.ok ? out.coexistBundle : '');
    this.ctrl.refreshCacheStats();
    this.ctrl.showToast(out.ok ? `已接收外部安装包：${out.toast}` : `已接收安装包，但解析失败：${out.toast}`);
  }

  async handleShareLocalHap(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const path = this.bridge.getLocalHapPath().trim();
    const title = this.ui.lastInspectMeta?.ok
      ? `${this.ui.lastInspectMeta.bundleName}_v${this.ui.lastInspectMeta.versionName}.hap`
      : undefined;
    const res = await HapPicker.shareHapFile(ctx, path, title);
    if (!res.ok) {
      this.ctrl.showToast(`分享失败: ${res.error}`);
    }
  }

  async handleShareHistoryItem(rec: DbLocalSignRecord): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const title = `${rec.signedBundleName}_v${rec.version}.hap`;
    const res = await HapPicker.shareHapFile(ctx, rec.hapPath, title);
    if (!res.ok) {
      this.ctrl.showToast(`分享失败: ${res.error}`);
    }
  }

  async handleRefreshRepos(targetRepo?: RepoItem): Promise<void> {
    if (this.ui.repoRefreshing || this.ui.busyStoreCheck) return;
    if (!ArkDockDb.isReady()) {
      this.ctrl.showToast('商店数据库尚未就绪，请稍后重试');
      return;
    }
    if (this.ui.busyDownloadId || this.ui.busyOnDeviceInstall) {
      this.ctrl.showToast('正在下载或安装应用，请稍后更新软件源');
      return;
    }
    const targetId = targetRepo ? (targetRepo.id || '') : '';
    this.ui.repoRefreshing = true;
    this.ui.refreshingRepoId = targetRepo ? (targetRepo.id || targetRepo.url) : '__all__';
    this.ui.repoSyncFailed = false;
    this.ui.repoSyncNotice = targetRepo ? `正在更新 ${targetRepo.name}…` : '正在更新全部软件源…';
    try {
      const res = await refreshStoreCatalogDetailed(
        (msg: string) => { this.ui.repoSyncNotice = msg; },
        undefined,
        targetId.length > 0 ? targetId : undefined
      );
      await this.ctrl.reloadStoreAndManagedFromDb();
      this.ui.repoSyncFailed = res.failedCount > 0;
      this.ui.repoSyncNotice = res.message;
      this.ctrl.showToast(res.message, res.failedCount > 0 ? 'warn' : 'ok');
    } catch (e) {
      this.ui.repoSyncFailed = true;
      this.ui.repoSyncNotice = `软件源更新失败，已保留历史内容：${String(e)}`;
      this.ctrl.showToast(this.ui.repoSyncNotice, 'err');
    } finally {
      this.ui.repoRefreshing = false;
      this.ui.refreshingRepoId = '';
    }
  }

  async handleRemoveRepo(r: RepoItem): Promise<void> {
    if (this.ui.repoRefreshing) return;
    this.ui.repos = this.ui.repos.filter((item: RepoItem) => item.url !== r.url);
    const matched = (await ArkDockDb.listRepos()).find((item: DbRepoRow) => item.url === r.url);
    if (matched) {
      await ArkDockDb.deleteRepo(matched.id);
    }
    await this.ctrl.reloadStoreAndManagedFromDb();
  }

  async handleImportLocalJson(): Promise<void> {
    if (this.ui.repoRefreshing) return;
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!ctx || !filesDir) {
      this.ctrl.showToast('沙箱上下文未就绪');
      return;
    }
    const res = await importLocalJsonRepoFile(ctx, filesDir);
    if (res.ok) {
      await this.ctrl.reloadStoreAndManagedFromDb();
    }
    if (res.toastMessage) {
      this.ctrl.showToast(res.toastMessage);
    }
  }

  async handleAddCustomRepo(): Promise<void> {
    if (this.ui.repoRefreshing) return;
    const url = this.bridge.getNewRepoUrl().trim();
    if (url.length === 0) {
      return;
    }
    if (this.ui.repos.some((repo: RepoItem) => repo.url === url)) {
      this.ctrl.showToast('该软件源已添加，请直接点击该源右侧的「更新」');
      return;
    }
    this.ui.storeNotice = '';
    this.ui.repoRefreshing = true;
    try {
      const res = await addCustomRepoAndFetch(this.bridge.getNewRepoName(), url);
      await this.ctrl.reloadStoreAndManagedFromDb();
      this.bridge.setNewRepoName('');
      this.bridge.setNewRepoUrl('');
      this.ctrl.showToast(res.ok ? `已订阅并拉取 ${res.appCount} 个应用` : `已保存源（拉取失败: ${res.error}）`);
    } finally {
      this.ui.repoRefreshing = false;
    }
  }

  async handleInstallCoexist(): Promise<void> {
    const p = this.ui.pendingInstallHapPath;
    this.ui.showConflictModal = false;
    if (p) {
      await this.inst.signAndInstallLocalHap(p, CoreBridge.suggestCoexistBundleName(this.ui.conflictBundle), false);
    }
  }

  async handleRecheckAfterUninstall(): Promise<void> {
    const hdc = this.ctrl.getHdcClient();
    const col = hdc
      ? await checkBundleSignatureCollision(hdc, Number(this.ui.hdcdPort), this.ui.conflictBundle, this.ui.certSha256)
      : createNoCollisionResult();
    if (col.conflict) {
      this.ctrl.showToast(`设备上仍检测到 ${this.ui.conflictBundle}，请先在桌面手动卸载`);
      return;
    }
    const p = this.ui.pendingInstallHapPath;
    this.ui.showConflictModal = false;
    if (p) {
      await this.inst.signAndInstallLocalHap(p, this.ui.conflictBundle, this.ui.pendingInstallIsSelf);
    }
  }

  async handleForceOverwrite(): Promise<void> {
    const p = this.ui.pendingInstallHapPath;
    this.ui.showConflictModal = false;
    if (p) {
      await this.inst.signAndInstallLocalHap(p, this.ui.conflictBundle, this.ui.pendingInstallIsSelf);
    }
  }

  private safeUnlink(filePath: string): void {
    try {
      if (fs.accessSync(filePath)) {
        fs.unlinkSync(filePath);
      }
    } catch {
      // 文件不存在或已删除时忽略
    }
  }

  private async clearSessionFilesAndState(wipeKeys: boolean): Promise<void> {
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (filesDir) {
      this.safeUnlink(`${filesDir}/creds/deveco_session.json`);
      this.safeUnlink(`${filesDir}/creds/oauth_token.json`);
      if (wipeKeys) {
        const autosignDir = `${filesDir}/creds/deveco_autosign`;
        const vaultDir = `${filesDir}/huks_vault`;
        for (const f of ['arkdock_debug.p12', 'arkdock_debug.cer', 'paired_debug.cer', 'arkdock_debug.p7b']) {
          this.safeUnlink(`${autosignDir}/${f}`);
        }
        for (const f of ['debug_keystore_p12.sealed', 'debug_cert_cer.sealed', 'debug_profile_p7b.sealed']) {
          this.safeUnlink(`${vaultDir}/${f}`);
        }
      }
    }
    if (ArkDockDb.isReady()) {
      await ArkDockDb.setSetting('accountName', '');
      await ArkDockDb.setSetting('accountAvatarUrl', '');
      if (wipeKeys) {
        await ArkDockDb.setSetting('certSha256', '');
        await ArkDockDb.setSetting('realName', '');
        await ArkDockDb.setSetting('syncedKeystorePwd', '');
        await ArkDockDb.setSetting('syncedKeyAlias', '');
        await ArkDockDb.setSetting('localCertMappings', '[]');
      }
    }
    this.ui.loggedIn = false;
    this.ui.accountName = '未登录';
    this.ui.accountUserId = '';
    this.ui.accountAvatarUrl = '';
    this.ui.certs = [];
    this.ui.agcDevices = [];
    if (wipeKeys) {
      this.ui.huksSynced = false;
      this.ui.certSha256 = '';
      this.ui.sealedCreds = [];
    }
    this.ctrl.refreshSealedCredsState();
    this.ui.showSignOutModal = false;
  }

  async handleKeepLocalKeySignOut(): Promise<void> {
    await this.clearSessionFilesAndState(false);
    this.ctrl.showToast('已退出登录并清除 OAuth 会话，本地 .p12 私钥已安全保留');
  }

  async handleWipeAccountSignOut(): Promise<void> {
    await HuksVault.deleteUserKey(this.ui.accountName);
    await this.clearSessionFilesAndState(true);
    this.ctrl.showToast('已彻底抹除 OAuth 会话、本地 .p12/.cer 与 HUKS 凭据');
  }

  async handleConfirmDeleteCert(target: CertSlot): Promise<void> {
    this.ui.showDeleteCertModal = false;
    this.ui.pendingDeleteCert = null;
    const out = await runDeleteCloudCert(this.ctrl.getOAuthService(), target);
    if (out.toast) {
      this.ctrl.showToast(out.toast);
    }
    if (out.ok) {
      await this.ctrl.refreshCloudCerts(true);
    }
  }

  async handleRemoveManagedApp(bn: string): Promise<void> {
    this.ui.managedApps = this.ui.managedApps.filter((m: ManagedApp) => m.bundleName !== bn);
    if (ArkDockDb.isReady()) {
      await ArkDockDb.deleteManagedApp(bn);
    }
    this.ctrl.showToast(`已从托管列表移除 ${bn}`);
  }

  handleToggleAutoRenew(idx: number, isOn: boolean): void {
    if (idx >= 0 && idx < this.ui.managedApps.length) {
      const target = this.ui.managedApps[idx];
      const next: Array<ManagedApp> = this.ui.managedApps.map((m: ManagedApp, i: number) => {
        if (i !== idx) {
          return m;
        }
        const updated: ManagedApp = {
          name: m.name,
          bundleName: m.bundleName,
          version: m.version,
          daysLeft: m.daysLeft,
          autoRenew: isOn,
          isSelf: m.isSelf
        };
        return updated;
      });
      this.ui.managedApps = next;
      void saveAutoRenewPref(target.bundleName, isOn);
      this.ctrl.showToast(`${target.name} 自动续签已${isOn ? '开启' : '关闭'}`);
    }
  }
}
