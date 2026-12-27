import { clearInstallCache, openDataDir, removeKnownDevice, type DeviceInfo } from "../api";
import {
  appUpdaterState,
  checkForDesktopUpdate,
  downloadAndInstallDesktopUpdate,
} from "../services/appUpdater";
import { copyDiagnosticForAi, exportDiagnosticMarkdown } from "../services/diagnosticReport";
import { t } from "../i18n";
import { openConfirmModal, persistPreferences, requestRender, savePref, state } from "../state";
import { renderCustomSelect, showToast } from "../ui/widgets";
import { escapeHtml } from "../utils/format";

function formatCacheSizeLabel(loc: "zh" | "en"): string {
  if (!state.cacheStats) return "~/.arkdock/";
  const sizeLabel =
    state.cacheStats.totalBytes > 0 && state.cacheStats.totalMb === 0
      ? `${Math.max(1, Math.round(state.cacheStats.totalBytes / 1024))} KB`
      : `${state.cacheStats.totalMb} MB`;
  return loc === "en"
    ? `~/.arkdock/ · ${state.cacheStats.fileCount} cached files (${sizeLabel})`
    : `~/.arkdock/ · 缓存 ${state.cacheStats.fileCount} 个文件 (${sizeLabel})`;
}

export function renderSettingsTab(loc: "zh" | "en", activeDevice: DeviceInfo | undefined): string {
  const en = loc === "en";
  const toolchainLabel = state.hdcToolchain?.available === false ? t(loc, "device.noTool")
    : state.hdcToolchain?.bundled ? (en ? "Bundled · Ready" : "内置 hdc · 就绪")
    : (en ? "Ready" : "外部 · 可用");
  const mobileVer = state.bundledMobile.versionName || "2.0.0";
  const mobileSourceLabel =
    state.bundledMobile.source === "cached_update"
      ? (en ? "cached online update" : "在线缓存新版")
      : state.bundledMobile.source === "bundled"
        ? (en ? "bundled offline" : "随包内置，离线可用")
        : (en ? "pending download" : "待下载");
  const updateSummary =
    appUpdaterState.message ||
    (en
      ? `Desktop v${appUpdaterState.currentVersion} · Mobile HAP v${mobileVer} (${mobileSourceLabel}) · Auto SHA-256 verification`
      : `桌面 v${appUpdaterState.currentVersion} · 手机 HAP v${mobileVer}（${mobileSourceLabel}）· 自动校验 SHA-256`);

  return `
    <div class="settings-page-stack">
      <div class="settings-top-pair">
        <div class="settings-section">
          <div class="settings-section-label">${t(loc, "settingsConnection")}</div>
          <div class="panel">
            <div class="row-list">
              <div class="list-row">
                <div class="settings-row-info">
                  <div class="row-title">${t(loc, "settingsDualPolicy")}</div>
                  <div class="row-sub">${t(loc, "settingsDualPolicyHint")}</div>
                </div>
                ${renderCustomSelect({
                  id: "settingsDualPref",
                  value: state.dualTransportPref,
                  variant: "setting",
                  ariaLabel: t(loc, "settingsDualPolicy"),
                  options: [
                    { value: "usb", label: t(loc, "preferUsb") },
                    { value: "wireless", label: t(loc, "preferWireless") },
                  ],
                })}
              </div>
              <div class="list-row">
                <div class="settings-row-info">
                  <div class="row-title">${t(loc, "settingsAutoReconnect")}</div>
                  <div class="row-sub">${t(loc, "settingsAutoReconnectHint")}</div>
                </div>
                <button class="switch ${state.autoReconnectWireless ? "on" : ""}" id="btnToggleAutoReconnect" aria-label="auto reconnect"></button>
              </div>
            </div>
          </div>
        </div>

        <div class="settings-section">
          <div class="settings-section-label">${t(loc, "settingsSigning")}</div>
          <div class="panel">
            <div class="row-list">
              <div class="list-row">
                <div class="settings-row-info">
                  <div class="row-title">${t(loc, "settingsDefaultBundle")}</div>
                  <div class="row-sub">${t(loc, "settingsDefaultBundleHint")}</div>
                </div>
                ${renderCustomSelect({
                  id: "settingsBundlePref",
                  value: state.localKeepOriginalBundle ? "keep" : "coexist",
                  variant: "setting",
                  ariaLabel: t(loc, "settingsDefaultBundle"),
                  options: [
                    { value: "keep", label: t(loc, "keepOriginalPkg") },
                    { value: "coexist", label: t(loc, "autoCoexistPkg") },
                  ],
                })}
              </div>
              <div class="list-row">
                <div class="settings-row-info">
                  <div class="row-title">${en ? "Reuse local package cache" : "安装时优先复用本地缓存"}</div>
                  <div class="row-sub">${en ? "Skip re-downloading identical .hap/.har versions saved locally" : "同版本安装包已下载时直接复用本地缓存"}</div>
                </div>
                <button class="switch ${state.useInstallCache ? "on" : ""}" id="btnToggleUseCache" aria-label="reuse install cache"></button>
              </div>
            </div>
          </div>
        </div>
      </div>

      <div class="settings-section">
        <div class="settings-section-label">${t(loc, "settingsToolchain")}</div>
        <div class="panel">
          <div class="row-list">
            <div class="list-row">
              <div class="settings-row-info">
                <div class="row-title">${t(loc, "settingsHdcPath")}</div>
                <div class="row-sub mono row-sub-ellipsis" title="${escapeHtml(state.hdcToolchain?.path || activeDevice?.hdcPath || "")}">${escapeHtml(state.hdcToolchain?.path || activeDevice?.hdcPath || "自动探测 (内置 / PATH / DevEco)")}</div>
              </div>
              <span class="settings-status-badge ${state.hdcToolchain?.available === false ? "state-err" : "state-ok"}">${toolchainLabel}</span>
            </div>
            <div class="list-row">
              <div class="settings-row-info">
                <div class="row-title">${en ? "SQLite Database (arkdock.db)" : "SQLite 数据库 (arkdock.db)"}</div>
                <div class="row-sub mono">
                  ${state.dbInfo
                    ? (en
                      ? `SQLite ${state.dbInfo.sqliteVersion} · ${state.dbInfo.sizeKb} KB · ${state.dbInfo.knownDevicesCount} devices / ${state.dbInfo.managedAppsCount} managed / ${state.dbInfo.localSignHistoryCount} local signs`
                      : `SQLite ${state.dbInfo.sqliteVersion} · ${state.dbInfo.sizeKb} KB · ${state.dbInfo.knownDevicesCount} 设备 / ${state.dbInfo.managedAppsCount} 托管 / ${state.dbInfo.localSignHistoryCount} 自签历史`)
                    : "~/.arkdock/arkdock.db (WAL)"}
                </div>
              </div>
              <span class="settings-status-badge state-ok">${en ? "WAL · Ready" : "WAL · 就绪"}</span>
            </div>
            <div class="list-row">
              <div class="settings-row-info">
                <div class="row-title">${t(loc, "settingsDataDir")}</div>
                <div class="row-sub mono" title="${escapeHtml(state.cacheStats?.cacheDir || "~/.arkdock/")}">
                  ${formatCacheSizeLabel(loc)}
                </div>
              </div>
              <div class="settings-row-actions">
                <button class="btn btn-secondary btn-sm" id="btnOpenDataDir">${en ? "Open Folder" : "打开目录"}</button>
                <button class="btn btn-secondary btn-sm" id="btnClearInstallCache" ${state.busyClearCache ? "disabled" : ""}>
                  ${state.busyClearCache ? (en ? "Clearing…" : "清理中…") : (en ? "Clear Cache" : "清理缓存")}
                </button>
              </div>
            </div>
          </div>
        </div>
      </div>

      <div class="settings-section">
        <div class="settings-section-label">${en ? "Updates & Diagnostics" : "应用更新与问题诊断"}</div>
        <div class="panel">
          <div class="row-list">
            <div class="list-row">
              <div class="settings-row-info">
                <div class="row-title">${en ? "App Version & Auto-Updates" : "应用版本与自动更新"}</div>
                <div class="row-sub">${escapeHtml(updateSummary)}</div>
              </div>
              <div class="settings-row-actions">
                ${appUpdaterState.status === "available" ? `<button class="btn btn-soft-amber btn-sm" id="btnInstallAppUpdate">${en ? `Upgrade v${escapeHtml(appUpdaterState.availableVersion)}` : `立即升级 v${escapeHtml(appUpdaterState.availableVersion)}`}</button>` : ""}
                <button class="btn btn-secondary btn-sm" id="btnCheckAppUpdate" ${appUpdaterState.status === "checking" || appUpdaterState.status === "downloading" ? "disabled" : ""}>
                  ${appUpdaterState.status === "checking" ? (en ? "Checking…" : "检查中…") : appUpdaterState.status === "downloading" ? `${en ? "Downloading" : "下载"} ${appUpdaterState.downloadPct}%` : (en ? "Check Updates" : "检查更新")}
                </button>
              </div>
            </div>
            <div class="list-row">
              <div class="settings-row-info">
                <div class="row-title">${en ? "AI Diagnostics & Bug Report" : "问题诊断与 AI 排错"}</div>
                <div class="row-sub">${en ? "Sanitized logs + architecture playbook for AI assistants or bug reports" : "自动脱敏凭据，附带项目实现原理与排错表，可直接粘贴给任意 AI 助手或提交 Issue"}</div>
              </div>
              <div class="settings-row-actions">
                <button class="btn btn-soft-brand btn-sm" id="btnSettingsCopyDiag">${en ? "Copy AI Report" : "复制 AI 诊断包"}</button>
                <button class="btn btn-secondary btn-sm" id="btnSettingsExportDiag">${en ? "Export .md" : "导出报告"}</button>
              </div>
            </div>
          </div>
        </div>
      </div>

      <div class="settings-section">
        <div class="settings-section-label">
          <span>${t(loc, "settingsDevices")}</span>
          <span class="panel-meta">${state.knownDevices.length}</span>
        </div>
        <div class="panel">
          <div class="row-list">
            ${state.knownDevices.length === 0 ? `
              <div class="row-sub" style="padding:12px 0;text-align:center;">${en ? "No remembered devices yet" : "暂无已记忆设备"}</div>
            ` : state.knownDevices.map((k) => `
              <div class="list-row">
                <div class="settings-row-info">
                  <div class="row-title">${escapeHtml(k.model)} · <span class="${k.bootstrapped ? "state-brand" : "state-muted"}">${k.bootstrapped ? t(loc, "bootstrappedBadge") : t(loc, "pendingBootstrapBadge")}</span></div>
                  <div class="row-sub mono" title="${escapeHtml(k.udid)}">${escapeHtml(k.shortUdid)} · ${escapeHtml(k.lastWirelessAddr || k.lastTransport)}</div>
                </div>
                <button class="btn btn-ghost-danger btn-sm" data-remove-known="${escapeHtml(k.udid)}">${t(loc, "removeDevice")}</button>
              </div>
            `).join("")}
          </div>
        </div>
      </div>
    </div>
  `;
}

export function bindSettingsEvents(): void {
  document.getElementById("btnToggleAutoReconnect")?.addEventListener("click", () => {
    state.autoReconnectWireless = !state.autoReconnectWireless;
    savePref("arkdock_auto_reconnect", state.autoReconnectWireless ? "on" : "off");
    persistPreferences();
    requestRender();
  });

  document.getElementById("btnToggleUseCache")?.addEventListener("click", () => {
    state.useInstallCache = !state.useInstallCache;
    savePref("arkdock_use_cache", state.useInstallCache ? "on" : "off");
    persistPreferences();
    requestRender();
    showToast(state.useInstallCache ? "已开启：同版本安装包优先复用本地缓存" : "已关闭：每次安装均从远端重新下载");
  });

  document.getElementById("btnOpenDataDir")?.addEventListener("click", async () => {
    try {
      await openDataDir();
    } catch (e) {
      showToast(`打开数据目录失败：${String(e)}`);
    }
  });

  document.getElementById("btnClearInstallCache")?.addEventListener("click", async () => {
    if (state.busyClearCache) return;
    state.busyClearCache = true;
    requestRender();
    try {
      const beforeMb = state.cacheStats?.totalMb ?? 0;
      state.cacheStats = await clearInstallCache();
      state.readmeCache = {};
      showToast(`已清理本地安装包、README 与签名缓存（释放约 ${beforeMb} MB）`);
    } catch (e) {
      showToast(`清理缓存失败：${String(e)}`);
    } finally {
      state.busyClearCache = false;
      requestRender();
    }
  });

  document.getElementById("btnCheckAppUpdate")?.addEventListener("click", () => {
    void checkForDesktopUpdate(false);
  });
  document.getElementById("btnInstallAppUpdate")?.addEventListener("click", () => {
    void downloadAndInstallDesktopUpdate();
  });
  document.getElementById("btnSettingsCopyDiag")?.addEventListener("click", () => {
    void copyDiagnosticForAi();
  });
  document.getElementById("btnSettingsExportDiag")?.addEventListener("click", () => {
    void exportDiagnosticMarkdown();
  });

  document.querySelectorAll<HTMLButtonElement>("[data-remove-known]").forEach((btn) => {
    btn.onclick = () => {
      const udid = btn.dataset.removeKnown || "";
      if (!udid) return;
      const model = state.knownDevices.find((k) => k.udid === udid)?.model || udid;
      openConfirmModal({
        title: "确认移除已记忆设备",
        message: `移除「${model}」将清除其历史无线地址与配对记录（不影响手机上的应用），重新连接时会自动重建档案。`,
        confirmLabel: "确认移除",
        danger: true,
        onConfirm: async () => {
          try {
            state.knownDevices = await removeKnownDevice(udid);
            requestRender();
            showToast("已移除该物理设备的历史记忆记录");
          } catch (e) {
            showToast(`移除设备失败：${String(e)}`);
          }
        },
      });
    };
  });
}
