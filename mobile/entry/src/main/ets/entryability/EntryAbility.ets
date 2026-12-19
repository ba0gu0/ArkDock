import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DesktopPeerInfo, registerPhoneBeacon } from '../sync/SyncClient';
import { LanSyncServer } from '../sync/LanSyncServer';
import { parseSyncJson } from '../sync/SyncClient';
import { IncomingSyncEnvelope } from '../sync/SyncCoordinator';
import { ArkDockDb } from '../storage/ArkDockDb';

const LOG_DOMAIN = 0x0A3D;
const LOG_TAG = 'EntryAbility';

interface Base64DecodeResult {
  text: string;
  error: string;
}

export default class EntryAbility extends UIAbility {
  private syncSeqCounter: number = 0;
  private mainWindow?: window.Window;
  private readonly onCutoutChange = (event: window.AvoidAreaOptions): void => {
    if (event.type === window.AvoidAreaType.TYPE_CUTOUT && this.mainWindow) {
      this.updateCutoutInsets(this.mainWindow, event.area);
    }
  };

  private updateCutoutInsets(main: window.Window, area: window.AvoidArea): void {
    try {
      const ui = main.getUIContext();
      AppStorage.setOrCreate('sideCutoutLeft', ui.px2vp(area.leftRect.width));
      AppStorage.setOrCreate('sideCutoutRight', ui.px2vp(area.rightRect.width));
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Unable to apply camera cutout insets: %{public}s', String(err));
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('sandboxFilesDir', this.context.filesDir);
    AppStorage.setOrCreate('abilityContext', this.context);
    ArkDockDb.init(this.context).then((ok: boolean) => {
      AppStorage.setOrCreate('dbReady', ok);
    });
    this.startLanSyncListener();
    this.handleBootstrapSyncIntent(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('sandboxFilesDir', this.context.filesDir);
    this.handleBootstrapSyncIntent(want);
  }

  private enqueueIncomingEnvelope(env: IncomingSyncEnvelope): void {
    AppStorage.setOrCreate('pendingSyncEnvelopeJson', JSON.stringify(env));
    AppStorage.setOrCreate('pendingSyncSeq', env.seq);
    AppStorage.setOrCreate('pendingTaskId', env.taskId);
    AppStorage.setOrCreate('pendingRequireConfirm', env.requireConfirm);
    hilog.info(LOG_DOMAIN, LOG_TAG,
      'Enqueued sync seq=%{public}d task=%{public}s ch=%{public}s b64=%{public}d raw=%{public}d',
      env.seq, env.taskId, env.sourceChannel, env.b64Length, env.rawJson.length);
  }

  private lastAutoBeaconMap: Map<string, number> = new Map<string, number>();

  private startLanSyncListener(): void {
    LanSyncServer.start((jsonText: string) => {
      const parsed = parseSyncJson(jsonText);
      const taskId = parsed?.taskId || `lan_${Date.now()}`;
      const filesDir = this.context.filesDir;
      this.syncSeqCounter += 1;
      this.enqueueIncomingEnvelope({
        seq: this.syncSeqCounter,
        taskId,
        sourceChannel: 'lan_wifi',
        rawJson: jsonText,
        reqPath: '',
        ackPath: `${filesDir}/arkdock_sync_ack.json`,
        requireConfirm: Boolean(parsed?.requireConfirm),
        lanAckUrl: parsed?.lanAckUrl ?? '',
        b64Length: 0,
        decodeError: parsed ? '' : '局域网同步 JSON 解析失败'
      });
    }, (peers: Array<DesktopPeerInfo>) => {
      const udid = AppStorage.get<string>('fullDeviceUdid') || AppStorage.get<string>('boundDeviceUdid') || '';
      if (!udid) {
        return;
      }
      const now = Date.now();
      for (let i = 0; i < peers.length; i++) {
        const p = peers[i];
        const key = `${p.lanIp}:${p.lanPort}`;
        const last = this.lastAutoBeaconMap.get(key) ?? 0;
        if (now - last > 60000) {
          this.lastAutoBeaconMap.set(key, now);
          void registerPhoneBeacon(p.lanIp, p.lanPort, udid, 'HarmonyOS Device', 18997);
        }
      }
    });
  }

  private decodeBase64Utf8(rawB64: string): Base64DecodeResult {
    const cleaned = (rawB64 || '').replace(/\s+/g, '').replace(/-/g, '+').replace(/_/g, '/');
    if (cleaned.length === 0) {
      return { text: '', error: '' };
    }
    const padLen = (4 - (cleaned.length % 4)) % 4;
    const padded = padLen > 0 ? `${cleaned}${'='.repeat(padLen)}` : cleaned;
    try {
      const helper = new util.Base64Helper();
      const bytes = helper.decodeSync(padded);
      const decoder = util.TextDecoder.create('utf-8');
      return { text: decoder.decodeToString(bytes), error: '' };
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'decodeBase64Utf8 failed (len=%{public}d): %{public}s',
        cleaned.length, String(err));
      return { text: '', error: `Base64 解码失败（len=${cleaned.length}）: ${String(err)}` };
    }
  }

  private stageIncomingArksyncUri(uri: string): void {
    try {
      const destDir = `${this.context.filesDir}/arksync_imports`;
      try {
        fs.mkdirSync(destDir);
      } catch {
        // ignore if already exists
      }
      const destPath = `${destDir}/incoming_${Date.now()}.arksync`;
      const srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const dstFile = fs.openSync(destPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        const chunk = new ArrayBuffer(64 * 1024);
        let readLen = fs.readSync(srcFile.fd, chunk);
        while (readLen > 0) {
          fs.writeSync(dstFile.fd, chunk, { length: readLen });
          readLen = fs.readSync(srcFile.fd, chunk);
        }
      } finally {
        fs.closeSync(srcFile);
        fs.closeSync(dstFile);
      }
      const prevSeq = AppStorage.get<number>('incomingArksyncSeq') ?? 0;
      AppStorage.setOrCreate('incomingArksyncPath', destPath);
      AppStorage.setOrCreate('incomingArksyncSeq', prevSeq + 1);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Staged incoming .arksync to %{public}s', destPath);
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'stageIncomingArksyncUri failed: %{public}s', String(err));
    }
  }

  private handleBootstrapSyncIntent(want: Want): void {
    const rawUri = want.uri ? String(want.uri).trim() : '';
    if (rawUri.toLowerCase().startsWith('arkdock://pair')) {
      const prevPairSeq = AppStorage.get<number>('incomingPairSeq') ?? 0;
      AppStorage.setOrCreate('incomingPairUri', rawUri);
      AppStorage.setOrCreate('incomingPairSeq', prevPairSeq + 1);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Received Deep Link pair URI (len=%{public}d)', rawUri.length);
    } else if (rawUri.length > 0 && decodeURIComponent(rawUri).toLowerCase().endsWith('.arksync')) {
      this.stageIncomingArksyncUri(rawUri);
    }
    const params = want.parameters;
    if (!params) {
      return;
    }
    if (params['action'] === 'arksync_envelope') {
      const filesDir = this.context.filesDir;
      const defaultReq = `${filesDir}/arkdock_sync_req.json`;
      const defaultAck = `${filesDir}/arkdock_sync_ack.json`;
      const taskId = String(params['taskId'] ?? '').trim() || `hdc_${Date.now()}`;
      const b64 = String(params['payloadB64'] ?? '');
      const decoded = this.decodeBase64Utf8(b64);
      this.syncSeqCounter += 1;
      this.enqueueIncomingEnvelope({
        seq: this.syncSeqCounter,
        taskId,
        sourceChannel: 'hdc_envelope',
        rawJson: decoded.text,
        reqPath: String(params['reqPath'] ?? defaultReq),
        ackPath: String(params['ackPath'] ?? defaultAck),
        requireConfirm: String(params['requireConfirm'] ?? 'false') === 'true',
        lanAckUrl: String(params['lanAckUrl'] ?? ''),
        b64Length: b64.length,
        decodeError: decoded.error
      });
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      windowStage.loadContent('pages/Index').then(() => {
        const main = windowStage.getMainWindowSync();
        this.mainWindow = main;
        this.updateCutoutInsets(main, main.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT));
        main.on('avoidAreaChange', this.onCutoutChange);
      }).catch((err: Object) => {
        console.error(`[ArkDock] loadContent failed: ${String(err)}`);
      });
    } catch (err) {
      console.error(`[ArkDock] onWindowStageCreate error: ${String(err)}`);
    }
  }

  onWindowStageDestroy(): void {
    this.mainWindow?.off('avoidAreaChange', this.onCutoutChange);
    this.mainWindow = undefined;
  }
}
