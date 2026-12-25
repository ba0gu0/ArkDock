import {
  saveAppPreferences,
  type AgcCertItem,
  type AgcDeviceItem,
  type BundledMobileInfo,
  type CacheStats,
  type DatabaseInfo,
  type DevecoScanResult,
  type DeviceInfo,
  type DiscoveredWirelessHdc,
  type HapInspectMeta,
  type HdcToolchainInfo,
  type InstallProgressEvent,
  type KnownDeviceRecord,
  type LanSyncStatus,
  type QrPairTokenInfo,
  type LocalSessionSummary,
  type LocalSignHistoryView,
  type ManagedAppRecord,
  type RepoReadmeResult,
  type RepoSubscription,
  type SourceAppItem,
} from "./api";
import { resolveTheme, type LocalePref, type ThemePref } from "./i18n";
import { genPin6 } from "./utils/format";

export type TabId = "bootstrap" | "store" | "localsign" | "renew" | "account" | "settings";
export type ModalId =
  | null
  | "conflict"
  | "repo"
  | "upgrade"
  | "signOut"
  | "deleteCert"
  | "installArkDock"
  | "confirmAction";

export interface ConfirmActionSpec {
  title: string;
  message: string;
  confirmLabel: string;
  danger?: boolean;
  onConfirm: () => Promise<void> | void;
}

export interface PendingInstallSpec {
  bundleName: string;
  displayName: string;
  sourceType: string;
  versionName?: string;
  sizeMb?: number;
  localHapPath?: string;
  remoteHapUrl?: string;
  keepOriginalBundle: boolean;
  targetUdid?: string;
  preferLanPush?: boolean;
  forceFreshDownload?: boolean;
}

export function loadPref<T extends string>(key: string, allowed: readonly T[], fallback: T): T {
  try {
    const v = window.localStorage.getItem(key) as T | null;
    if (v && allowed.includes(v)) return v;
  } catch (err) {
    console.warn(`读取本地偏好 ${key} 失败:`, err);
  }
  return fallback;
}

export function savePref(key: string, value: string): void {
  try {
    window.localStorage.setItem(key, value);
  } catch (err) {
    console.warn(`保存本地偏好 ${key} 失败:`, err);
  }
}

export function applyThemePref(pref: ThemePref): void {
  const resolved = resolveTheme(pref);
  document.documentElement.dataset.theme = resolved;
}

export const state = {
  tab: "bootstrap" as TabId,
  openDropdown: null as string | null,
  themePref: loadPref<ThemePref>("arkdock_theme", ["system", "light", "dark"], "system"),
  localePref: loadPref<LocalePref>("arkdock_locale", ["system", "zh", "en"], "system"),
  dualTransportPref: loadPref<"usb" | "wireless">("arkdock_dual_pref", ["usb", "wireless"], "usb"),
  autoReconnectWireless: loadPref<"on" | "off">("arkdock_auto_reconnect", ["on", "off"], "on") === "on",
  useInstallCache: loadPref<"on" | "off">("arkdock_use_cache", ["on", "off"], "on") === "on",
  cacheStats: null as CacheStats | null,
  busyClearCache: false,
  lanStatus: null as LanSyncStatus | null,
  busyLanScan: false,
  lanPinPair: null as {
    peerIp: string;
    peerPort: number;
    deviceUdid: string;
    model: string;
    sessionId: string;
    phonePubHex: string;
    saltHex: string;
    expiresAt: number;
    pinInput: string;
    busy: boolean;
  } | null,
  syncPhase: "idle" as "idle" | "running" | "waiting_confirm" | "waiting_ack" | "done" | "error",
  syncPhaseMsg: "",
  loggedIn: false,
  userName: "未登录",
  avatarUrl: "",
  userId: "",
  teamId: "",
  realName: false,
  devices: [] as DeviceInfo[],
  knownDevices: [] as KnownDeviceRecord[],
  selectedUdid: "",
  wirelessInput: "",
  busyWireless: false,
  apps: [] as SourceAppItem[],
  repos: [] as RepoSubscription[],
  managed: [] as ManagedAppRecord[],
  compatFilter: "all",
  storeCategoryFilter: "all",
  storeQuickFilter: "all" as "all" | "ready" | "installed" | "updatable",
  storeRepoFilter: "all",
  renewFilter: "all" as "all" | "due" | "auto_off",
  showRepoSchemaExample: false,
  searchKw: "",
  drawerAppId: null as string | null,
  readmeModalAppId: null as string | null,
  readmeCache: {} as Record<string, { loading?: boolean; error?: string; data?: RepoReadmeResult }>,
  bootstrapLogs: ["[就绪] 支持有线 USB 与无线调试 (hdc tconn)，按硬件 UDID 自动识别同一物理设备"],
  busyBootstrap: false,
  busyRenew: false,
  busySingleRenew: "",
  busyRemoveManaged: "",
  busyRefresh: false,
  busyExport: false,
  busyInspect: false,
  busyInstall: false,
  busyLaunch: false,
  busyCheckUpdates: false,
  busyRepoAdd: false,
  busyRepoSync: false,
  busyRepoSyncUrl: "",
  repoSyncMessage: "",
  repoSyncHasError: false,
  repoSyncErrors: {} as Record<string, string>,
  repoError: "",
  repoNameDraft: "",
  repoUrlDraft: "",
  installTask: null as InstallProgressEvent | null,
  pendingInstall: null as PendingInstallSpec | null,
  deviceSelectSeq: 0,
  pin6: genPin6(),
  lastExportPath: "",
  importPin6: "",
  busyImportArksync: false,
  pendingConfirm: null as ConfirmActionSpec | null,
  showQrModal: false,
  qrPairToken: null as QrPairTokenInfo | null,
  busyQrToken: false,
  showManualWireless: false,
  deviceFilter: "all" as "all" | "online" | "upgrade",
  bundledMobile: { versionName: "2.0.0" } as BundledMobileInfo,
  installArkDockTarget: null as { udid: string; connectKey: string; model: string; syncCreds: boolean } | null,
  busyRedetectHdc: false,
  localHapPath: "",
  localInspected: null as HapInspectMeta | null,
  localKeepOriginalBundle: true,
  localCustomBundle: "dev.arkdock.apq",
  localSignHistory: [] as LocalSignHistoryView[],
  localHistoryFilter: "all" as "all" | "installed" | "not_installed",
  busyLocalHistory: false,
  dragHoverHap: false,
  hdcToolchain: null as HdcToolchainInfo | null,
  dbInfo: null as DatabaseInfo | null,
  certs: [] as AgcCertItem[],
  debugCertCount: 0,
  maxDebugCerts: 3,
  agcDevices: [] as AgcDeviceItem[],
  discoveredWireless: [] as DiscoveredWirelessHdc[],
  oauthCountry: "CN",
  hasP12: false,
  busyOAuth: false,
  busyCerts: false,
  busyPairP12: false,
  busyWirelessDiscover: false,
  busyScanDebugApps: false,
  devecoScan: null as DevecoScanResult | null,
  selectedDevecoCertIndices: [] as number[],
  busyDevecoScan: false,
  busyDevecoImport: "",
  activeModal: null as ModalId,
  conflictBundle: "",
  conflictReason: "",
  conflictProvisionType: "",
  conflictDistributionType: "",
  conflictSameAccount: false,
  pendingDeleteCert: null as AgcCertItem | null,
  certSha256: "",
  certValidDays: 0,
  taskActive: false,
  taskTitle: "",
  taskSub: "",
  taskPct: 0,
  taskState: "idle" as "idle" | "running" | "done" | "error",
};

let renderCallback: (() => void) | null = null;
let overlayRenderCallback: (() => void) | null = null;

export function registerRenderer(fn: () => void): void {
  renderCallback = fn;
}

export function registerOverlayRenderer(fn: () => void): void {
  overlayRenderCallback = fn;
}

export function requestRender(): void {
  if (renderCallback) {
    renderCallback();
  }
}

export function requestOverlayRender(): void {
  if (overlayRenderCallback) {
    overlayRenderCallback();
  } else if (renderCallback) {
    renderCallback();
  }
}

export function getActiveDevice(): DeviceInfo | undefined {
  if (!state.devices.length) return undefined;
  return state.devices.find((d) => d.udid === state.selectedUdid) || state.devices[0];
}

export function applySessionSummary(session: LocalSessionSummary): void {
  state.loggedIn = session.loggedIn;
  state.userId = session.userId || "";
  state.teamId = session.teamId || "";
  state.userName = session.userName || session.userId || "未登录";
  state.avatarUrl = session.loggedIn ? (session.avatarUrl || "") : "";
  state.realName = session.realName;
  state.hasP12 = session.hasP12;
  state.certSha256 = session.certSha256 || "";
  state.certValidDays = session.certValidDays || 0;
  if (session.countryCode) {
    state.oauthCountry = session.countryCode;
  }
}

export function isModalBusy(): boolean {
  return (
    state.busyRepoAdd ||
    state.busyRepoSync ||
    state.busyPairP12 ||
    state.busyCerts ||
    state.busyOAuth
  );
}

export function openConfirmModal(spec: ConfirmActionSpec): void {
  state.pendingConfirm = spec;
  state.activeModal = "confirmAction";
  requestRender();
}

export function persistPreferences(): void {
  void saveAppPreferences({
    dualTransportPref: state.dualTransportPref === "wireless" ? "wireless_first" : "usb_first",
    autoReconnectWireless: state.autoReconnectWireless,
    localKeepOriginalBundle: state.localKeepOriginalBundle,
    useInstallCache: state.useInstallCache,
  }).catch((err: unknown) => {
    console.warn("持久化应用偏好设置失败:", err);
  });
}
