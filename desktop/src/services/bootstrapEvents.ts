import { resolveLocale, t } from "../i18n";
import {
  autoReconnectKnownWireless,
  backgroundDiscoverWireless,
  detectDevices,
  getAppPreferences,
  getBundledMobileInfo,
  getCacheStats,
  getDatabaseInfo,
  getHdcToolchainInfo,
  getLanSyncStatus,
  getLocalSession,
  listKnownDevices,
  listLocalSignHistory,
  listManagedApps,
  listRepos,
  loadDefaultSource,
  onBootstrapProgress,
  onFileDrop,
  onInstallProgress,
  onLanQrBeacon,
  onOpenHapFile,
  refreshAccountProfile,
  scanLanPeers,
  takePendingOpenHap,
} from "../api";
import { applySessionSummary, applyThemePref, isModalBusy, requestOverlayRender, requestRender, state } from "../state";
import { setTaskStatus, showToast } from "../ui/widgets";
import { checkForDesktopUpdate } from "./appUpdater";
import { loadAgcCloudData, runInspectLocalHap, syncCurrentDeviceAppsAndRefresh } from "./installFlow";
import { initiateLanPinPair } from "./wirelessActions";

export function registerGlobalListeners(): void {
  window.addEventListener("keydown", (e) => {
    if (e.key !== "Escape") return;
    if (state.openDropdown) {
      state.openDropdown = null;
      requestRender();
      return;
    }
    if (state.showQrModal) {
      state.showQrModal = false;
      requestRender();
      return;
    }
    if (state.lanPinPair && !state.lanPinPair.busy) {
      state.lanPinPair = null;
      requestOverlayRender();
      return;
    }
    if (state.installTask && state.installTask.status !== "running") {
      state.installTask = null;
      requestOverlayRender();
      return;
    }
    if (state.activeModal !== null || state.drawerAppId !== null) {
      if (state.activeModal !== null && isModalBusy()) {
        showToast("当前操作正在执行，请稍候完成");
        return;
      }
      state.activeModal = null;
      state.pendingConfirm = null;
      state.drawerAppId = null;
      requestOverlayRender();
    }
  });

  if (typeof window !== "undefined" && window.matchMedia) {
    window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
      if (state.themePref === "system") {
        applyThemePref("system");
        requestRender();
      }
    });
  }

  document.addEventListener("click", (e) => {
    if (!state.openDropdown) return;
    const target = e.target as HTMLElement | null;
    if (target?.closest("[data-cselect-root]")) return;
    state.openDropdown = null;
    requestRender();
  });
}

let pendingExternalHapPath: string | null = null;

async function openExternalHapInLocalSign(hapPath: string): Promise<void> {
  const trimmed = hapPath.trim();
  if (!trimmed) return;
  if (state.busyInspect) {
    pendingExternalHapPath = trimmed;
    return;
  }
  state.tab = "localsign";
  state.drawerAppId = null;
  state.readmeModalAppId = null;
  state.openDropdown = null;
  await runInspectLocalHap(trimmed);
  if (pendingExternalHapPath && pendingExternalHapPath !== trimmed) {
    const next = pendingExternalHapPath;
    pendingExternalHapPath = null;
    await openExternalHapInLocalSign(next);
  }
}

export function subscribeBackendEvents(): void {
  void onBootstrapProgress((ev) => {
    const prevPhase = state.syncPhase;
    if (ev.phase) state.syncPhase = ev.phase;
    state.syncPhaseMsg = ev.log;
    setTaskStatus(ev.title, ev.log.slice(0, 34), ev.pct, ev.phase === "done");
    if (!state.bootstrapLogs.includes(ev.log)) {
      state.bootstrapLogs = [...state.bootstrapLogs, ev.log];
    }
    if (ev.phase && ev.phase !== prevPhase) {
      requestRender();
    } else {
      const consoleBox = document.getElementById("consoleBox");
      if (consoleBox) {
        const line = document.createElement("div");
        line.className = "console-line";
        line.innerHTML = `<span class="console-prompt">›</span><span></span>`;
        const span = line.querySelectorAll("span")[1];
        if (span) span.textContent = ev.log;
        consoleBox.appendChild(line);
        consoleBox.scrollTop = consoleBox.scrollHeight;
      }
    }
  });

  void onInstallProgress((ev) => {
    state.installTask = ev;
    setTaskStatus(
      ev.status === "done" ? "安装完成" : ev.status === "error" ? "安装失败" : ev.stageLabel,
      `${ev.displayName} (${ev.stageIndex}/${ev.totalStages})`,
      ev.pct,
      ev.status === "done"
    );
    requestOverlayRender();
  });

  void onFileDrop((ev) => {
    if (ev.type === "enter" || ev.type === "over") {
      if (!state.dragHoverHap && state.tab === "localsign") {
        state.dragHoverHap = true;
        requestRender();
      }
      return;
    }
    if (ev.type === "leave") {
      if (state.dragHoverHap) {
        state.dragHoverHap = false;
        requestRender();
      }
      return;
    }
    state.dragHoverHap = false;
    const hapFile = ev.paths.find((p) => p.toLowerCase().endsWith(".hap"));
    if (hapFile) {
      void openExternalHapInLocalSign(hapFile);
    } else if (ev.paths.length > 0 && state.tab === "localsign") {
      showToast("请拖入 .hap 格式的鸿蒙安装包");
      requestRender();
    }
  });

  void onOpenHapFile((hapPath) => {
    void openExternalHapInLocalSign(hapPath);
  }).then(async () => {
    const pending = await takePendingOpenHap();
    if (pending) {
      await openExternalHapInLocalSign(pending);
    }
  });

  void onLanQrBeacon((ev) => {
    state.showQrModal = false;
    void Promise.allSettled([getLanSyncStatus(), listKnownDevices()]).then(([lanRes, knownRes]) => {
      if (lanRes.status === "fulfilled") state.lanStatus = lanRes.value;
      if (knownRes.status === "fulfilled") state.knownDevices = knownRes.value;
      requestRender();
    });
    if (ev.alreadyPaired) {
      const msg = `已识别已配对设备 ${ev.model}（${ev.ip}），局域网已直接重连（无需重新配对）`;
      if (!state.bootstrapLogs.includes(`[扫码重连] ${msg}`)) {
        state.bootstrapLogs = [...state.bootstrapLogs, `[扫码重连] ${msg}`];
      }
      setTaskStatus("已自动重连已配对设备", `${ev.model} · ${ev.ip}`, 100, true);
      showToast(msg);
      requestRender();
      return;
    }
    const logLine = `[扫码连接] 发现未配对设备 ${ev.model}（${ev.ip}:${ev.port}），自动发起 6 位配对码验证`;
    if (!state.bootstrapLogs.includes(logLine)) {
      state.bootstrapLogs = [...state.bootstrapLogs, logLine];
    }
    requestRender();
    if (ev.deviceUdid) {
      void initiateLanPinPair({
        peerIp: ev.ip || "lan",
        peerPort: ev.port || 18996,
        deviceUdid: ev.deviceUdid,
        model: ev.model,
        autoFromQr: true,
      });
    }
  });
}

export async function runStartupBootstrap(): Promise<void> {
  registerGlobalListeners();
  applyThemePref(state.themePref);
  state.busyRefresh = true;
  requestRender();
  subscribeBackendEvents();

  void Promise.allSettled([
    listKnownDevices(),
    loadDefaultSource(),
    listRepos(),
    getLocalSession(),
    getCacheStats(),
    getLanSyncStatus(),
    getAppPreferences(),
    getHdcToolchainInfo(),
    getDatabaseInfo(),
    getBundledMobileInfo(),
  ]).then(([knownRes, appRes, repoRes, sesRes, cacheRes, lanRes, prefRes, hdcRes, dbRes, mobRes]) => {
    if (knownRes.status === "fulfilled") state.knownDevices = knownRes.value;
    if (appRes.status === "fulfilled") state.apps = appRes.value;
    if (repoRes.status === "fulfilled") state.repos = repoRes.value;
    if (cacheRes.status === "fulfilled") state.cacheStats = cacheRes.value;
    if (lanRes.status === "fulfilled") state.lanStatus = lanRes.value;
    if (hdcRes.status === "fulfilled") state.hdcToolchain = hdcRes.value;
    if (dbRes.status === "fulfilled") state.dbInfo = dbRes.value;
    if (mobRes.status === "fulfilled") state.bundledMobile = mobRes.value;
    if (prefRes.status === "fulfilled" && prefRes.value) {
      const p = prefRes.value;
      state.dualTransportPref = p.dualTransportPref === "wireless_first" ? "wireless" : "usb";
      state.autoReconnectWireless = p.autoReconnectWireless;
      state.localKeepOriginalBundle = p.localKeepOriginalBundle;
      state.useInstallCache = p.useInstallCache;
    }
    if (sesRes.status === "fulfilled") {
      applySessionSummary(sesRes.value);
      if (sesRes.value.loggedIn) {
        void loadAgcCloudData(true);
      }
    }
    requestRender();
  });

  try {
    const [devs, known] = await Promise.all([detectDevices(true), listKnownDevices()]);
    state.devices = devs;
    state.knownDevices = known;
    state.selectedUdid = state.devices[0]?.udid || "";
    const [managed, apps, localHist, dbInfo] = await Promise.all([
      listManagedApps(state.selectedUdid || undefined),
      loadDefaultSource(state.selectedUdid || undefined),
      listLocalSignHistory(state.selectedUdid || undefined),
      getDatabaseInfo(),
    ]);
    state.managed = managed;
    state.apps = apps;
    state.localSignHistory = localHist;
    state.dbInfo = dbInfo;
  } catch (error) {
    showToast(t(resolveLocale(state.localePref), "device.scanError", { reason: String(error) }));
  } finally {
    state.busyRefresh = false;
    requestRender();
    if (state.loggedIn && (!state.avatarUrl || state.userName.includes("***"))) {
      void refreshAccountProfile(false)
        .then((updated) => {
          applySessionSummary(updated);
          requestRender();
        })
        .catch(() => {
          // 离线或接口受限时保持本地缓存
        });
    }
    if (state.selectedUdid) {
      void syncCurrentDeviceAppsAndRefresh(state.selectedUdid, { force: true });
    }
    startBackgroundMonitors();
  }
}

let monitorsStarted = false;
let devicePollInFlight = false;
let reconnectPollInFlight = false;
let discoverPollInFlight = false;
let lanPollInFlight = false;
let lastFocusDiscoverAt = 0;

function isHeavyBusy(): boolean {
  return (
    state.busyRefresh ||
    state.busyBootstrap ||
    state.busyInstall ||
    state.busyWireless ||
    state.installTask?.status === "running"
  );
}

function deviceStateFingerprint(): string {
  const devs = state.devices
    .map(
      (d) =>
        `${d.udid}|${d.connectKey}|${d.connected}|${d.transport}|${d.usbKey ?? ""}|${d.wirelessAddr ?? ""}|${d.bootstrapped}|${d.arkdockVersion ?? ""}|${d.arkdockVersionCode ?? 0}|${d.model}`
    )
    .join(";");
  const known = state.knownDevices
    .map((k) => `${k.udid}|${k.bootstrapped}|${k.lastTransport}|${k.lastWirelessAddr ?? ""}|${k.lastSyncedAt ?? 0}`)
    .join(";");
  return `${state.devices.length}#${devs}#${known}`;
}

function discoveredWirelessFingerprint(): string {
  return state.discoveredWireless
    .map((d) => `${d.addr}|${d.alreadyConnected}|${d.source}`)
    .join(";");
}

function lanStateFingerprint(): string {
  const ls = state.lanStatus;
  if (!ls) return "";
  const peers = [...ls.peers]
    .sort((a, b) => a.deviceUdid.localeCompare(b.deviceUdid))
    .map((p) => `${p.deviceUdid}|${p.ip}:${p.port}|${p.paired}|${Boolean(p.hasLanPairKey)}|${p.appVersion ?? ""}|${p.model}`)
    .join(";");
  return `${ls.running}|${ls.lanIp}:${ls.lanPort}#${peers}`;
}

export function triggerImmediateDeviceRefresh(forceRefresh = true): void {
  runFastDevicePoll(forceRefresh);
}

function runFastDevicePoll(forceRefresh = false): void {
  if (devicePollInFlight || isHeavyBusy()) return;
  devicePollInFlight = true;
  const prevOnlineUdids = new Set(state.devices.filter((d) => d.connected).map((d) => d.udid));
  void Promise.all([detectDevices(forceRefresh), listKnownDevices()])
    .then(async ([devs, known]) => {
      const prevFp = deviceStateFingerprint();
      const prevSelected = state.selectedUdid;
      state.devices = devs;
      state.knownDevices = known;
      if (!state.devices.some((d) => d.udid === state.selectedUdid)) {
        state.selectedUdid = state.devices[0]?.udid || "";
      }
      const nextFp = deviceStateFingerprint();
      const selectionChanged = state.selectedUdid !== prevSelected;
      const newlyConnectedActive = Boolean(
        state.selectedUdid && !prevOnlineUdids.has(state.selectedUdid) &&
        state.devices.some((d) => d.udid === state.selectedUdid && d.connected)
      );
      if (nextFp !== prevFp || selectionChanged) {
        requestRender();
      }
      if (selectionChanged || newlyConnectedActive) {
        void syncCurrentDeviceAppsAndRefresh(state.selectedUdid || undefined, { force: true });
      }
    })
    .catch(() => {
      // 后台轮询失败时保持当前列表，等待下个周期重试
    })
    .finally(() => {
      devicePollInFlight = false;
    });
}

function runKnownWirelessProbe(): void {
  if (reconnectPollInFlight || isHeavyBusy()) return;
  reconnectPollInFlight = true;
  void autoReconnectKnownWireless()
    .then((reconnected) => {
      if (reconnected.length > 0) {
        runFastDevicePoll(true);
      }
    })
    .catch(() => {
      // 静默忽略单次探针异常
    })
    .finally(() => {
      reconnectPollInFlight = false;
    });
}

function runBackgroundWirelessDiscover(): void {
  if (discoverPollInFlight || isHeavyBusy()) return;
  discoverPollInFlight = true;
  void backgroundDiscoverWireless()
    .then((res) => {
      const prevFp = discoveredWirelessFingerprint();
      state.discoveredWireless = res.discovered;
      if (res.reconnectedAddrs.length > 0) {
        runFastDevicePoll(true);
      }
      if (discoveredWirelessFingerprint() !== prevFp) {
        requestRender();
      }
    })
    .catch(() => {
      // 静默忽略单次局域网发现异常
    })
    .finally(() => {
      discoverPollInFlight = false;
    });
}

function startBackgroundMonitors(): void {
  if (monitorsStarted) return;
  monitorsStarted = true;

  // 启动后立即执行一次第 2 层历史无线轻探针，快速找回本地模拟器或已记忆无线真机
  window.setTimeout(() => runKnownWirelessProbe(), 800);

  // 启动 6 秒后静默检查一次桌面端 GitHub Release 更新（离线/未配置端点时静默忽略）
  window.setTimeout(() => void checkForDesktopUpdate(true), 6000);

  // 第 1 层：每 2.5 秒轻量 `hdc list targets` 快扫（目标集合未变化且已授权时复用后端缓存）
  window.setInterval(() => runFastDevicePoll(false), 2500);

  // 第 2 层：每 12 秒对离线历史无线设备并发 250ms 纯 TCP 探针，通了再 `hdc tconn`
  window.setInterval(() => runKnownWirelessProbe(), 12000);

  // 第 3 层：每 25 秒低频局域网发现（UDP 8710 + mDNS），命中已信任 IP 换端口自动重连，陌生设备展示一键连接提示
  window.setInterval(() => runBackgroundWirelessDiscover(), 25000);

  // 窗口重新获得焦点时立即触发快扫 + 历史探针（第 3 层带 15s 防抖）
  window.addEventListener("focus", () => {
    runFastDevicePoll(false);
    runKnownWirelessProbe();
    const now = Date.now();
    if (now - lastFocusDiscoverAt >= 15000) {
      lastFocusDiscoverAt = now;
      runBackgroundWirelessDiscover();
    }
  });

  // 内网免线同步发现监控：每 5 秒探测手机端 ArkDock 局域网同步服务
  window.setInterval(() => {
    if (lanPollInFlight || state.busyLanScan || state.busyBootstrap) {
      return;
    }
    lanPollInFlight = true;
    void scanLanPeers()
      .then((nextLan) => {
        const prevFp = lanStateFingerprint();
        state.lanStatus = nextLan;
        if (lanStateFingerprint() !== prevFp) {
          requestRender();
        }
      })
      .catch(() => {
        // 内网探测偶发失败时静默等待下个 5s 周期
      })
      .finally(() => {
        lanPollInFlight = false;
      });
  }, 5000);
}
