import { matchesStoreSelection } from '../store/StoreDownload';
import { formatDownloadSize, formatDownloadSpeed, HapDownloadProgress } from '../store/SourceUpdater';
import { common } from '@kit.AbilityKit';
import { ArkDockDb } from '../storage/ArkDockDb';
import { CacheManager } from '../local/CacheManager';
import { ManagedApp, QueueItem, StoreApp } from '../model/UiModels';
import { IndexUiState } from '../state/IndexUiState';
import { IndexController, IndexFormBridge } from './IndexController';
import { loadAutoRenewMap } from './StoreDbService';
import {
  checkBundleSignatureCollision,
  executeSignAndInstallHap,
  launchBundleViaHdc,
  prepareStoreHapForInstall,
  probeAndReadUdid,
  scanDebugAppsOnDevice,
  StoreDownloadOutcome
} from './DeviceInstallService';
import {
  pickAndInspectLocalHap,
  resolveCachedHapPathForBundle
} from './LocalFileActionsService';
import {
  createNoCollisionResult,
  runExecuteQueueAll
} from './IndexWorkflows';

export class IndexInstallController {
  private readonly ui: IndexUiState;
  private readonly core: IndexController;
  private readonly form: IndexFormBridge;
  private scanInFlight: Promise<void> | null = null;

  constructor(ui: IndexUiState, core: IndexController, form: IndexFormBridge) {
    this.ui = ui;
    this.core = core;
    this.form = form;
  }

  async probeAndFetchUdid(portNum: number): Promise<string> {
    const hdc = this.core.getHdcClient();
    if (!hdc || portNum <= 0 || portNum > 65535) {
      return '';
    }
    const res = await probeAndReadUdid(hdc, portNum, (hint: string) => {
      this.ui.scanHint = hint;
    });
    this.ui.hdcdOnline = res.online;
    this.ui.scanHint = res.hint;
    if (res.udid) {
      this.ui.fullDeviceUdid = res.udid;
      this.ui.boundDeviceUdid = res.shortUdid;
      AppStorage.setOrCreate('fullDeviceUdid', res.udid);
      AppStorage.setOrCreate('boundDeviceUdid', res.udid);
    }
    return res.udid;
  }

  dismissInstallResult(): void {
    this.ui.installResultState = 'idle';
    this.ui.installResultTitle = '';
    this.ui.installResultAppName = '';
    this.ui.installResultBundle = '';
    this.ui.installResultVersion = '';
    this.ui.installResultDetail = '';
  }

  private ensureHdcdReadyForInstall(actionLabel: string): boolean {
    const portNum = Number(this.ui.hdcdPort);
    if (!this.ui.hdcdOnline || portNum <= 0 || portNum > 65535) {
      this.ui.busyOnDeviceInstall = false;
      this.ui.onDeviceStageText = '';
      this.core.showToast(`未连接本机无线调试，无法${actionLabel}，请先开启并连接无线调试`);
      this.ui.showHdcdModal = true;
      return false;
    }
    return true;
  }

  async signAndInstallLocalHap(
    inputHapPath: string,
    targetBundleName: string,
    detachedSelf: boolean,
    skipCertGuard: boolean = false,
    alreadyBusy: boolean = false,
    displayName: string = ''
  ): Promise<boolean> {
    if (this.ui.busyOnDeviceInstall && !alreadyBusy) {
      this.core.showToast('正在执行签名安装，请稍候…');
      return false;
    }
    this.dismissInstallResult();
    const hdc = this.core.getHdcClient();
    const oauth = this.core.getOAuthService();
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    const portNum = Number(this.ui.hdcdPort);
    if (!hdc || !oauth || !filesDir) {
      this.ui.busyOnDeviceInstall = false;
      this.ui.onDeviceStageText = '';
      this.core.showToast('端侧原生引擎未就绪');
      return false;
    }
    if (!this.ensureHdcdReadyForInstall('签名安装')) {
      return false;
    }
    const prevInstalledVer = this.core.getInstalledVersion(targetBundleName);
    const isUpdateFlow = prevInstalledVer.length > 0;
    const storeMatch = this.ui.apps.find((a: StoreApp) => a.bundleName === targetBundleName);
    const appLabel = displayName.trim() || (storeMatch ? storeMatch.name : targetBundleName);
    this.ui.busyOnDeviceInstall = true;
    this.ui.onDeviceStageText = '正在校验本机与云端证书…';
    try {
      if (!skipCertGuard) {
        if (this.ui.certs.length === 0) {
          await this.core.refreshCloudCerts(true);
        }
        const hasLocalP12 = oauth.fileExists(`${oauth.getWorkDir()}/arkdock_debug.p12`);
        const debugCerts = this.ui.certs.filter((c): boolean => !c.certType || c.certType === '1');
        const hasPairedRemote = debugCerts.some((c): boolean => c.paired || Boolean(c.canDirectUse));
        // 对齐 DevEco Studio 自动签名模式：本地无可用私钥且云端满 3/3 槽位时，自动删除最旧调试证书并新建
        if ((!hasLocalP12 || !hasPairedRemote) && debugCerts.length >= 3) {
          let oldest = debugCerts[0];
          for (let i = 1; i < debugCerts.length; i++) {
            const cur = debugCerts[i];
            if (cur.exp && (!oldest.exp || cur.exp < oldest.exp)) {
              oldest = cur;
            }
          }
          if (oldest && oldest.id) {
            this.ui.onDeviceStageText = `云端调试槽位已满 (3/3)，按 DevEco 模式自动替换最旧证书 (${oldest.name || oldest.id})…`;
            const delRes = await oauth.deleteCert(oldest.id);
            if (!delRes.ok) {
              this.core.appendLog('err', `自动替换最旧证书失败: ${delRes.error || oldest.id}`);
              this.ui.installResultState = 'error';
              this.ui.installResultTitle = isUpdateFlow ? '更新未完成' : '安装未完成';
              this.ui.installResultAppName = appLabel;
              this.ui.installResultBundle = targetBundleName;
              this.ui.installResultDetail = `云端 3 张调试证书已满，自动释放最旧证书失败：${delRes.error || '请到「我的 → 云端调试证书」手动删除 1 张后重试'}`;
              return false;
            }
            this.core.appendLog('ok', `已自动释放最旧云端调试证书 ${oldest.name || oldest.id}，即将创建新证书`);
          }
        }
      }
      const outcome = await executeSignAndInstallHap({
        hdc,
        oauth,
        filesDir,
        portNum,
        inputHapPath,
        targetBundleName,
        displayName: appLabel,
        detachedSelf,
        fullDeviceUdid: this.ui.fullDeviceUdid,
        realName: this.ui.realName,
        ensureUdid: () => this.probeAndFetchUdid(portNum),
        onStage: (text: string) => {
          this.ui.onDeviceStageText = text;
        }
      });
      if (outcome.refreshHistoryOnly) {
        this.ui.localSignHistory = await ArkDockDb.listLocalSignHistory(20);
        if (outcome.signatureConflict) {
          this.ui.conflictBundle = outcome.desiredBundleName || targetBundleName;
          this.ui.conflictProvisionType = 'debug';
          this.ui.conflictExistingVersion = '';
          this.ui.pendingInstallHapPath = inputHapPath;
          this.ui.pendingInstallIsSelf = detachedSelf;
          this.ui.showConflictModal = true;
          this.core.showToast(outcome.toastMessage);
          return false;
        }
      } else if (outcome.ok) {
        const finalBn = outcome.desiredBundleName || targetBundleName;
        if (outcome.installedVersion) {
          this.core.recordInstalledBundleVersion(finalBn, outcome.installedVersion);
        }
        await this.core.reloadStoreAndManagedFromDb();
        void this.core.refreshCloudCerts(true);
        this.core.appendLog('ok', outcome.toastMessage);
        if (!detachedSelf) {
          this.ui.installResultState = 'success';
          this.ui.installResultTitle = isUpdateFlow ? '更新成功' : '安装成功';
          this.ui.installResultAppName = appLabel;
          this.ui.installResultBundle = finalBn;
          this.ui.installResultVersion = outcome.installedVersion;
          this.ui.installResultDetail = outcome.rateKBps > 0
            ? `已完成端侧签名并安装（${outcome.rateKBps} KB/s），商店与续签状态已刷新`
            : '已完成端侧签名并安装，商店与续签状态已刷新';
        } else {
          this.core.showToast(outcome.toastMessage);
        }
        return true;
      }
      this.core.appendLog('err', outcome.toastMessage);
      this.ui.installResultState = 'error';
      this.ui.installResultTitle = isUpdateFlow ? '更新未完成' : '安装未完成';
      this.ui.installResultAppName = appLabel;
      this.ui.installResultBundle = outcome.desiredBundleName || targetBundleName;
      this.ui.installResultVersion = outcome.installedVersion;
      this.ui.installResultDetail = outcome.toastMessage;
      return false;
    } finally {
      this.ui.busyOnDeviceInstall = false;
      this.ui.onDeviceStageText = '';
    }
  }

  enqueueBeforeSelf(item: QueueItem): void {
    if (this.ui.queue.some((q: QueueItem) => q.bundleName === item.bundleName)) {
      this.core.showToast(`${item.name} 已在待安装队列中`);
      return;
    }
    const next = this.ui.queue.slice();
    const idx = next.findIndex((q: QueueItem) => q.isSelf);
    if (idx >= 0) {
      next.splice(idx, 0, item);
    } else {
      next.push(item);
    }
    this.ui.queue = next;
    this.core.showToast(`已加入队列（排在 ArkDock 本体之前）：${item.name}`);
  }

  async executeQueueAll(): Promise<void> {
    if (this.ui.queue.length === 0) {
      this.core.showToast('当前待安装队列为空');
      return;
    }
    if (this.ui.busyOnDeviceInstall) {
      return;
    }
    if (!this.ensureHdcdReadyForInstall('执行安装队列')) {
      return;
    }
    const out = await runExecuteQueueAll(
      this.ui.queue,
      (p: string, bn: string, isSelf: boolean) => this.signAndInstallLocalHap(p, bn, isSelf),
      (s: string) => {
        this.ui.onDeviceStageText = s;
      }
    );
    this.ui.queue = out.remaining;
    if (out.toast) {
      this.core.showToast(out.toast);
    }
  }

  scanInstalledDebugApps(silent: boolean = false): Promise<void> {
    if (this.scanInFlight) {
      return this.scanInFlight;
    }
    const task = this.executeScanInstalledDebugApps(silent).finally(() => {
      this.scanInFlight = null;
    });
    this.scanInFlight = task;
    return task;
  }

  private async executeScanInstalledDebugApps(silent: boolean): Promise<void> {
    const hdc = this.core.getHdcClient();
    const portNum = Number(this.ui.hdcdPort);
    if (!hdc || portNum <= 0) {
      if (!silent) this.core.showToast('请先探测并连通本机无线调试端口');
      return;
    }
    this.ui.busyScanManaged = true;
    try {
      const res = await scanDebugAppsOnDevice(hdc, portNum, this.ui.realName, this.ui.apps, await loadAutoRenewMap());
      if (!res.ok) {
        if (!silent) this.core.showToast(`读取已装应用列表失败: ${res.error}`);
        return;
      }
      this.core.setInstalledVersionMap(res.versionMap);
      if (res.scanned.length > 0) this.ui.managedApps = res.scanned;
      if (!silent) {
        this.core.showToast(res.scanned.length > 0 ? `已扫描到 ${res.scanned.length} 个本机调试签名应用` : '未扫描到调试签名应用');
      }
    } finally {
      this.ui.busyScanManaged = false;
    }
  }

  async handleManualRenewApp(m: ManagedApp): Promise<void> {
    const hapPath = resolveCachedHapPathForBundle(
      m.bundleName,
      AppStorage.get<string>('sandboxFilesDir') ?? '',
      this.ui.localSignHistory
    );
    if (!hapPath) {
      const storeMatch = this.ui.apps.find((a: StoreApp) => a.bundleName === m.bundleName && Boolean(a.downloadUrl));
      if (storeMatch) {
        this.core.showToast(`正在从商店源拉取 ${m.name} 最新包并续签…`);
        await this.triggerInstall(storeMatch);
        return;
      }
    }
    this.enqueueBeforeSelf({
      name: `${m.name} (手动续签)`,
      bundleName: m.bundleName,
      reason: m.daysLeft === 0 ? '已过期复活 · 普通 App' : `剩 ${m.daysLeft} 天 · 普通 App`,
      isSelf: m.isSelf,
      hapPath,
      version: m.version
    });
  }

  async installHapWithCollisionCheck(
    hapPath: string,
    targetBundleName: string,
    displayName: string = ''
  ): Promise<void> {
    if (this.ui.busyOnDeviceInstall) {
      this.core.showToast('正在执行签名安装，请稍候…');
      return;
    }
    if (!this.ensureHdcdReadyForInstall('安装应用')) {
      return;
    }
    this.dismissInstallResult();
    this.ui.busyOnDeviceInstall = true;
    this.ui.onDeviceStageText = '正在检查本机已装包状态…';
    let col = createNoCollisionResult();
    try {
      const hdc = this.core.getHdcClient();
      col = hdc
        ? await checkBundleSignatureCollision(hdc, Number(this.ui.hdcdPort), targetBundleName, this.ui.certSha256)
        : createNoCollisionResult();
    } catch (err) {
      this.ui.busyOnDeviceInstall = false;
      this.ui.onDeviceStageText = '';
      this.ui.installResultState = 'error';
      this.ui.installResultTitle = '预检失败';
      this.ui.installResultAppName = displayName || targetBundleName;
      this.ui.installResultBundle = targetBundleName;
      this.ui.installResultDetail = `检查已装应用失败: ${String(err)}`;
      return;
    }
    if (col.conflict) {
      this.ui.busyOnDeviceInstall = false;
      this.ui.onDeviceStageText = '';
      this.ui.conflictBundle = targetBundleName;
      this.ui.conflictProvisionType = col.provisionType;
      this.ui.conflictExistingVersion = col.version;
      this.ui.pendingInstallHapPath = hapPath;
      this.ui.pendingInstallIsSelf = targetBundleName === 'dev.arkdock.app';
      this.ui.showConflictModal = true;
      return;
    }
    await this.signAndInstallLocalHap(
      hapPath,
      targetBundleName,
      targetBundleName === 'dev.arkdock.app',
      false,
      true,
      displayName
    );
  }

  async triggerInstall(app: StoreApp): Promise<void> {
    if (this.ui.repoRefreshing || this.ui.busyDownloadId || this.ui.busyOnDeviceInstall) return;
    if (!matchesStoreSelection(app, this.ui.apps)) {
      this.core.showStaleSelection();
      return;
    }
    if (!this.ensureHdcdReadyForInstall(app.hasUpdate ? '更新应用' : '安装应用')) {
      this.ui.selectedApp = null;
      return;
    }
    this.ui.selectedApp = null;
    this.dismissInstallResult();
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!filesDir) {
      this.core.showToast('应用沙箱目录未就绪');
      return;
    }
    this.ui.busyDownloadId = app.id;
    this.ui.onDeviceStageText = `正在准备下载 ${app.name}…`;
    this.ui.downloadPercent = -1;
    this.ui.downloadSpeedText = '';
    this.ui.downloadSizeText = '';
    let prep: StoreDownloadOutcome;
    try {
      prep = await prepareStoreHapForInstall(app, filesDir, (stage: string) => {
        this.ui.onDeviceStageText = stage;
      }, this.ui.useInstallCache, (p: HapDownloadProgress) => {
        this.ui.downloadPercent = p.percent;
        this.ui.downloadSpeedText = formatDownloadSpeed(p.speedBytesPerSec);
        this.ui.downloadSizeText = formatDownloadSize(p.receivedBytes, p.totalBytes);
      });
    } finally {
      this.ui.busyDownloadId = '';
      this.ui.downloadPercent = -1;
      this.ui.downloadSpeedText = '';
      this.ui.downloadSizeText = '';
    }
    if (!prep.ok) {
      this.ui.onDeviceStageText = '';
      this.ui.installResultState = 'error';
      this.ui.installResultTitle = app.hasUpdate ? '更新下载失败' : '下载失败';
      this.ui.installResultAppName = app.name;
      this.ui.installResultBundle = app.bundleName;
      this.ui.installResultVersion = app.version;
      this.ui.installResultDetail = prep.error;
      return;
    }
    if (prep.downloadedBytes > 0) {
      this.ui.onDeviceStageText = `已下载 ${(prep.downloadedBytes / (1024 * 1024)).toFixed(1)} MB，准备签名安装…`;
    }
    this.ui.busyInstallAppId = app.id;
    try {
      await this.installHapWithCollisionCheck(prep.localPath, prep.bundleName, app.name);
    } finally {
      this.ui.busyInstallAppId = '';
    }
  }

  async handleBatchRenewExpiring(): Promise<void> {
    if (this.ui.busyBatchRenew || this.ui.busyOnDeviceInstall) {
      return;
    }
    const cands = this.ui.managedApps
      .filter((m: ManagedApp) => m.autoRenew && m.daysLeft <= 7)
      .sort((a: ManagedApp, b: ManagedApp) => (a.isSelf ? 1 : 0) - (b.isSelf ? 1 : 0));
    if (cands.length === 0) {
      this.core.showToast(
        this.ui.managedApps.length === 0
          ? '当前没有托管应用，请先扫描本机已装应用'
          : '当前没有开启自动续签且临期（≤7 天）或已过期的应用，可点击单项「续签」手动重签'
      );
      return;
    }
    this.ui.busyBatchRenew = true;
    try {
      for (let i = 0; i < cands.length; i++) {
        await this.handleManualRenewApp(cands[i]);
      }
      this.form.setCurrentTab(0);
      this.form.setQueueSeg(0);
      this.ui.showRenewSheet = true;
      if (this.ui.queue.length > 0) {
        await this.executeQueueAll();
      }
    } finally {
      this.ui.busyBatchRenew = false;
      this.core.refreshCacheStats();
    }
  }

  async handleLaunchBundle(bundleName: string): Promise<void> {
    const hdc = this.core.getHdcClient();
    const portNum = Number(this.ui.hdcdPort);
    if (!hdc || portNum <= 0 || !this.ui.hdcdOnline) {
      this.core.showToast('无线调试离线，请先探测并连通端口后再启动应用');
      return;
    }
    this.core.showToast(await launchBundleViaHdc(hdc, portNum, bundleName));
  }

  handleClearCache(): void {
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!filesDir) {
      return;
    }
    const cleared = CacheManager.clearCache(filesDir);
    this.core.refreshCacheStats();
    this.core.showToast(
      cleared.fileCount > 0 ? `已清理 ${cleared.fileCount} 个缓存文件，释放 ${cleared.totalLabel}` : '当前没有可清理的安装包缓存'
    );
  }

  async handlePickLocalHap(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
    if (!ctx || !filesDir) {
      this.core.showToast('沙箱上下文未就绪');
      return;
    }
    const res = await pickAndInspectLocalHap(ctx, filesDir, this.ui.keepOriginalBundle);
    if (res.ok) {
      this.form.setLocalHapPath(res.sandboxPath);
      this.ui.lastInspectMeta = res.meta;
      if (res.suggestedBundle) {
        this.form.setLocalCoexistBundle(res.suggestedBundle);
      }
      this.core.refreshCacheStats();
    }
    if (res.toastMessage) {
      this.core.showToast(res.toastMessage);
    }
  }
}
