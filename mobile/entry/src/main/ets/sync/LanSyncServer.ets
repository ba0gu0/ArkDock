import { socket } from '@kit.NetworkKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { bundleManager } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DesktopPeerInfo } from './SyncClient';
import { LanHttpReply, LanPairHandler } from './LanPairHandler';

const LAN_DISCOVERY_PORT = 18995;
const LAN_SYNC_TCP_PORT = 18997;
const LOG_DOMAIN = 0x0A3D;
const LOG_TAG = 'ArkDockLanSync';

export class LanSyncServer {
  private static started: boolean = false;
  private static udp: socket.UDPSocket | null = null;
  private static tcpServer: socket.TCPSocketServer | null = null;
  private static discoveredDesktops: Map<string, DesktopPeerInfo> = new Map<string, DesktopPeerInfo>();
  private static onDesktopFoundCb: ((peers: Array<DesktopPeerInfo>) => void) | null = null;

  static start(
    onEnvelope: (jsonText: string) => void,
    onDesktopFound?: (peers: Array<DesktopPeerInfo>) => void
  ): void {
    if (onDesktopFound) {
      LanSyncServer.onDesktopFoundCb = onDesktopFound;
    }
    if (LanSyncServer.started) {
      return;
    }
    LanSyncServer.started = true;
    LanSyncServer.startUdpDiscovery();
    LanSyncServer.startTcpSyncReceiver(onEnvelope);
  }

  static cancelActivePinPair(): void {
    LanPairHandler.cancelActivePinPair();
  }

  static setDesktopFoundListener(cb: (peers: Array<DesktopPeerInfo>) => void): void {
    LanSyncServer.onDesktopFoundCb = cb;
    cb(LanSyncServer.listDiscoveredDesktops());
  }

  static listDiscoveredDesktops(): Array<DesktopPeerInfo> {
    const out: Array<DesktopPeerInfo> = [];
    const now = Date.now();
    LanSyncServer.discoveredDesktops.forEach((peer: DesktopPeerInfo, key: string) => {
      if (now - peer.lastSeenAt <= 45000) {
        out.push(peer);
      } else {
        LanSyncServer.discoveredDesktops.delete(key);
      }
    });
    return out;
  }

  static upsertDesktopPeer(peer: DesktopPeerInfo): Array<DesktopPeerInfo> {
    if (!peer.lanIp || peer.lanPort <= 0) {
      return LanSyncServer.listDiscoveredDesktops();
    }
    const key = `${peer.lanIp}:${peer.lanPort}`;
    LanSyncServer.discoveredDesktops.set(key, {
      lanIp: peer.lanIp,
      lanIps: peer.lanIps && peer.lanIps.length > 0 ? peer.lanIps : [peer.lanIp],
      lanPort: peer.lanPort,
      service: peer.service || 'ArkDock 电脑端',
      schemaVersion: peer.schemaVersion || 3,
      lastSeenAt: Date.now()
    });
    const list = LanSyncServer.listDiscoveredDesktops();
    AppStorage.setOrCreate('discoveredDesktopPeersJson', JSON.stringify(list));
    return list;
  }

  static replaceLanDesktopPeer(peer: DesktopPeerInfo): Array<DesktopPeerInfo> {
    if (peer.lanIp && peer.lanIp !== '127.0.0.1') {
      const staleKeys: Array<string> = [];
      LanSyncServer.discoveredDesktops.forEach((existing: DesktopPeerInfo, k: string) => {
        if (existing.lanIp !== '127.0.0.1' && existing.lanIp !== peer.lanIp) {
          staleKeys.push(k);
        }
      });
      for (let i = 0; i < staleKeys.length; i++) {
        LanSyncServer.discoveredDesktops.delete(staleKeys[i]);
      }
    }
    return LanSyncServer.upsertDesktopPeer(peer);
  }

  static removeDesktopPeer(ip: string, port: number): Array<DesktopPeerInfo> {
    LanSyncServer.discoveredDesktops.delete(`${ip}:${port}`);
    const list = LanSyncServer.listDiscoveredDesktops();
    AppStorage.setOrCreate('discoveredDesktopPeersJson', JSON.stringify(list));
    return list;
  }

  static broadcastDiscoverPc(): boolean {
    if (!LanSyncServer.udp) {
      return false;
    }
    const probe = JSON.stringify({
      type: 'arkdock_discover_pc',
      deviceUdid: LanSyncServer.getDeviceIdHint(),
      model: LanSyncServer.getDeviceModel(),
      appVersion: LanSyncServer.getAppVersionName(),
      port: LAN_SYNC_TCP_PORT,
      schemaVersion: 3
    });
    LanSyncServer.udp.send({
      data: probe,
      address: {
        address: '255.255.255.255',
        port: LAN_DISCOVERY_PORT,
        family: 1
      }
    }).catch((err: Object) => {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'broadcastDiscoverPc failed: %{public}s', JSON.stringify(err));
    });
    return true;
  }

  private static getDeviceModel(): string {
    try {
      return deviceInfo.marketName || deviceInfo.productModel || 'HarmonyOS Device';
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'read deviceModel failed: %{public}s', String(err));
      return 'HarmonyOS Device';
    }
  }

  private static getAppVersionName(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName || '2.0.0';
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'read appVersion failed: %{public}s', String(err));
      return '2.0.0';
    }
  }

  private static getDeviceIdHint(): string {
    const full = AppStorage.get<string>('fullDeviceUdid');
    if (full && full.length > 0) {
      return full;
    }
    const stored = AppStorage.get<string>('boundDeviceUdid');
    if (stored && stored.length > 0) {
      return stored;
    }
    try {
      return deviceInfo.ODID || deviceInfo.displayVersion || 'ohos_device';
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'read ODID failed: %{public}s', String(err));
      return 'ohos_device';
    }
  }

  private static extractLanIps(msg: Record<string, Object>, fallbackIp: string): Array<string> {
    const ips: Array<string> = [];
    if (Array.isArray(msg['lanIps'])) {
      const raw = msg['lanIps'] as Array<Object>;
      for (let i = 0; i < raw.length; i++) {
        const s = String(raw[i] ?? '').trim();
        if (s.length > 0 && !ips.includes(s)) {
          ips.push(s);
        }
      }
    }
    if (fallbackIp && !ips.includes(fallbackIp)) {
      ips.unshift(fallbackIp);
    }
    return ips;
  }

  private static recordDesktopPeer(
    ip: string,
    port: number,
    service: string,
    schemaVersion: number,
    lanIps?: Array<string>
  ): void {
    if (!ip || port <= 0) {
      return;
    }
    const key = `${ip}:${port}`;
    LanSyncServer.discoveredDesktops.set(key, {
      lanIp: ip,
      lanIps: lanIps && lanIps.length > 0 ? lanIps : [ip],
      lanPort: port,
      service: service || '_arkdock._tcp',
      schemaVersion: schemaVersion || 3,
      lastSeenAt: Date.now()
    });
    const list = LanSyncServer.listDiscoveredDesktops();
    AppStorage.setOrCreate('discoveredDesktopPeersJson', JSON.stringify(list));
    if (LanSyncServer.onDesktopFoundCb) {
      LanSyncServer.onDesktopFoundCb(list);
    }
  }

  private static startUdpDiscovery(): void {
    try {
      const udp = socket.constructUDPSocketInstance();
      LanSyncServer.udp = udp;
      const decoder = util.TextDecoder.create('utf-8');
      udp.on('message', (value: socket.SocketMessageInfo) => {
        try {
          const text = decoder.decodeToString(new Uint8Array(value.message));
          const msg = JSON.parse(text) as Record<string, Object>;
          const kind = msg['type'] ? String(msg['type']) : '';
          if (kind === 'arkdock_discover_phone') {
            const pcIp = value.remoteInfo.address || (msg['lanIp'] ? String(msg['lanIp']) : '');
            const pcPort = msg['port'] ? Number(msg['port']) : 18996;
            const pcIps = LanSyncServer.extractLanIps(msg, pcIp);
            LanSyncServer.recordDesktopPeer(pcIp, pcPort, '_arkdock._tcp', 3, pcIps);
            const reply = JSON.stringify({
              type: 'arkdock_phone_announce',
              deviceUdid: LanSyncServer.getDeviceIdHint(),
              model: LanSyncServer.getDeviceModel(),
              appVersion: LanSyncServer.getAppVersionName(),
              port: LAN_SYNC_TCP_PORT
            });
            udp.send({
              data: reply,
              address: {
                address: value.remoteInfo.address,
                port: value.remoteInfo.port,
                family: 1
              }
            }).catch((err: Object) => {
              hilog.warn(LOG_DOMAIN, LOG_TAG, 'udp.send reply failed: %{public}s', JSON.stringify(err));
            });
          } else if (kind === 'arkdock_pc_announce') {
            const pcIp = value.remoteInfo.address || (msg['lanIp'] ? String(msg['lanIp']) : '');
            const pcPort = msg['port'] ? Number(msg['port']) : 18996;
            const svc = msg['service'] ? String(msg['service']) : '_arkdock._tcp';
            const ver = msg['schemaVersion'] ? Number(msg['schemaVersion']) : 3;
            const pcIps = LanSyncServer.extractLanIps(msg, pcIp);
            LanSyncServer.recordDesktopPeer(pcIp, pcPort, svc, ver, pcIps);
          }
        } catch (err) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'udp message parse error: %{public}s', JSON.stringify(err));
        }
      });
      udp.on('error', (err: Object) => {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'udp error: %{public}s', JSON.stringify(err));
      });
      udp.bind({ address: '0.0.0.0', port: LAN_DISCOVERY_PORT, family: 1 }).then(() => {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'UDP discovery bound on port %{public}d', LAN_DISCOVERY_PORT);
        udp.setExtraOptions({ broadcast: true }).then(() => {
          LanSyncServer.broadcastDiscoverPc();
        }).catch((err: Object) => {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'udp broadcast option failed: %{public}s', JSON.stringify(err));
        });
      }).catch((err: Object) => {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'UDP bind failed: %{public}s', JSON.stringify(err));
      });
    } catch (err) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'startUdpDiscovery exception: %{public}s', JSON.stringify(err));
    }
  }

  private static concatBytes(chunks: Array<Uint8Array>, totalLen: number): Uint8Array {
    const out = new Uint8Array(totalLen);
    let offset = 0;
    for (let i = 0; i < chunks.length; i++) {
      out.set(chunks[i], offset);
      offset += chunks[i].length;
    }
    return out;
  }

  private static findHeaderEnd(buf: Uint8Array): number {
    for (let i = 0; i <= buf.length - 4; i++) {
      if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
        return i;
      }
    }
    return -1;
  }

  private static parseContentLength(headerText: string): number {
    const lines = headerText.split('\r\n');
    for (let i = 0; i < lines.length; i++) {
      const idx = lines[i].indexOf(':');
      if (idx > 0) {
        const k = lines[i].slice(0, idx).trim().toLowerCase();
        if (k === 'content-length') {
          const n = Number(lines[i].slice(idx + 1).trim());
          return Number.isFinite(n) && n >= 0 ? n : -1;
        }
      }
    }
    return -1;
  }

  private static sendHttpAndClose(client: socket.TCPSocketConnection, statusLine: string, body: string): void {
    const bodyBytesLen = new util.TextEncoder().encodeInto(body).length;
    const resp = `HTTP/1.1 ${statusLine}\r\nContent-Type: application/json\r\nContent-Length: ${bodyBytesLen}\r\nConnection: close\r\n\r\n${body}`;
    client.send({ data: resp }).catch((err: Object) => {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'tcp resp send failed: %{public}s', JSON.stringify(err));
    }).finally(() => {
      client.close().catch((err: Object) => {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'tcp close failed: %{public}s', JSON.stringify(err));
      });
    });
  }

  private static async dispatchHttpRequest(
    client: socket.TCPSocketConnection,
    firstLine: string,
    body: string,
    onEnvelope: (jsonText: string) => void
  ): Promise<void> {
    let reply: LanHttpReply;
    if (firstLine.startsWith('POST /api/pair/init')) {
      reply = await LanPairHandler.handlePairInit();
    } else if (firstLine.startsWith('POST /api/pair/confirm')) {
      reply = await LanPairHandler.handlePairConfirm(body);
    } else if (firstLine.startsWith('POST /api/handshake')) {
      reply = await LanPairHandler.handleHandshake(body);
    } else if (firstLine.startsWith('POST /api/sync')) {
      reply = await LanPairHandler.handleEncryptedSync(body);
    } else {
      reply = { statusLine: '404 Not Found', body: '{"ok":false}' };
    }
    LanSyncServer.sendHttpAndClose(client, reply.statusLine, reply.body);
    if (reply.decryptedEnvelope) {
      onEnvelope(reply.decryptedEnvelope);
    }
  }

  private static startTcpSyncReceiver(onEnvelope: (jsonText: string) => void): void {
    try {
      const server = socket.constructTCPSocketServerInstance();
      LanSyncServer.tcpServer = server;
      const decoder = util.TextDecoder.create('utf-8');
      server.on('connect', (client: socket.TCPSocketConnection) => {
        const chunks: Array<Uint8Array> = [];
        let totalLen = 0;
        let handled = false;
        client.on('message', (value: socket.SocketMessageInfo) => {
          if (handled) {
            return;
          }
          const part = new Uint8Array(value.message);
          chunks.push(part);
          totalLen += part.length;
          const full = LanSyncServer.concatBytes(chunks, totalLen);
          const sepIdx = LanSyncServer.findHeaderEnd(full);
          if (sepIdx < 0) {
            return;
          }
          const headerText = decoder.decodeToString(full.slice(0, sepIdx));
          const firstLine = headerText.split('\r\n')[0] || '';
          const contentLen = LanSyncServer.parseContentLength(headerText);
          const bodyStart = sepIdx + 4;
          const bodyLen = full.length - bodyStart;
          if (contentLen >= 0 && bodyLen < contentLen) {
            return;
          }
          const bodyBytes = contentLen >= 0 ? full.slice(bodyStart, bodyStart + contentLen) : full.slice(bodyStart);
          const body = decoder.decodeToString(bodyBytes).trim();
          if (contentLen < 0 && (!body.startsWith('{') || !body.endsWith('}'))) {
            return;
          }
          handled = true;
          void LanSyncServer.dispatchHttpRequest(client, firstLine, body, onEnvelope);
        });
      });
      server.on('error', (err: Object) => {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'TCP server error: %{public}s', JSON.stringify(err));
      });
      server.listen({ address: '0.0.0.0', port: LAN_SYNC_TCP_PORT, family: 1 }).then(() => {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'TCP sync receiver listening on port %{public}d', LAN_SYNC_TCP_PORT);
      }).catch((err: Object) => {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'TCP listen failed: %{public}s', JSON.stringify(err));
      });
    } catch (err) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'startTcpSyncReceiver exception: %{public}s', JSON.stringify(err));
    }
  }
}
