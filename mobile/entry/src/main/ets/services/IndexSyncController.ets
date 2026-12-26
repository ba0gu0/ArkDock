import { common } from '@kit.AbilityKit';
import { parseDesktopQrPayload, QrPairParseResult, scanDesktopPairQr } from '../sync/QrScannerService';
import { DesktopPeerInfo, probeDesktopInfo, probeFirstReachableDesktop, registerPhoneBeacon, SyncPayload } from '../sync/SyncClient';
import { LanSyncServer } from '../sync/LanSyncServer';
import { buildSyncPreview, executeIncomingEnvelope, IncomingSyncEnvelope, rejectIncomingEnvelope, SyncPreviewInfo } from '../sync/SyncCoordinator';
import { ArkDockDb } from '../storage/ArkDockDb';
import { IndexUiState } from '../state/IndexUiState';
import { IndexController } from './IndexController';
import { IndexInstallController } from './IndexInstallController';
import { openDeveloperOptionsPage, openSystemAboutPage } from './SystemSettingsNavigator';
import { autoDiscoverHdcdPort } from './LocalFileActionsService';
import { rememberConnectedDesktop, runDesktopHeartbeat, runEncryptedIncrementalPull } from './DesktopHeartbeatService';
import { PendingHapTransferNotice } from './LanHapPullService';
import { dispatchPendingPairFromHeartbeat, resetPairPollState, startPairFastPoll, stopPairFastPoll } from './LanPairPollService';

export interface IndexSyncBridge {
  getManualPort: () => string;
  setManualPort: (v: string) => void;
  getDiscoveredDesktops: () => Array<DesktopPeerInfo>;
  setDiscoveredDesktops: (v: Array<DesktopPeerInfo>) => void;
  getBusyConnectLan: () => boolean;
  setBusyConnectLan: (v: boolean) => void;
  getPendingEnvelope: () => IncomingSyncEnvelope | null;
  setPendingEnvelope: (v: IncomingSyncEnvelope | null) => void;
  setPendingPreview: (v: SyncPreviewInfo | null) => void;
  getBusySyncAction: () => boolean;
  setBusySyncAction: (v: boolean) => void;
  onIncomingPcHap?: (host: string, port: number, udid: string, key: string, notice: PendingHapTransferNotice) => void;
}

export class IndexSyncController {
  private readonly ui: IndexUiState;
  private readonly ctrl: IndexController;
  private readonly inst: IndexInstallController;
  private readonly bridge: IndexSyncBridge;
  private heartbeatTimerId: number = -1;
  private livenessBusy: boolean = false;
  private pullInFlight: boolean = false;

  constructor(
    ui: IndexUiState,
    ctrl: IndexController,
    inst: IndexInstallController,
    bridge: IndexSyncBridge
  ) {
    this.ui = ui;
    this.ctrl = ctrl;
    this.inst = inst;
    this.bridge = bridge;
  }

  async checkFirstRunOnboarding(): Promise<void> {
    if (!ArkDockDb.isReady()) return;
    const done = await ArkDockDb.getSetting('onboardingDone');
    if (!done && !this.ui.loggedIn && this.ui.managedApps.length === 0) this.ui.showOnboarding = true;
  }

  finishOnboarding(): void {
    this.ui.showOnboarding = false;
    if (ArkDockDb.isReady()) void ArkDockDb.setSetting('onboardingDone', '1');
  }

  async handleOpenSystemAbout(): Promise<void> { this.ctrl.showToast((await openSystemAboutPage()).message); }

  async handleOpenDevOptions(): Promise<void> { this.ctrl.showToast((await openDeveloperOptionsPage()).message); }

  startDesktopHeartbeat(): void {
    this.stopDesktopHeartbeat();
    void this.refreshDesktopLiveness(true);
    this.heartbeatTimerId = setInterval(() => {
      void this.refreshDesktopLiveness(false);
    }, 5000);
  }

  stopDesktopHeartbeat(): void {
    stopPairFastPoll();
    if (this.heartbeatTimerId >= 0) {
      clearInterval(this.heartbeatTimerId);
      this.heartbeatTimerId = -1;
    }
  }

  async reprobeHdcdSilently(): Promise<void> {
    const portNum = Number(this.ui.hdcdPort);
    if (portNum <= 0 || portNum > 65535 || this.ui.busyDiscoverHdcd) {
      return;
    }
    const hdc = this.ctrl.getHdcClient();
    if (!hdc) {
      return;
    }
    const online = await hdc.probePort(portNum);
    this.ui.hdcdOnline = online;
  }

  async refreshDesktopLiveness(broadcastUdp: boolean): Promise<void> {
    if (this.livenessBusy || this.bridge.getBusyConnectLan()) {
      return;
    }
    this.livenessBusy = true;
    try {
      const udid = this.ui.fullDeviceUdid || this.ui.boundDeviceUdid || 'ohos_device';
      const lanPairKey = AppStorage.get<string>('lanPairKey') ?? '';
      const outcome = await runDesktopHeartbeat(
        this.bridge.getDiscoveredDesktops(),
        udid,
        this.ui.deviceModelName,
        lanPairKey,
        broadcastUdp
      );
      this.ui.pcOnline = outcome.online;
      this.ui.pcTransport = outcome.transport;
      this.ui.pcActiveLabel = outcome.activeLabel;
      this.bridge.setDiscoveredDesktops(outcome.peers);

      const logCb = (lvl: 'info' | 'ok' | 'warn' | 'err', msg: string): void => { this.ctrl.appendLog(lvl, msg); };
      if (outcome.online) {
        dispatchPendingPairFromHeartbeat(
          outcome.activeHost,
          outcome.activePort,
          udid,
          outcome.pendingPinPair,
          outcome.pendingPinConfirm,
          () => { void this.refreshDesktopLiveness(false); },
          () => (AppStorage.get<string>('lanPairKey') ?? '').length === 64,
          logCb
        );
      }
      if (outcome.online && outcome.syncNeeded && lanPairKey.length === 64 &&
        !this.pullInFlight && !this.ui.busyOnDeviceInstall && !this.ui.repoRefreshing && !this.bridge.getBusySyncAction()) {
        this.pullInFlight = true;
        void runEncryptedIncrementalPull(outcome.activeHost, outcome.activePort, udid, lanPairKey, outcome.pendingTaskId, {
          filesDir: AppStorage.get<string>('sandboxFilesDir') ?? '',
          persistSynced: (p: SyncPayload) => this.ctrl.persistSyncedPayload(p),
          onConfirmEnvelope: (rawEnv: string) => { this.handlePendingSyncEnvelope(rawEnv); },
          onLog: logCb, onSyncSummary: (s: string) => { this.ui.lastSyncSummary = s; }
        }).finally(() => { this.pullInFlight = false; });
      }
      if (outcome.online && outcome.pendingHap && lanPairKey.length === 64 &&
        !this.ui.busyOnDeviceInstall && !this.ui.busyDownloadId && this.bridge.onIncomingPcHap) {
        this.bridge.onIncomingPcHap(outcome.activeHost, outcome.activePort, udid, lanPairKey, outcome.pendingHap);
      }
    } finally { this.livenessBusy = false; }
  }

  handleUdpPeersUpdated(peers: Array<DesktopPeerInfo>): void {
    this.bridge.setDiscoveredDesktops(peers);
    if (peers.length > 0 && !this.ui.pcOnline) {
      void this.refreshDesktopLiveness(false);
    }
  }

  resetConnectCard(): void {
    if (!this.bridge.getBusyConnectLan()) {
      this.ui.pcConnectState = 'idle';
      this.ui.pcConnectProgress = 0;
      this.ui.pcConnectStage = '';
      this.ui.pcConnectDetail = '';
    }
  }

  async handleAutoDiscoverHdcd(): Promise<void> {
    if (this.ui.busyDiscoverHdcd) {
      return;
    }
    this.ui.busyDiscoverHdcd = true;
    this.ui.hdcdDiscoverProgress = 8;
    this.ui.hdcdDiscoverStage = '阶段 1/3 · 扫描本机回环无线调试端口…';
    let targetCap = 42;
    const tickId = setInterval(() => {
      if (this.ui.hdcdDiscoverProgress < targetCap) {
        this.ui.hdcdDiscoverProgress = Math.min(targetCap, this.ui.hdcdDiscoverProgress + 3);
      }
    }, 140);
    try {
      const res = await autoDiscoverHdcdPort(
        AppStorage.get<common.UIAbilityContext>('abilityContext'),
        (h: string) => {
          this.ui.scanHint = h;
          if (h.includes('阶段 2') || h.includes('UDP 8710')) {
            targetCap = 68;
            if (this.ui.hdcdDiscoverProgress < 48) this.ui.hdcdDiscoverProgress = 48;
            this.ui.hdcdDiscoverStage = '阶段 2/3 · 探测本机 UDP 8710 广播…';
          } else if (h.includes('阶段 3') || h.includes('mDNS')) {
            targetCap = 88;
            if (this.ui.hdcdDiscoverProgress < 72) this.ui.hdcdDiscoverProgress = 72;
            this.ui.hdcdDiscoverStage = '阶段 3/3 · 扫描系统 mDNS 无线调试服务…';
          }
        }
      );
      this.ui.scanHint = res.hint;
      if (res.found) {
        targetCap = 96;
        this.ui.hdcdDiscoverProgress = 92;
        this.ui.hdcdDiscoverStage = `已发现端口 :${res.port}，正在 RSA 握手验证…`;
        this.ui.hdcdPort = String(res.port);
        this.bridge.setManualPort(this.ui.hdcdPort);
        await this.inst.probeAndFetchUdid(res.port);
        this.ui.hdcdDiscoverProgress = 100;
        this.ui.hdcdDiscoverStage = this.ui.hdcdOnline
          ? `无线调试已连通 (:${res.port})`
          : `已发现端口 :${res.port}，但握手未通过`;
        this.ctrl.showToast(this.ui.hdcdOnline
          ? `已连通无线调试端口 :${res.port}`
          : `已发现端口 :${res.port}，请在系统弹窗中允许本机调试`);
      } else {
        this.ui.hdcdOnline = false;
        this.ui.hdcdDiscoverProgress = 100;
        this.ui.hdcdDiscoverStage = '未探测到在线无线调试端口';
        this.ctrl.showToast('未探测到无线调试端口，请先开启无线调试');
      }
    } finally {
      clearInterval(tickId);
      this.ui.busyDiscoverHdcd = false;
    }
  }

  async handleHandshakeAndSavePort(): Promise<void> {
    const trimmed = this.bridge.getManualPort().trim();
    const portNum = Number(trimmed);
    if (trimmed.length === 0 || portNum <= 0 || portNum > 65535) {
      this.ctrl.showToast('请输入有效的端口号 (1-65535)');
      return;
    }
    this.ui.hdcdPort = trimmed;
    if (ArkDockDb.isReady()) {
      await ArkDockDb.setSetting('hdcdPort', this.ui.hdcdPort);
    }
    const udid = await this.inst.probeAndFetchUdid(portNum);
    if (this.ui.hdcdOnline) {
      this.ui.showHdcdModal = false;
      this.ctrl.showToast(udid ? `已连通本机调试端口 :${this.ui.hdcdPort}` : `已连通本机无线调试端口 :${this.ui.hdcdPort}`);
    } else {
      this.ctrl.showToast(`已保存端口 :${this.ui.hdcdPort}，但握手未通过`);
    }
  }

  handleRefreshMdns(): void {
    const ok = LanSyncServer.broadcastDiscoverPc();
    void this.refreshDesktopLiveness(true);
    this.ctrl.showToast(ok ? '正在广播探测同 Wi-Fi 电脑端与 USB 通道…' : '正在探测电脑端在线状态…');
  }

  async probeLoopbackDesktop(silent: boolean): Promise<void> {
    await this.refreshDesktopLiveness(!silent);
    if (this.ui.pcOnline && !silent) {
      this.ctrl.showToast(`已连接到电脑端 (${this.ui.pcActiveLabel})`);
    }
  }

  private applyConnectedDesktop(info: DesktopPeerInfo): void {
    const isUsb = info.lanIp === '127.0.0.1';
    const updated = isUsb ? LanSyncServer.upsertDesktopPeer(info) : LanSyncServer.replaceLanDesktopPeer(info);
    this.bridge.setDiscoveredDesktops(updated);
    this.ui.pcOnline = true;
    this.ui.pcTransport = isUsb ? 'usb_rport' : 'lan';
    this.ui.pcActiveLabel = isUsb ? '调试转发通道' : `${info.lanIp}:${info.lanPort}`;
    if (!isUsb) {
      void rememberConnectedDesktop(info.lanIp, info.lanPort);
    }
  }

  async handleRegisterDesktopPeer(peer: DesktopPeerInfo): Promise<void> {
    if (this.bridge.getBusyConnectLan()) {
      return;
    }
    this.bridge.setBusyConnectLan(true);
    this.ui.pcConnectState = 'connecting';
    this.ui.pcConnectProgress = 45;
    this.ui.pcConnectStage = '正在连接并上报电脑端…';
    this.ui.pcConnectDetail = `${peer.lanIp}:${peer.lanPort}`;
    try {
      const info = await probeDesktopInfo(peer.lanIp, peer.lanPort, 1800);
      if (!info) {
        LanSyncServer.removeDesktopPeer(peer.lanIp, peer.lanPort);
        this.bridge.setDiscoveredDesktops(LanSyncServer.listDiscoveredDesktops());
        this.ui.pcOnline = false;
        this.ui.pcConnectState = 'error';
        this.ui.pcConnectProgress = 100;
        this.ui.pcConnectStage = '电脑端当前不可达';
        this.ui.pcConnectDetail = `${peer.lanIp}:${peer.lanPort} 未响应，请确认电脑端已打开且在同一 Wi-Fi`;
        return;
      }
      this.ui.pcConnectProgress = 80;
      const udid = this.ui.fullDeviceUdid || this.ui.boundDeviceUdid || 'ohos_device';
      const res = await registerPhoneBeacon(info.lanIp, info.lanPort, udid, this.ui.deviceModelName, 18997);
      if (res.ok) {
        this.applyConnectedDesktop(info);
        this.ui.pcConnectState = 'success';
        this.ui.pcConnectProgress = 100;
        this.ui.pcConnectStage = '已成功连接电脑端';
        this.ui.pcConnectDetail = `${info.lanIp}:${info.lanPort} · 双向在线状态已同步`;
        this.ctrl.appendLog('ok', `已连接电脑端 ${info.lanIp}:${info.lanPort}`);
      } else {
        this.ui.pcConnectState = 'error';
        this.ui.pcConnectProgress = 100;
        this.ui.pcConnectStage = '上报电脑端未通过';
        this.ui.pcConnectDetail = res.error || '请确认电脑端已启动';
      }
    } finally {
      this.bridge.setBusyConnectLan(false);
    }
  }

  async handleIncomingPairUri(rawUri: string): Promise<void> {
    const qr = parseDesktopQrPayload(rawUri);
    this.ui.showOnboarding = false;
    this.ui.showDesktopSyncModal = true;
    await this.connectWithQrPairResult(qr);
  }

  async handleScanQrPair(): Promise<void> {
    if (this.bridge.getBusyConnectLan()) {
      return;
    }
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const qr = await scanDesktopPairQr(ctx);
    if (!qr.cancelled) {
      this.ui.showDesktopSyncModal = true;
    }
    await this.connectWithQrPairResult(qr);
  }

  private async connectWithQrPairResult(qr: QrPairParseResult): Promise<void> {
    if (qr.cancelled || this.bridge.getBusyConnectLan()) {
      return;
    }
    if (!qr.ok || qr.ips.length === 0) {
      this.ui.pcConnectState = 'error';
      this.ui.pcConnectProgress = 100;
      this.ui.pcConnectStage = '二维码无法识别';
      this.ui.pcConnectDetail = qr.error || '未识别到有效的电脑配对二维码';
      this.ctrl.appendLog('warn', `扫码未识别有效配对码：${qr.error || '空内容'}`);
      return;
    }
    if (!qr.token) {
      this.ui.pcConnectState = 'error';
      this.ui.pcConnectProgress = 100;
      this.ui.pcConnectStage = '二维码缺少安全令牌';
      this.ui.pcConnectDetail = '请在最新版电脑端重新打开「扫码连接」弹窗';
      this.ctrl.appendLog('warn', '扫码结果缺少一次性安全令牌');
      return;
    }
    this.bridge.setBusyConnectLan(true);
    this.ui.pcConnectState = 'connecting';
    this.ui.pcConnectProgress = 22;
    this.ui.pcConnectStage = '正在连接电脑端…';
    this.ui.pcConnectDetail = `共 ${qr.ips.length} 个候选地址，准备探测端口 :${qr.port}`;
    let shouldRefreshAfterQr = false;
    try {
      this.ctrl.appendLog('info', `扫码解析成功，探测 ${qr.ips.join(', ')}:${qr.port}`);
      const probeList = qr.ips.slice();
      if (!probeList.includes('127.0.0.1')) {
        probeList.push('127.0.0.1');
      }
      const info = await probeFirstReachableDesktop(probeList, qr.port, (ip: string, idx: number, total: number) => {
        this.ui.pcConnectProgress = Math.min(72, 28 + Math.round(((idx + 1) / Math.max(total, 1)) * 42));
        this.ui.pcConnectStage = ip === '127.0.0.1' ? '尝试调试转发通道回落…' : '正在探测电脑内网地址…';
        this.ui.pcConnectDetail = `${ip}:${qr.port}（${idx + 1}/${total}）`;
      });
      if (!info) {
        this.ui.pcConnectState = 'error';
        this.ui.pcConnectProgress = 100;
        this.ui.pcConnectStage = '无法连接到电脑端';
        this.ui.pcConnectDetail = `已探测 ${qr.ips.join(', ')}:${qr.port} 均不可达；请确认同一 Wi-Fi，如已开启 VPN/代理请放行局域网网段直连`;
        this.ctrl.appendLog('err', `扫码探测失败，以下内网地址均不可达：${qr.ips.join(', ')}:${qr.port}`);
        void this.refreshDesktopLiveness(false);
        return;
      }
      this.ui.pcConnectProgress = 84;
      this.ui.pcConnectStage = '正在校验安全令牌与配对身份…';
      this.ui.pcConnectDetail = `${info.lanIp}:${info.lanPort}`;
      const udid = this.ui.fullDeviceUdid || this.ui.boundDeviceUdid || 'ohos_device';
      let lanPairKey = AppStorage.get<string>('lanPairKey') ?? '';
      if (lanPairKey.length !== 64 && ArkDockDb.isReady()) {
        lanPairKey = await ArkDockDb.getSetting('lanPairKey', '');
        if (lanPairKey.length === 64) AppStorage.setOrCreate('lanPairKey', lanPairKey);
      }
      const res = await registerPhoneBeacon(
        info.lanIp, info.lanPort, udid, this.ui.deviceModelName, 18997, qr.token, lanPairKey
      );
      if (res.ok) {
        this.applyConnectedDesktop(info);
        this.ui.pcConnectState = 'success';
        this.ui.pcConnectProgress = 100;
        if (res.mutualVerified) {
          this.ui.lastSyncSummary = `已自动重连电脑 ${info.lanIp}:${info.lanPort}`;
          this.ui.pcConnectStage = '已识别已配对电脑 · 已自动重连';
          this.ui.pcConnectDetail = `${info.lanIp}:${info.lanPort} · 电脑地址已更新，无需重新配对`;
          this.ctrl.appendLog('ok', `扫码识别已配对电脑并更新地址：${info.lanIp}:${info.lanPort}`);
          shouldRefreshAfterQr = true;
        } else {
          this.ui.lastSyncSummary = `已连接电脑 ${info.lanIp}:${info.lanPort}`;
          this.ui.pcConnectStage = '已连接电脑端，等待 6 位码配对';
          this.ui.pcConnectDetail = `${info.lanIp}:${info.lanPort} · 电脑端将自动弹出配对码验证`;
          this.ctrl.appendLog('ok', `扫码安全连接成功：${info.lanIp}:${info.lanPort}（等待安全配对）`);
          shouldRefreshAfterQr = true;
          startPairFastPoll(
            () => { void this.refreshDesktopLiveness(false); },
            () => (AppStorage.get<string>('lanPairKey') ?? '').length === 64
          );
        }
      } else {
        this.ui.pcConnectState = 'error';
        this.ui.pcConnectProgress = 100;
        this.ui.pcConnectStage = '安全令牌验证未通过';
        this.ui.pcConnectDetail = res.error || '请点击电脑端「刷新一次性二维码」后重新扫码';
        this.ctrl.appendLog('err', `扫码信标验证未通过：${res.error || '未知错误'}`);
      }
    } finally {
      this.bridge.setBusyConnectLan(false);
    }
    if (shouldRefreshAfterQr) {
      void this.refreshDesktopLiveness(false);
    }
  }

  handlePendingSyncEnvelope(raw: string): void {
    try {
      const env = JSON.parse(raw) as IncomingSyncEnvelope;
      if (!env.requireConfirm) {
        void this.runEnvelopeSync(env, false);
      } else {
        const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
        this.bridge.setPendingEnvelope(env);
        this.bridge.setPendingPreview(buildSyncPreview(env, filesDir));
      }
    } catch (err) {
      this.ctrl.appendLog('err', `解析待处理同步信封状态失败: ${String(err)}`);
    }
  }

  async runEnvelopeSync(env: IncomingSyncEnvelope, userConfirmed: boolean): Promise<void> {
    if (this.bridge.getBusySyncAction()) {
      return;
    }
    this.bridge.setBusySyncAction(true);
    if (!userConfirmed) {
      this.ctrl.showToast('正在同步电脑软件源与应用列表…');
    }
    try {
      const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
      const udid = this.ui.fullDeviceUdid || this.ui.boundDeviceUdid;
      const res = await executeIncomingEnvelope(
        env, filesDir, udid, userConfirmed,
        (p: SyncPayload | null) => {
          if (p?.lanIp && p.lanIp !== '127.0.0.1') {
            void rememberConnectedDesktop(p.lanIp, p.lanPort || 18996);
          }
          return this.ctrl.persistSyncedPayload(p);
        },
        (msg: string) => { this.ctrl.appendLog('info', msg); }
      );
      this.bridge.setPendingEnvelope(null);
      this.bridge.setPendingPreview(null);
      if (res.ok) {
        this.ui.lastSyncSummary = '已完成电脑端软件源与应用列表同步';
        this.ctrl.showToast(
          res.sealedCount > 0
            ? `已确认配对并写入 HUKS（${res.userName || this.ui.accountName}，封存 ${res.sealedCount} 项）`
            : '已完成电脑软件源与应用列表同步'
        );
        void this.refreshDesktopLiveness(false);
      } else {
        this.ctrl.showToast(`电脑同步失败：${res.error}`);
      }
    } finally {
      this.bridge.setBusySyncAction(false);
    }
  }

  async handleRejectEnvelope(): Promise<void> {
    const env = this.bridge.getPendingEnvelope();
    if (!env || this.bridge.getBusySyncAction()) {
      return;
    }
    this.bridge.setBusySyncAction(true);
    try {
      const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
      const udid = this.ui.fullDeviceUdid || this.ui.boundDeviceUdid;
      await rejectIncomingEnvelope(env, filesDir, udid);
      this.bridge.setPendingEnvelope(null);
      this.bridge.setPendingPreview(null);
      this.ctrl.showToast('已拒绝本次电脑同步请求');
    } finally {
      this.bridge.setBusySyncAction(false);
    }
  }

  async handleResetLanPairKey(): Promise<void> {
    resetPairPollState();
    AppStorage.setOrCreate('lanPairKey', '');
    if (ArkDockDb.isReady()) {
      await ArkDockDb.setSetting('lanPairKey', '');
    }
    this.ctrl.showToast('已重置本机局域网配对记录（lanPairKey），下次同步将重新配对');
  }
}
