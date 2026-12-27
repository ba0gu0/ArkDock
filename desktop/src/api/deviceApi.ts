import { callBackend, isTauriRuntime } from "./client";
import type {
  BootstrapProgressEvent,
  BootstrapSyncResult,
  BundledMobileInfo,
  DeviceInfo,
  DiscoveredWirelessHdc,
  KnownDeviceRecord,
  LanPinPairConfirmResult,
  LanPinPairInitResult,
  LanQrBeaconEvent,
  LanSyncStatus,
  MobileHapSyncResult,
  QrPairTokenInfo,
} from "./types";

export async function detectDevices(forceRefresh = false): Promise<DeviceInfo[]> {
  try {
    return await callBackend<DeviceInfo[]>("detect_hdc_devices", { forceRefresh });
  } catch (error) {
    if (isTauriRuntime()) throw error;
    return [
      {
        udid: "454D55" + "0".repeat(58),
        shortUdid: "454D5500…0000",
        connectKey: "127.0.0.1:5555",
        transport: "wireless",
        availableTransports: ["wireless"],
        wirelessAddr: "127.0.0.1:5555",
        model: "HUAWEI Pura X View",
        apiVersion: "API 26",
        connected: true,
        hdcPath: "bundled-hdc",
        bootstrapped: false,
        transportSwitched: false,
      },
    ];
  }
}

export async function listKnownDevices(): Promise<KnownDeviceRecord[]> {
  try {
    return await callBackend<KnownDeviceRecord[]>("list_known_devices");
  } catch {
    return [];
  }
}

export async function removeKnownDevice(udid: string): Promise<KnownDeviceRecord[]> {
  try {
    return await callBackend<KnownDeviceRecord[]>("remove_known_device", { udid });
  } catch {
    return [];
  }
}

export async function connectWirelessDevice(addr: string): Promise<DeviceInfo[]> {
  return callBackend<DeviceInfo[]>("connect_wireless_device", { addr });
}

export async function disconnectWirelessDevice(addr: string): Promise<DeviceInfo[]> {
  return callBackend<DeviceInfo[]>("disconnect_wireless_device", { addr });
}

export async function discoverWirelessHdc(): Promise<DiscoveredWirelessHdc[]> {
  try {
    return await callBackend<DiscoveredWirelessHdc[]>("discover_wireless_hdc");
  } catch {
    return [];
  }
}

export interface BackgroundDiscoverResult {
  discovered: DiscoveredWirelessHdc[];
  reconnectedAddrs: string[];
}

export async function autoReconnectKnownWireless(): Promise<string[]> {
  try {
    return await callBackend<string[]>("auto_reconnect_known_wireless");
  } catch {
    return [];
  }
}

export async function backgroundDiscoverWireless(): Promise<BackgroundDiscoverResult> {
  try {
    return await callBackend<BackgroundDiscoverResult>("background_discover_wireless");
  } catch {
    return { discovered: [], reconnectedAddrs: [] };
  }
}

export async function exportArkSync(
  udid: string,
  pin6: string,
  connectKey?: string
): Promise<string> {
  try {
    return await callBackend<string>("export_arksync", { udid, connectKey, pin6 });
  } catch (err) {
    if (isTauriRuntime()) throw err;
    return `~/.arkdock/exports/arkdock_sync_${pin6}.arksync`;
  }
}

export async function importArkSync(
  filePath: string,
  pin6: string
): Promise<BootstrapSyncResult> {
  return await callBackend<BootstrapSyncResult>("import_arksync", { filePath, pin6 });
}

export async function startBootstrapSync(
  udid: string,
  syncCredentials: boolean,
  connectKey?: string,
  forceConfirm?: boolean,
  forceInstallApp?: boolean
): Promise<BootstrapSyncResult> {
  return await callBackend<BootstrapSyncResult>("start_bootstrap_sync", {
    udid,
    connectKey,
    syncCredentials,
    forceConfirm: forceConfirm ?? false,
    forceInstallApp: forceInstallApp ?? false,
  });
}

export async function getBundledMobileInfo(): Promise<BundledMobileInfo> {
  try {
    return await callBackend<BundledMobileInfo>("get_bundled_mobile_info");
  } catch {
    return { versionName: "2.0.0", source: "missing" };
  }
}

export async function syncLatestMobileHap(
  repoUrl?: string,
  force = false
): Promise<MobileHapSyncResult> {
  return await callBackend<MobileHapSyncResult>("sync_latest_mobile_hap", {
    repoUrl: repoUrl ?? null,
    force,
  });
}

export async function getLanSyncStatus(): Promise<LanSyncStatus> {
  try {
    return await callBackend<LanSyncStatus>("get_lan_sync_status");
  } catch {
    return { running: false, lanIp: "127.0.0.1", lanPort: 0, discoveryPort: 18995, peers: [] };
  }
}

export async function scanLanPeers(): Promise<LanSyncStatus> {
  return await callBackend<LanSyncStatus>("scan_lan_peers");
}

export async function syncViaLan(params: {
  peerIp: string;
  peerPort: number;
  deviceUdid: string;
  requireConfirm?: boolean;
}): Promise<BootstrapSyncResult> {
  return await callBackend<BootstrapSyncResult>("sync_via_lan", {
    peerIp: params.peerIp,
    peerPort: params.peerPort,
    deviceUdid: params.deviceUdid,
    requireConfirm: params.requireConfirm ?? false,
  });
}

export async function startLanPinPair(params: {
  peerIp: string;
  peerPort: number;
  deviceUdid: string;
}): Promise<LanPinPairInitResult> {
  return await callBackend<LanPinPairInitResult>("start_lan_pin_pair", {
    peerIp: params.peerIp,
    peerPort: params.peerPort,
    deviceUdid: params.deviceUdid,
  });
}

export async function confirmLanPinPair(params: {
  peerIp: string;
  peerPort: number;
  deviceUdid: string;
  model: string;
  sessionId: string;
  phonePubHex: string;
  saltHex: string;
  pin6: string;
}): Promise<LanPinPairConfirmResult> {
  return await callBackend<LanPinPairConfirmResult>("confirm_lan_pin_pair", {
    peerIp: params.peerIp,
    peerPort: params.peerPort,
    deviceUdid: params.deviceUdid,
    model: params.model,
    sessionId: params.sessionId,
    phonePubHex: params.phonePubHex,
    saltHex: params.saltHex,
    pin6: params.pin6,
  });
}

export async function createLanQrToken(): Promise<QrPairTokenInfo> {
  return await callBackend<QrPairTokenInfo>("create_lan_qr_token");
}

export async function onBootstrapProgress(
  handler: (ev: BootstrapProgressEvent) => void
): Promise<() => void> {
  if (!isTauriRuntime()) {
    return () => {};
  }
  try {
    const { listen } = await import("@tauri-apps/api/event");
    return await listen<BootstrapProgressEvent>("bootstrap-progress", (event) => {
      if (event.payload) handler(event.payload);
    });
  } catch (err) {
    console.warn("订阅 bootstrap-progress 事件失败:", err);
    return () => {};
  }
}

export async function onLanQrBeacon(
  handler: (ev: LanQrBeaconEvent) => void
): Promise<() => void> {
  if (!isTauriRuntime()) {
    return () => {};
  }
  try {
    const { listen } = await import("@tauri-apps/api/event");
    return await listen<LanQrBeaconEvent>("lan-qr-beacon", (event) => {
      if (event.payload) handler(event.payload);
    });
  } catch (err) {
    console.warn("订阅 lan-qr-beacon 事件失败:", err);
    return () => {};
  }
}
