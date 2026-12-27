import type { DeviceInfo, DiscoveredWirelessHdc, KnownDeviceRecord, LanPeerInfo } from "../api";

export interface FusedDeviceItem {
  udid: string;
  shortUdid: string;
  model: string;
  apiVersion: string;
  online: boolean;
  usbOnline: boolean;
  wirelessOnline: boolean;
  connectKey?: string;
  transport?: "usb" | "wireless";
  wirelessAddr?: string;
  transportSwitched: boolean;
  firstTransport?: string;
  lanPeer?: LanPeerInfo;
  bootstrapped: boolean;
  installedVersion?: string;
  hasUpgrade: boolean;
  lastSyncedAt?: number;
  known?: KnownDeviceRecord;
  dev?: DeviceInfo;
}

const PRE_RANK: Record<string, number> = {
  dev: 0, nightly: 0, snapshot: 0, canary: 0,
  alpha: 1, a: 1, beta: 2, b: 2, pre: 3, preview: 3, rc: 4,
};

type PreToken = { num: true; v: number } | { num: false; v: string };

function parseSemver(value?: string): { core: number[]; pre: PreToken[] } | undefined {
  const clean = value?.trim().replace(/^[vV]/, "").split("+")[0]?.trim();
  if (!clean) return;
  const dash = clean.indexOf("-");
  const main = dash >= 0 ? clean.slice(0, dash) : clean;
  const dashPre = dash >= 0 ? clean.slice(dash + 1) : "";
  if (!/^\d+(?:\.\d+)*(?:[a-zA-Z][a-zA-Z0-9.]*)?$/.test(main)) return;
  const core: number[] = [];
  let inlinePre = "";
  for (const seg of main.split(".")) {
    const m = /^(\d+)([a-zA-Z][a-zA-Z0-9]*)?$/.exec(seg);
    if (!m) return;
    const n = Number(m[1]);
    if (!Number.isSafeInteger(n)) return;
    core.push(n);
    if (m[2]) inlinePre = inlinePre ? `${inlinePre}.${m[2]}` : m[2];
  }
  const pre: PreToken[] = [];
  const rawPre = [inlinePre, dashPre].filter(Boolean).join(".");
  if (rawPre) {
    for (const part of rawPre.split(/[._-]/)) {
      if (!part) continue;
      for (const tok of part.match(/\d+|[a-zA-Z]+/g) || []) {
        if (/^\d+$/.test(tok)) {
          pre.push({ num: true, v: Number(tok) });
        } else {
          pre.push({ num: false, v: tok.toLowerCase() });
        }
      }
    }
  }
  return { core, pre };
}

export function isVersionUpgradeable(
  installed?: string,
  bundled?: string,
  installedCode?: number,
  bundledCode?: number
): boolean {
  if (
    typeof installedCode === "number" &&
    typeof bundledCode === "number" &&
    installedCode > 0 &&
    bundledCode > 0
  ) {
    return bundledCode > installedCode;
  }
  const current = parseSemver(installed);
  const target = parseSemver(bundled);
  if (!current || !target) return false;
  for (let i = 0; i < Math.max(current.core.length, target.core.length); i++) {
    const difference = (target.core[i] ?? 0) - (current.core[i] ?? 0);
    if (difference !== 0) return difference > 0;
  }
  if (current.pre.length === 0 && target.pre.length === 0) return false;
  if (target.pre.length === 0) return true;
  if (current.pre.length === 0) return false;
  for (let i = 0; i < Math.min(current.pre.length, target.pre.length); i++) {
    const a = target.pre[i];
    const b = current.pre[i];
    if (a.num && b.num) {
      if (a.v !== b.v) return a.v > b.v;
    } else if (a.num !== b.num) {
      return !a.num;
    } else if (!a.num && !b.num && a.v !== b.v) {
      const ra = PRE_RANK[a.v];
      const rb = PRE_RANK[b.v];
      if (ra !== undefined && rb !== undefined && ra !== rb) return ra > rb;
      return a.v > b.v;
    }
  }
  return target.pre.length > current.pre.length;
}

interface DeviceInventory {
  bundledMobile: { versionName?: string; versionCode?: number };
  devices: DeviceInfo[];
  knownDevices: KnownDeviceRecord[];
  lanStatus?: { peers: LanPeerInfo[] } | null;
  discoveredWireless?: DiscoveredWirelessHdc[];
}

function addrHost(addr?: string): string {
  if (!addr) return "";
  const idx = addr.lastIndexOf(":");
  return idx > 0 ? addr.slice(0, idx).trim() : addr.trim();
}

function matchDiscoveredWirelessAddr(
  discovered: DiscoveredWirelessHdc[] | undefined,
  peerIp?: string,
  knownWirelessAddr?: string
): string | undefined {
  if (!discovered?.length) return knownWirelessAddr;
  const knownIp = addrHost(knownWirelessAddr);
  const hit = discovered.find(
    (d) =>
      !d.alreadyConnected &&
      (d.addr === knownWirelessAddr ||
        (peerIp && d.ip === peerIp) ||
        (knownIp && d.ip === knownIp))
  );
  return hit ? hit.addr : knownWirelessAddr;
}

export function filterUnknownDiscoveredWireless(
  discovered: DiscoveredWirelessHdc[],
  fused: FusedDeviceItem[]
): DiscoveredWirelessHdc[] {
  const knownAddrs = new Set<string>();
  const knownIps = new Set<string>();
  for (const item of fused) {
    if (item.wirelessAddr) {
      knownAddrs.add(item.wirelessAddr);
      const h = addrHost(item.wirelessAddr);
      if (h) knownIps.add(h);
    }
    if (item.lanPeer?.ip) {
      knownIps.add(item.lanPeer.ip);
    }
  }
  return discovered.filter(
    (d) => !d.alreadyConnected && !knownAddrs.has(d.addr) && !knownIps.has(d.ip)
  );
}

export function buildFusedDevices(state: DeviceInventory): FusedDeviceItem[] {
  const bundledVer = state.bundledMobile.versionName;
  const bundledCode = state.bundledMobile.versionCode;
  const byKey = new Map<string, FusedDeviceItem>();
  const lanByKey = new Map<string, LanPeerInfo>();
  for (const peer of state.lanStatus?.peers || []) {
    lanByKey.set(peer.deviceUdid.toUpperCase(), peer);
  }
  const knownByKey = new Map<string, KnownDeviceRecord>();
  for (const k of state.knownDevices) {
    knownByKey.set(k.udid.toUpperCase(), k);
  }

  for (const dev of state.devices) {
    const key = dev.udid.toUpperCase();
    const known = knownByKey.get(key);
    const lanPeer = lanByKey.get(key);
    const usbOnline = dev.availableTransports.includes("usb") || dev.transport === "usb";
    const wirelessOnline = dev.availableTransports.includes("wireless") ||
      dev.transport === "wireless";
    const installedVersion = dev.arkdockVersion || lanPeer?.appVersion;
    const installedVersionCode = dev.arkdockVersionCode || lanPeer?.appVersionCode;
    byKey.set(key, {
      udid: dev.udid,
      shortUdid: dev.shortUdid,
      model: dev.model,
      apiVersion: dev.apiVersion,
      online: true,
      usbOnline,
      wirelessOnline,
      connectKey: dev.connectKey,
      transport: dev.transport,
      wirelessAddr: dev.wirelessAddr || known?.lastWirelessAddr,
      transportSwitched: dev.transportSwitched,
      firstTransport: dev.firstTransport,
      lanPeer,
      // 当设备通过 USB / Wi-Fi 调试在线时，以实时探测到的已装版本号为准（卸载后立即回退为未安装）
      bootstrapped: Boolean(installedVersion) || (!usbOnline && !wirelessOnline && dev.bootstrapped),
      installedVersion,
      hasUpgrade: isVersionUpgradeable(installedVersion, bundledVer, installedVersionCode, bundledCode),
      lastSyncedAt: dev.lastSyncedAt || known?.lastSyncedAt,
      known,
      dev,
    });
  }

  for (const peer of state.lanStatus?.peers || []) {
    const key = peer.deviceUdid.toUpperCase();
    if (byKey.has(key)) continue;
    const known = knownByKey.get(key);
    const installedVersion = peer.appVersion;
    byKey.set(key, {
      udid: peer.deviceUdid,
      shortUdid: peer.shortUdid,
      model: peer.model || known?.model || "HarmonyOS Device",
      apiVersion: known?.apiVersion || "HarmonyOS",
      online: true,
      usbOnline: false,
      wirelessOnline: false,
      wirelessAddr: matchDiscoveredWirelessAddr(state.discoveredWireless, peer.ip, known?.lastWirelessAddr),
      transportSwitched: false,
      lanPeer: peer,
      bootstrapped: true,
      installedVersion,
      hasUpgrade: isVersionUpgradeable(installedVersion, bundledVer, peer.appVersionCode, bundledCode),
      lastSyncedAt: known?.lastSyncedAt,
      known,
    });
  }

  for (const known of state.knownDevices) {
    const key = known.udid.toUpperCase();
    if (byKey.has(key)) continue;
    byKey.set(key, {
      udid: known.udid,
      shortUdid: known.shortUdid,
      model: known.model,
      apiVersion: known.apiVersion,
      online: false,
      usbOnline: false,
      wirelessOnline: false,
      wirelessAddr: matchDiscoveredWirelessAddr(state.discoveredWireless, undefined, known.lastWirelessAddr),
      transportSwitched: false,
      bootstrapped: known.bootstrapped,
      installedVersion: undefined,
      hasUpgrade: false,
      lastSyncedAt: known.lastSyncedAt,
      known,
    });
  }

  return Array.from(byKey.values());
}
