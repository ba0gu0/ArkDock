import type { DeviceInfo, KnownDeviceRecord, LanPeerInfo } from "../api";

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

function releaseParts(value?: string): number[] | undefined {
  const version = value?.trim().replace(/^v/i, "").split("+")[0];
  if (!version || !/^\d+(?:\.\d+)*$/.test(version)) return;
  const parts = version.split(".").map(Number);
  return parts.every(Number.isSafeInteger) ? parts : undefined;
}

export function isVersionUpgradeable(installed?: string, bundled?: string): boolean {
  const current = releaseParts(installed);
  const target = releaseParts(bundled);
  if (!current || !target) return false;
  for (let i = 0; i < Math.max(current.length, target.length); i++) {
    const difference = (target[i] ?? 0) - (current[i] ?? 0);
    if (difference !== 0) return difference > 0;
  }
  return false;
}

interface DeviceInventory {
  bundledMobile: { versionName?: string };
  devices: DeviceInfo[];
  knownDevices: KnownDeviceRecord[];
  lanStatus?: { peers: LanPeerInfo[] } | null;
}

export function buildFusedDevices(state: DeviceInventory): FusedDeviceItem[] {
  const bundledVer = state.bundledMobile.versionName;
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
      hasUpgrade: isVersionUpgradeable(installedVersion, bundledVer),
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
      wirelessAddr: known?.lastWirelessAddr,
      transportSwitched: false,
      lanPeer: peer,
      bootstrapped: true,
      installedVersion,
      hasUpgrade: isVersionUpgradeable(installedVersion, bundledVer),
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
      wirelessAddr: known.lastWirelessAddr,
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
