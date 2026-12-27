import "./styles.css";
import { bindSelectKeys, rememberFocus } from "./ui/keyboard";
import "./styles/design-upgrade.css";
import "./styles/devices.css";
import {
  detectDevices,
  getCacheStats,
  getDatabaseInfo,
  getHdcToolchainInfo,
  listKnownDevices,
} from "./api";
import { resolveLocale, t, type LocalePref, type ThemePref } from "./i18n";
import { runStartupBootstrap } from "./services/bootstrapEvents";
import {
  bindInstallSheetEvents,
  renderInstallSheetHtml,
  selectTargetUdid,
  syncCurrentDeviceAppsAndRefresh,
} from "./services/installFlow";
import { header, sidebar, toolchainNotice } from "./views/shellView";
import {
  applyThemePref,
  getActiveDevice,
  persistPreferences,
  registerOverlayRenderer,
  registerRenderer,
  savePref,
  state,
  type TabId,
} from "./state";
import {
  dismissTaskStatus,
  showToast,
} from "./ui/widgets";
import { bindAccountEvents, renderAccountTab } from "./views/accountView";
import { bindBootstrapEvents, renderBootstrapTab } from "./views/bootstrapView";
import { bindLocalSignEvents, renderLocalSignTab } from "./views/localSignView";
import { bindModalEvents, renderModalsHtml } from "./views/modalsView";
import { renderLanPinModal } from "./views/qrPairView";
import { bindLanPinModalEvents } from "./services/wirelessActions";
import { bindRenewEvents, renderRenewTab } from "./views/renewView";
import { bindSettingsEvents, renderSettingsTab } from "./views/settingsView";
import {
  bindStoreDrawerEvents,
  bindStoreEvents,
  getStoreGridFingerprint,
  renderStoreDrawerHtml,
  renderStoreTab,
} from "./views/storeView";

let lastRenderedTab: TabId = state.tab;
let lastRenderedDrawerId: string | null = state.drawerAppId;
let lastRenderedReadmeId: string | null = state.readmeModalAppId;
let lastStoreGridFp = "";

function ensureRootHosts(): { shellHost: HTMLElement; overlayHost: HTMLElement } | null {
  const root = document.getElementById("app");
  if (!root) return null;
  let shellHost = document.getElementById("shellHost");
  let overlayHost = document.getElementById("overlayHost");
  if (!shellHost || !overlayHost) {
    root.innerHTML = `<div id="shellHost" class="app-shell"></div><div id="overlayHost"></div>`;
    shellHost = document.getElementById("shellHost");
    overlayHost = document.getElementById("overlayHost");
  }
  if (!shellHost || !overlayHost) return null;
  return { shellHost, overlayHost };
}

function renderActiveTabContent(
  loc: "zh" | "en",
  usbConnected: boolean,
  soonCount: number,
  expiredCount: number,
  totalCacheMb: string,
  preserveStoreGrid: boolean
): string {
  const activeDevice = getActiveDevice();
  switch (state.tab) {
    case "bootstrap":
      return renderBootstrapTab(loc, activeDevice, usbConnected);
    case "store":
      return renderStoreTab(loc, preserveStoreGrid);
    case "localsign":
      return renderLocalSignTab(loc, activeDevice);
    case "renew":
      return renderRenewTab(loc, activeDevice, soonCount, expiredCount, totalCacheMb);
    case "account":
      return renderAccountTab(loc);
    case "settings":
      return renderSettingsTab(loc, activeDevice);
  }
}

function renderOverlays(): void {
  const hosts = ensureRootHosts();
  if (!hosts) return;
  const { overlayHost } = hosts;
  const prevDrawerScrollTop =
    lastRenderedDrawerId === state.drawerAppId
      ? (overlayHost.querySelector(".drawer-body")?.scrollTop ?? 0)
      : 0;
  const prevReadmeScrollTop =
    lastRenderedReadmeId === state.readmeModalAppId
      ? (overlayHost.querySelector("#readmeModalBody")?.scrollTop ?? 0)
      : 0;

  const loc = resolveLocale(state.localePref);
  overlayHost.innerHTML = `
    ${renderStoreDrawerHtml()}
    ${renderModalsHtml()}
    ${renderLanPinModal(loc)}
    ${renderInstallSheetHtml()}
  `;

  const drawerBody = overlayHost.querySelector(".drawer-body");
  if (drawerBody && prevDrawerScrollTop > 0) drawerBody.scrollTop = prevDrawerScrollTop;
  const readmeBody = overlayHost.querySelector("#readmeModalBody");
  if (readmeBody && prevReadmeScrollTop > 0) readmeBody.scrollTop = prevReadmeScrollTop;

  lastRenderedDrawerId = state.drawerAppId;
  lastRenderedReadmeId = state.readmeModalAppId;

  bindStoreDrawerEvents();
  bindModalEvents();
  bindLanPinModalEvents();
  bindInstallSheetEvents();
}

function render(): void {
  const hosts = ensureRootHosts();
  if (!hosts) return;
  const { shellHost } = hosts;

  const prevWsScrollTop =
    lastRenderedTab === state.tab ? (shellHost.querySelector(".ws-body")?.scrollTop ?? 0) : 0;
  const prevDeviceListScrollTop =
    lastRenderedTab === state.tab ? (shellHost.querySelector(".device-list-scroll")?.scrollTop ?? 0) : 0;
  const prevConsoleEl = lastRenderedTab === state.tab ? document.getElementById("consoleBox") : null;
  const prevConsoleScrollTop = prevConsoleEl?.scrollTop ?? 0;
  const prevConsoleAtBottom = prevConsoleEl
    ? prevConsoleEl.scrollHeight - prevConsoleEl.scrollTop - prevConsoleEl.clientHeight < 28
    : true;
  const restoreFocus = rememberFocus();

  const loc = resolveLocale(state.localePref);
  const nextStoreGridFp = state.tab === "store" ? getStoreGridFingerprint(loc) : "";
  const prevStoreGridEl =
    lastRenderedTab === "store" && state.tab === "store" && nextStoreGridFp === lastStoreGridFp
      ? document.getElementById("storeAppGrid")
      : null;

  const activeDevice = getActiveDevice();
  const usbConnected = Boolean(activeDevice && activeDevice.connected);
  const expiredCount = state.managed.filter((m) => m.status === "expired" || m.daysLeft <= 0).length;
  const soonCount = state.managed.filter(
    (m) => !(m.status === "expired" || m.daysLeft <= 0) && (m.status === "soon" || m.daysLeft <= 7)
  ).length;
  const totalCacheMb = state.managed.reduce((acc, m) => acc + m.cacheMb, 0).toFixed(1);
  const renewBadge = soonCount + expiredCount;
  document.documentElement.lang = loc === "zh" ? "zh-CN" : "en";
  shellHost.innerHTML = `
    ${sidebar(loc, renewBadge)}
    <div class="workspace">
      ${header(loc)}
      <main class="ws-body ${state.tab === "bootstrap" ? "ws-body-fixed" : ""}">
        ${toolchainNotice(loc)}
        ${state.loggedIn && !state.realName ? `
          <div class="banner-warn">
            <div><strong>${loc === "en" ? "Short-Term Mode (14 Days)" : "当前为未实名短周期模式（14 天）"}</strong> · ${loc === "en" ? "Verify real-name identity on Huawei AGC to unlock 365-day profiles seamlessly." : "完成实名后可保留私钥无缝升档 365 天。"}</div>
            <button class="btn btn-primary btn-sm" id="btnOpenUpgrade">${loc === "en" ? "Check 365d Status" : "校验 365 天"}</button>
          </div>
        ` : ""}
        ${renderActiveTabContent(loc, usbConnected, soonCount, expiredCount, totalCacheMb, Boolean(prevStoreGridEl))}
      </main>
    </div>
  `;

  if (prevStoreGridEl) {
    const placeholder = shellHost.querySelector("#storeAppGrid");
    if (placeholder) {
      placeholder.replaceWith(prevStoreGridEl);
    }
  }
  lastStoreGridFp = nextStoreGridFp;

  const wsBody = shellHost.querySelector(".ws-body");
  if (wsBody && prevWsScrollTop > 0) wsBody.scrollTop = prevWsScrollTop;
  const deviceListScroll = shellHost.querySelector(".device-list-scroll");
  if (deviceListScroll && prevDeviceListScrollTop > 0) deviceListScroll.scrollTop = prevDeviceListScrollTop;
  const consoleBox = document.getElementById("consoleBox");
  if (consoleBox) {
    consoleBox.scrollTop = prevConsoleAtBottom ? consoleBox.scrollHeight : prevConsoleScrollTop;
  }

  lastRenderedTab = state.tab;

  bindShellEvents();
  bindBootstrapEvents();
  bindStoreEvents();
  bindLocalSignEvents();
  bindRenewEvents();
  bindAccountEvents();
  bindSettingsEvents();
  renderOverlays();

  bindSelectKeys();
  restoreFocus();
}

function bindSidebarResizer(): void {
  const sidebarEl = document.getElementById("appSidebar");
  const resizerEl = document.getElementById("sidebarResizer");
  if (!sidebarEl || !resizerEl) return;
  resizerEl.onmousedown = (e: MouseEvent) => {
    e.preventDefault();
    resizerEl.classList.add("dragging");
    document.body.style.cursor = "col-resize";
    document.body.style.userSelect = "none";
    const onMove = (ev: MouseEvent) => {
      const nextW = Math.min(320, Math.max(180, ev.clientX));
      sidebarEl.style.width = `${nextW}px`;
    };
    const onUp = () => {
      resizerEl.classList.remove("dragging");
      document.body.style.cursor = "";
      document.body.style.userSelect = "";
      const finalW = Math.round(sidebarEl.getBoundingClientRect().width);
      localStorage.setItem("arkdock_sidebar_width", String(finalW));
      window.removeEventListener("mousemove", onMove);
      window.removeEventListener("mouseup", onUp);
    };
    window.addEventListener("mousemove", onMove);
    window.addEventListener("mouseup", onUp);
  };
}

function handleThemeChange(val: string): void {
  state.themePref = (val === "light" || val === "dark" ? val : "system") as ThemePref;
  savePref("arkdock_theme", state.themePref);
  applyThemePref(state.themePref);
  render();
}

function handleLocaleChange(val: string): void {
  state.localePref = (val === "zh" || val === "en" ? val : "system") as LocalePref;
  savePref("arkdock_locale", state.localePref);
  render();
}

function bindShellEvents(): void {
  bindSidebarResizer();

  document.getElementById("btnDismissSidebarTask")?.addEventListener("click", () => {
    dismissTaskStatus();
  });

  const triggerTabAutoSync = (nextTab: TabId): void => {
    if (nextTab === "settings") {
      void Promise.all([getCacheStats(), getDatabaseInfo()]).then(([cs, db]) => {
        state.cacheStats = cs;
        state.dbInfo = db;
        render();
      });
    } else if (nextTab === "store" || nextTab === "localsign" || nextTab === "renew") {
      void syncCurrentDeviceAppsAndRefresh(state.selectedUdid || undefined);
    }
  };

  document.querySelectorAll<HTMLButtonElement>("[data-tab]").forEach((btn) => {
    btn.onclick = () => {
      const nextTab = btn.dataset.tab as TabId;
      state.tab = nextTab;
      state.drawerAppId = null;
      state.readmeModalAppId = null;
      render();
      triggerTabAutoSync(nextTab);
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-select-udid]").forEach((btn) => {
    btn.onclick = async () => {
      await selectTargetUdid(btn.dataset.selectUdid || "");
    };
  });

  document.querySelectorAll<HTMLElement>("[data-jump-tab]").forEach((el) => {
    el.onclick = () => {
      const nextTab = (el.dataset.jumpTab as TabId) || "bootstrap";
      state.tab = nextTab;
      state.openDropdown = null;
      render();
      triggerTabAutoSync(nextTab);
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-theme-pick]").forEach((btn) => {
    btn.onclick = () => {
      state.openDropdown = null;
      handleThemeChange(btn.dataset.themePick || "system");
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-cselect-toggle]").forEach((btn) => {
    btn.onclick = (e) => {
      e.stopPropagation();
      const id = btn.dataset.cselectToggle || "";
      state.openDropdown = state.openDropdown === id ? null : id;
      render();
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-cselect-id]").forEach((optBtn) => {
    optBtn.onclick = async (e) => {
      e.stopPropagation();
      const id = optBtn.dataset.cselectId || "";
      const val = optBtn.dataset.cselectVal || "";
      state.openDropdown = null;
      if (id === "deviceSelect") {
        await selectTargetUdid(val);
      } else if (id === "localeSelect") {
        handleLocaleChange(val);
      } else if (id === "storeRepoFilterSelect") {
        state.storeRepoFilter = val || "all";
        render();
      } else if (id === "settingsDualPref") {
        const v = val === "wireless" ? "wireless" : "usb";
        state.dualTransportPref = v;
        savePref("arkdock_dual_pref", v);
        persistPreferences();
        render();
        showToast(v === "usb" ? "已设为双通道优先 USB 有线" : "已设为双通道优先无线调试");
      } else if (id === "settingsBundlePref") {
        state.localKeepOriginalBundle = val !== "coexist";
        persistPreferences();
        render();
        showToast(state.localKeepOriginalBundle ? "默认保留原包名安装" : "默认使用等长共存包名");
      } else if (id === "oauthCountrySelect") {
        state.oauthCountry = val || "CN";
        render();
      }
    };
  });

  document.getElementById("btnRefreshDevices")?.addEventListener("click", async () => {
    if (state.busyRefresh) return;
    state.busyRefresh = true;
    render();
    try {
      const [devs, known] = await Promise.all([detectDevices(true), listKnownDevices()]);
      state.devices = devs;
      state.knownDevices = known;
      if (!state.devices.some((d) => d.udid === state.selectedUdid)) {
        state.selectedUdid = state.devices[0]?.udid || "";
      }
      await syncCurrentDeviceAppsAndRefresh(state.selectedUdid || undefined, { force: true });
      showToast(`已按硬件 UDID 双向同步设备与应用状态 (${state.devices.length} 台在线)`);
    } catch (error) {
      showToast(t(resolveLocale(state.localePref), "device.scanError", { reason: String(error) }));
    } finally {
      state.busyRefresh = false;
      render();
    }
  });

  document.getElementById("btnRedetectHdc")?.addEventListener("click", async () => {
    if (state.busyRedetectHdc) return;
    state.busyRedetectHdc = true;
    render();
    try {
      const info = await getHdcToolchainInfo();
      state.hdcToolchain = info;
      if (info.available) {
        const [devs, known] = await Promise.all([detectDevices(true), listKnownDevices()]);
        state.devices = devs;
        state.knownDevices = known;
        showToast(`已检测到可用 hdc：${info.path}`);
      } else {
        showToast("仍未检测到可用的 hdc，请检查 DevEco Studio 或环境变量 PATH");
      }
    } catch (e) {
      showToast(`探测 hdc 失败：${String(e)}`);
    } finally {
      state.busyRedetectHdc = false;
      render();
    }
  });

  document.getElementById("btnOpenUpgrade")?.addEventListener("click", () => {
    state.activeModal = "upgrade";
    render();
  });
}

registerRenderer(render);
registerOverlayRenderer(renderOverlays);
void runStartupBootstrap();
