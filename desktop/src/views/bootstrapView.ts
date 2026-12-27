import { copyDiagnosticForAi, exportDiagnosticMarkdown } from "../services/diagnosticReport";
import {
  detectDevices,
  getBundledMobileInfo,
  listKnownDevices,
  listManagedApps,
  loadDefaultSource,
  startBootstrapSync,
  syncLatestMobileHap,
  type DeviceInfo,
} from "../api";
import { t, type ResolvedLocale } from "../i18n";
import { uiIconSvg } from "../ui/icons";
import linkArt from "../ui/dock-link.svg?inline";
import { bindWirelessAndLanEvents } from "../services/wirelessActions";
import { requestRender, state } from "../state";
import { setTaskStatus, showToast } from "../ui/widgets";
import { escapeHtml } from "../utils/format";
import { bindQrEvents, renderLanQrModal } from "./qrPairView";
import {
  buildFusedDevices,
  filterUnknownDiscoveredWireless,
  type FusedDeviceItem,
} from "../services/deviceInventory";
import { executeInstallPipeline } from "../services/installFlow";
import { renderFusedDeviceCard } from "./deviceCardView";

function renderCommandStrip(loc: ResolvedLocale): string {
  const scanning = state.busyWirelessDiscover || state.busyLanScan;
  return `
    <section class="command-strip">
      <div class="command-strip-left">
        <label for="wirelessAddrInput">${uiIconSvg("wifi")}${t(loc, "sync.wifi")}</label>
        <input class="text-input mono" id="wirelessAddrInput" autocomplete="off"
          spellcheck="false" placeholder="${t(loc, "wirelessPlaceholder")}"
          title="${t(loc, "sync.address")}" value="${escapeHtml(state.wirelessInput)}"/>
        <button class="btn btn-soft-brand" id="btnConnectWireless"
          ${state.busyWireless ? "disabled" : ""}>
          ${t(loc, state.busyWireless ? "wirelessConnecting" : "wirelessConnect")}
        </button>
      </div>
      <div class="command-strip-right">
        <button class="btn btn-secondary" id="btnUnifiedScan" ${scanning ? "disabled" : ""}>
          ${uiIconSvg("scan")}${t(loc, scanning ? "sync.scanning" : "sync.scan")}
        </button>
        <button class="btn btn-secondary" id="btnToggleQrPair">
          ${uiIconSvg("qrcode")}${t(loc, "sync.qr")}
        </button>
      </div>
    </section>`;
}

function lanStatus(loc: ResolvedLocale): string {
  const lan = state.lanStatus;
  if (!lan?.running) return t(loc, "sync.starting");
  const ips = lan.lanIps?.length ? lan.lanIps : [lan.lanIp];
  const endpoints = ips.map(ip => `${ip}:${lan.lanPort || 18996}`);
  const more = endpoints.length > 1 ? ` (+${endpoints.length - 1})` : "";
  return `<span title="${escapeHtml(endpoints.join(", "))}">
    ${t(loc, "sync.lan")} ${escapeHtml(endpoints[0])}${more}
  </span>`;
}

function renderDiscoveredWirelessStrip(fused: FusedDeviceItem[]): string {
  const newWireless = filterUnknownDiscoveredWireless(state.discoveredWireless, fused);
  if (newWireless.length === 0) return "";
  return `
    <section class="panel" style="padding:12px 16px;">
      <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;">
        <span class="row-title" style="font-size:13px;">发现可直连的无线调试端口（${newWireless.length}）</span>
        <div style="display:flex;gap:8px;flex-wrap:wrap;">
          ${newWireless
            .map(
              (d) => `
            <button class="btn btn-secondary btn-sm" data-discover-addr="${escapeHtml(d.addr)}" ${state.busyWireless ? "disabled" : ""}>
              连接 ${escapeHtml(d.name)} (${escapeHtml(d.addr)})
            </button>
          `
            )
            .join("")}
        </div>
      </div>
    </section>
  `;
}

function renderSyncPhaseBanner(loc: ResolvedLocale): string {
  if (state.syncPhase !== "waiting_confirm") return "";
  return `<div class="sync-confirm-banner waiting-confirm"
    role="status">${t(loc, "sync.wait")}</div>`;
}

let logsOpen = true;

function renderLogs(loc: ResolvedLocale): string {
  return `
    <section class="panel bootstrap-log-panel ${logsOpen ? "" : "collapsed"}">
      <div class="bootstrap-log-head">
        <button class="log-toggle" id="btnToggleLogs" aria-expanded="${logsOpen}"
          aria-controls="consoleBox">
          ${uiIconSvg("log")}${t(loc, "logsTitle")}${uiIconSvg("chevron")}
        </button>
        <div class="log-actions">
          <button class="btn btn-ghost btn-sm" id="btnCopyDiagAi">
            ${uiIconSvg("copy")}${t(loc, "sync.report")}
          </button>
          <button class="btn btn-ghost btn-sm" id="btnExportDiagMd">
            ${t(loc, "sync.export")}
          </button>
          <button class="btn btn-ghost btn-sm" id="btnClearLogs">${t(loc, "clearLogs")}</button>
        </div>
      </div>
      <div class="console-box" role="log" id="consoleBox">
        ${state.bootstrapLogs.map(line => `<div class="console-line">
          <span class="console-prompt">›</span><span>${escapeHtml(line)}</span>
        </div>`).join("")}
      </div>
    </section>`;
}

function emptyDevices(loc: ResolvedLocale, first: boolean): string {
  if (first) {
    return `<div class="device-card">
      <div class="device-info">
        <h3 class="device-name">${t(loc, "sync.none")}</h3>
        <div class="device-note">${t(loc, "sync.guide")}</div>
      </div>
      <img class="device-illustration" src="${linkArt}" alt=""/>
    </div>`;
  }
  return `<div class="empty-state-card">
    <div class="panel-title">${t(loc, "sync.noResults")}</div>
    <button class="btn btn-soft-brand" data-device-filter="all">${t(loc, "sync.showAll")}</button>
  </div>`;
}

export function renderBootstrapTab(
  loc: ResolvedLocale,
  activeDevice: DeviceInfo | undefined,
  _usbConnected: boolean
): string {
  const fused = buildFusedDevices(state);
  const groups = {
    all: fused,
    online: fused.filter(d => d.online),
    upgrade: fused.filter(d => d.hasUpgrade)
  };
  const filters = [
    ["all", "sync.all"], ["online", "online"], ["upgrade", "sync.upgrade"]
  ] as const;
  const filtered = groups[state.deviceFilter];
  return `
    ${renderCommandStrip(loc)}
    ${renderSyncPhaseBanner(loc)}
    ${renderDiscoveredWirelessStrip(fused)}
    <section class="bootstrap-devices-panel">
      <div class="bootstrap-panel-head">
        <h2 class="panel-title">${t(loc, "sync.devices")}</h2>
        <span class="lan-summary">${lanStatus(loc)}</span>
        <div class="segmented" role="group" aria-label="${t(loc, "sync.devices")}">
          ${filters.map(([id, key]) => `
            <button class="seg-item ${state.deviceFilter === id ? "active" : ""}"
              aria-pressed="${state.deviceFilter === id}" data-device-filter="${id}">
              ${t(loc, key)} <span>${new Intl.NumberFormat(loc).format(groups[id].length)}</span>
            </button>`).join("")}
        </div>
      </div>
      <div class="device-list-scroll">
        ${filtered.length ? `<div class="device-grid">
          ${filtered.map(d => renderFusedDeviceCard(d, activeDevice?.udid || "", loc)).join("")}
        </div>` : emptyDevices(loc, !fused.length && state.deviceFilter === "all")}
      </div>
    </section>
    ${renderLogs(loc)}
    ${renderLanQrModal(loc)}
  `;
}

async function refreshLatestMobileHapQuick(): Promise<void> {
  try {
    const res = await Promise.race([
      syncLatestMobileHap(undefined, false),
      new Promise<null>((resolve) => window.setTimeout(() => resolve(null), 3500)),
    ]);
    if (res && (res.status === "updated" || res.status === "up_to_date")) {
      state.bundledMobile = await getBundledMobileInfo();
    }
  } catch {
    // 离线或远端不可达时无缝回退到本地内置/已缓存最新手机端 HAP
  }
}

export async function runHdcSyncOrInstall(opts: {
  udid: string;
  connectKey?: string;
  syncCredentials: boolean;
  forceInstallApp?: boolean;
  taskLabel: string;
}): Promise<void> {
  if (state.busyBootstrap) return;
  state.busyBootstrap = true;
  state.syncPhase = "running";
  state.syncPhaseMsg = "";
  setTaskStatus(opts.taskLabel, opts.connectKey || opts.udid.slice(0, 12), 25, false);
  requestRender();
  try {
    const res = await startBootstrapSync(
      opts.udid,
      opts.syncCredentials,
      opts.connectKey,
      false,
      opts.forceInstallApp
    );
    state.bootstrapLogs = res.logs;
    state.syncPhase = "done";
    const [devs, known, managed, apps] = await Promise.all([
      detectDevices(true),
      listKnownDevices(),
      listManagedApps(opts.udid),
      loadDefaultSource(opts.udid),
    ]);
    state.devices = devs;
    state.knownDevices = known;
    state.managed = managed;
    state.apps = apps;
    setTaskStatus("操作完成（手机已确认）", opts.taskLabel, 100, true);
    showToast(
      opts.forceInstallApp
        ? "ArkDock App 已覆盖升级并完成同步（手机数据已保留）"
        : res.requireConfirm
          ? "手机端已确认配对并回包，同步完成"
          : "已收到手机端 App 自动回包，应用与软件源同步完成"
    );
  } catch (e) {
    state.syncPhase = "error";
    setTaskStatus("操作未完成", String(e).slice(0, 32), 100, false);
    showToast(`操作未完成：${String(e)}`);
  } finally {
    state.busyBootstrap = false;
    if (state.syncPhase !== "done") state.syncPhase = "idle";
    requestRender();
  }
}

export function bindBootstrapEvents(): void {
  document.getElementById("btnToggleLogs")?.addEventListener("click", () => {
    logsOpen = !logsOpen;
    requestRender();
    document.getElementById("btnToggleLogs")?.focus({ preventScroll: true });
  });
  document.getElementById("btnClearLogs")?.addEventListener("click", () => {
    state.bootstrapLogs = ["[就绪] 日志已清空"];
    requestRender();
  });

  document.querySelectorAll<HTMLButtonElement>("[data-device-filter]").forEach((btn) => {
    btn.onclick = () => {
      const f = btn.dataset.deviceFilter;
      if (f === "all" || f === "online" || f === "upgrade") {
        state.deviceFilter = f;
        requestRender();
      }
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-open-install-arkdock]").forEach((btn) => {
    btn.onclick = () => {
      state.installArkDockTarget = {
        udid: btn.dataset.openInstallArkdock || "",
        connectKey: btn.dataset.installCk || "",
        model: btn.dataset.installModel || "HarmonyOS Device",
        syncCreds: true,
      };
      state.activeModal = "installArkDock";
      requestRender();
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-upgrade-arkdock]").forEach((btn) => {
    btn.onclick = async () => {
      const udid = btn.dataset.upgradeArkdock || "";
      const connectKey = btn.dataset.upgradeCk || undefined;
      if (!udid) return;
      await refreshLatestMobileHapQuick();
      await runHdcSyncOrInstall({
        udid,
        connectKey,
        syncCredentials: false,
        forceInstallApp: true,
        taskLabel: `更新手机端 ArkDock v${state.bundledMobile.versionName || "2.0.0"}…`,
      });
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-sync-hdc]").forEach((btn) => {
    btn.onclick = async () => {
      const udid = btn.dataset.syncHdc || "";
      const connectKey = btn.dataset.syncCk || undefined;
      if (!udid) return;
      await runHdcSyncOrInstall({
        udid,
        connectKey,
        syncCredentials: false,
        forceInstallApp: false,
        taskLabel: "同步应用与软件源…",
      });
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-push-arkdock-lan]").forEach((btn) => {
    btn.onclick = async () => {
      const udid = btn.dataset.pushArkdockLan || "";
      if (!udid) return;
      await refreshLatestMobileHapQuick();
      await executeInstallPipeline({
        bundleName: "dev.arkdock.app",
        displayName: "方舟坞 ArkDock",
        sourceType: "电脑端同步推送",
        versionName: state.bundledMobile.versionName || "2.0.0",
        keepOriginalBundle: true,
        targetUdid: udid,
        preferLanPush: true,
      });
    };
  });

  bindQrEvents();

  document.getElementById("btnCopyDiagAi")?.addEventListener("click", () => {
    void copyDiagnosticForAi();
  });
  document.getElementById("btnExportDiagMd")?.addEventListener("click", () => {
    void exportDiagnosticMarkdown();
  });

  bindWirelessAndLanEvents();
}
