import { formatDownloadSize, formatDownloadSpeed, HapDownloadProgress } from '../store/SourceUpdater';
import { IndexUiState } from '../state/IndexUiState';
import { IndexController } from './IndexController';
import { IndexInstallController } from './IndexInstallController';
import { IndexActionBridge } from './IndexActionController';
import {
  formatPullStageText,
  PendingHapTransferNotice,
  pullPushedHapFromPc
} from './LanHapPullService';
import { getSelfSignatureIdentity } from '../sync/SyncClient';
import { checkArkDockSelfUpdate, downloadArkDockSelfUpdate } from './SelfUpdateService';

export class IndexUpdateController {
  private readonly ui: IndexUiState;
  private readonly ctrl: IndexController;
  private readonly inst: IndexInstallController;
  private readonly bridge: IndexActionBridge;
  private pcHapPullInFlight: boolean = false;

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

  async handleIncomingPcHap(
    hostIp: string,
    port: number,
    udid: string,
    lanPairKey: string,
    notice: PendingHapTransferNotice
  ): Promise<void> {
    if (this.pcHapPullInFlight || this.ui.busyOnDeviceInstall || this.ui.busyDownloadId) return;
    this.pcHapPullInFlight = true;
    this.ui.busyDownloadId = `pc_${notice.transferId}`;
    this.ui.onDeviceStageText = `正在接收电脑推送 ${notice.displayName}…`;
    this.ui.downloadPercent = 0;
    this.ui.downloadSpeedText = '';
    this.ui.downloadSizeText = '';
    try {
      const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
      const res = await pullPushedHapFromPc(
        hostIp, port, udid, lanPairKey, notice, filesDir,
        (p: HapDownloadProgress) => {
          this.ui.downloadPercent = p.percent;
          this.ui.downloadSpeedText = formatDownloadSpeed(p.speedBytesPerSec);
          this.ui.downloadSizeText = formatDownloadSize(p.receivedBytes, p.totalBytes);
          this.ui.onDeviceStageText = formatPullStageText(notice.displayName, p);
        },
        (stageText: string) => {
          this.ui.onDeviceStageText = stageText;
        }
      );
      if (res.ok && res.guide) {
        this.bridge.setLocalHapPath(res.guide.localPath);
        if (res.meta) this.ui.lastInspectMeta = res.meta;
        this.bridge.setLocalCoexistBundle(res.guide.targetBundleName);
        await this.ctrl.reloadStoreAndManagedFromDb();
        this.ui.incomingHap = res.guide;
        this.ctrl.appendLog('ok', `已接收电脑推送 ${res.guide.displayName} v${res.guide.versionName} 并加入本地自签列表`);
      } else if (res.error) {
        this.ctrl.appendLog('err', `接收电脑推送包失败：${res.error}`);
        this.ctrl.showToast(`接收电脑安装包失败：${res.error}`);
      }
    } finally {
      this.ui.busyDownloadId = '';
      this.ui.onDeviceStageText = '';
      this.ui.downloadPercent = -1;
      this.ui.downloadSpeedText = '';
      this.ui.downloadSizeText = '';
      this.pcHapPullInFlight = false;
    }
  }

  handleInstallIncomingHapNow(): void {
    const guide = this.ui.incomingHap;
    if (!guide) return;
    this.ui.incomingHap = null;
    this.bridge.setLocalHapPath(guide.localPath);
    this.bridge.setLocalCoexistBundle(guide.targetBundleName);
    if (!this.ui.hdcdOnline) {
      this.bridge.setCurrentTab(2);
      this.ui.showHdcdModal = true;
      this.ctrl.showToast('请先连接本机无线调试，连上后在本地自签页点击立即安装');
      return;
    }
    void this.inst.signAndInstallLocalHap(guide.localPath, guide.targetBundleName, guide.isSelfUpdate, false, false, guide.displayName);
  }

  handleOpenIncomingHapInLocalSign(): void {
    const guide = this.ui.incomingHap;
    this.ui.incomingHap = null;
    if (guide) {
      this.bridge.setLocalHapPath(guide.localPath);
      this.bridge.setLocalCoexistBundle(guide.targetBundleName);
    }
    this.bridge.setCurrentTab(2);
  }

  async handleCheckSelfUpdate(currentVersion: string): Promise<void> {
    if (this.ui.selfUpdateBusy) return;
    this.ui.selfUpdateBusy = true;
    this.ui.selfUpdateState = 'checking';
    this.ui.selfUpdateMessage = '正在连接 GitHub 检查 ArkDock 更新…';
    try {
      const selfId = getSelfSignatureIdentity();
      const res = await checkArkDockSelfUpdate(currentVersion || selfId.versionName, selfId.versionCode);
      this.ui.selfUpdateState = res.status;
      this.ui.selfUpdateLatest = res.latestVersion;
      this.ui.selfUpdateTag = res.releaseTag;
      this.ui.selfUpdateUrl = res.downloadUrl;
      this.ui.selfUpdateSha256 = res.sha256;
      this.ui.selfUpdateSize = res.sizeLabel;
      this.ui.selfUpdateMessage = res.message;
      this.ctrl.showToast(res.message);
      if (res.status === 'available' && this.ui.activeSettingSheet !== 'update') {
        this.ui.activeSettingSheet = 'update';
      }
    } finally {
      this.ui.selfUpdateBusy = false;
    }
  }

  async handleDownloadSelfUpdate(): Promise<void> {
    if (this.ui.selfUpdateBusy || this.ui.busyDownloadId || this.ui.busyOnDeviceInstall) return;
    if (!this.ui.selfUpdateUrl) {
      this.ctrl.showToast('请先检查更新获取下载地址');
      return;
    }
    this.ui.activeSettingSheet = '';
    this.ui.busyDownloadId = 'self_update';
    this.ui.onDeviceStageText = `正在从 GitHub 下载 ArkDock v${this.ui.selfUpdateLatest}…`;
    this.ui.downloadPercent = 0;
    this.ui.downloadSpeedText = '';
    this.ui.downloadSizeText = '';
    try {
      const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
      const dl = await downloadArkDockSelfUpdate(
        this.ui.selfUpdateUrl, this.ui.selfUpdateSha256, this.ui.selfUpdateLatest, filesDir,
        (p: HapDownloadProgress) => {
          this.ui.downloadPercent = p.percent;
          this.ui.downloadSpeedText = formatDownloadSpeed(p.speedBytesPerSec);
          this.ui.downloadSizeText = formatDownloadSize(p.receivedBytes, p.totalBytes);
        }
      );
      if (dl.ok && dl.guide) {
        this.bridge.setLocalHapPath(dl.guide.localPath);
        this.bridge.setLocalCoexistBundle('dev.arkdock.app');
        await this.ctrl.reloadStoreAndManagedFromDb();
        this.ui.incomingHap = dl.guide;
      } else {
        this.ctrl.showToast(`下载更新失败：${dl.error}`);
      }
    } finally {
      this.ui.busyDownloadId = '';
      this.ui.onDeviceStageText = '';
      this.ui.downloadPercent = -1;
      this.ui.downloadSpeedText = '';
      this.ui.downloadSizeText = '';
    }
  }
}
