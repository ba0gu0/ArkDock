import hapArt from "../../../mobile/entry/src/main/resources/base/media/hap_import.svg?inline";
import { t } from "../i18n";
import {
  detectDevices,
  launchInstalledApp,
  listLocalSignHistory,
  pickLocalFile,
  removeLocalSignHistory,
  revealInFinder,
  syncDeviceDebugApps,
  type DeviceInfo,
} from "../api";
import { runInspectLocalHap, triggerInstallCheck } from "../services/installFlow";
import { openConfirmModal, persistPreferences, requestRender, state } from "../state";
import { showToast } from "../ui/widgets";
import { escapeHtml, formatRelativeTime, suggestCoexistBundleName } from "../utils/format";

function renderStagedHapSection(loc: "zh" | "en"): string {
  const en = loc === "en";
  if (!state.localHapPath.trim()) {
    return `
      <button type="button" id="localHapDropzone"
        class="dropzone-compact ${state.dragHoverHap ? "dropzone-active" : ""}">
        <span class="dropzone-compact-left">
          <img class="dropzone-art" src="${hapArt}" alt="" width="120" height="80"/>
          <span>
            <span class="dropzone-title">
              ${t(loc, state.dragHoverHap ? "sign.release" : "sign.drop")}
            </span>
            <span class="dropzone-sub">${t(loc, "sign.inspect")}</span>
          </span>
        </span>
        <span class="btn btn-primary">${t(loc, "sign.choose")}</span>
      </button>
    `;
  }

  const origBundle = state.localInspected?.bundleName || "";
  const curCustom = state.localCustomBundle.trim();
  const lenMatches = !origBundle || curCustom.length === origBundle.length;

  return `
    <section class="localsign-staged-card ${state.dragHoverHap ? "dropzone-active" : ""}">
      <div style="display:flex;align-items:center;justify-content:space-between;gap:12px;">
        <div style="min-width:0;flex:1;">
          <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
            <span class="row-title">${escapeHtml(origBundle || state.localHapPath.split(/[\\/]/).pop() || (en ? "Local Package" : "本地安装包"))}</span>
            ${state.busyInspect
              ? `<span class="pill pill-blue">${en ? "Inspecting…" : "解析中…"}</span>`
              : state.localInspected
                ? `<span class="pill pill-green">v${escapeHtml(state.localInspected.versionName)} · ${en ? "Valid" : "校验通过"}</span>`
                : `<span class="pill pill-warn">${en ? "Pending" : "待解析"}</span>`}
            ${state.localInspected?.hasNativeSo ? `<span class="pill pill-muted">${en ? "Native .so · fs-verity" : "含 .so · fs-verity"}</span>` : ""}
          </div>
          <div class="row-sub mono" style="margin-top:3px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" title="${escapeHtml(state.localHapPath)}">
            ${state.localInspected?.fileSizeMb ? `${state.localInspected.fileSizeMb} MB · ` : ""}${escapeHtml(state.localHapPath)}
          </div>
        </div>
        <div style="display:flex;align-items:center;gap:6px;flex-shrink:0;">
          <button class="btn btn-secondary btn-sm" id="btnPickLocalHap" type="button">${en ? "Change…" : "更换文件…"}</button>
          <button class="drawer-close-btn" id="btnClearLocalHap" type="button" title="${en ? "Clear" : "清除当前选中"}" aria-label="${en ? "Clear" : "清除"}">×</button>
        </div>
      </div>

      ${state.localInspected?.permissions && state.localInspected.permissions.length > 0 ? `
        <div class="perm-block">
          <div class="perm-header">
            <span class="row-title">${en ? `Permissions & ACL Pre-check (${state.localInspected.permissions.length})` : `权限与受限 ACL 预检（共 ${state.localInspected.permissions.length} 项）`}</span>
            <div style="display:flex;gap:8px;font-size:11.5px;">
              ${(state.localInspected.autoAclList?.length || 0) > 0 ? `<span class="state-brand">AGC Auto ACL: ${state.localInspected.autoAclList?.length}</span>` : ""}
              ${(state.localInspected.manualAclList?.length || 0) > 0 ? `<span class="state-warn">${en ? "Manual ACL" : "需手工 ACL"}: ${state.localInspected.manualAclList?.length}</span>` : ""}
              ${(state.localInspected.autoAclList?.length || 0) === 0 && (state.localInspected.manualAclList?.length || 0) === 0 ? `<span class="state-ok">${en ? "No restricted ACL" : "无受限 ACL"}</span>` : ""}
            </div>
          </div>
          <div class="perm-chip-list">
            ${state.localInspected.permissions.map((p) => {
              const shortName = p.name.replace(/^ohos\.permission\./, "");
              const cls = p.level === "auto_acl" ? "perm-chip-auto" : p.level === "manual_acl" ? "perm-chip-manual" : "perm-chip-normal";
              const tag = p.level === "auto_acl" ? " · Auto ACL" : p.level === "manual_acl" ? (en ? " · Manual" : " · 需手工") : "";
              return `<span class="perm-chip ${cls}" title="${escapeHtml(p.name)}">${escapeHtml(shortName)}${tag}</span>`;
            }).join("")}
          </div>
        </div>
      ` : ""}

      <div class="localsign-staged-bar">
        <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;flex:1;min-width:220px;">
          <button class="switch ${state.localKeepOriginalBundle ? "on" : ""}" id="btnToggleKeepBundle" title="关闭后可改写目标包名实现多开共存"></button>
          <span style="font-size:12.5px;color:var(--text-2);">${en ? "Keep original bundle ID" : "保留原包名安装"}</span>
          ${!state.localKeepOriginalBundle ? `
            <input class="text-input mono" style="flex:1;min-width:170px;max-width:250px;height:30px;font-size:12px;" id="localCustomBundleInput" value="${escapeHtml(state.localCustomBundle)}" placeholder="${en ? "Same-length coexist bundle ID" : "例如 dev.arkdock.apq（等长共存包名）"}" />
            ${origBundle ? `<span id="localBundleLenBadge" class="mono ${lenMatches ? "state-ok" : "state-warn"}" style="font-size:11.5px;white-space:nowrap;">${curCustom.length}/${origBundle.length}</span>` : ""}
            ${origBundle ? `<button class="btn btn-ghost btn-sm" id="btnSuggestCoexistBundle" type="button" title="按原包名生成等长共存包名">${en ? "Suggest" : "建议名"}</button>` : ""}
          ` : ""}
        </div>
        <button class="btn btn-primary btn-sm" id="btnLocalSignAndInstall" ${state.busyInstall || state.busyInspect ? "disabled" : ""}>${state.busyInstall ? (en ? "Signing & Installing…" : "正在检查并推装…") : (en ? "Check & Sign Install" : "碰撞检查并重签推装")}</button>
      </div>
    </section>
  `;
}

function renderLocalHistorySection(loc: "zh" | "en", activeDevice: DeviceInfo | undefined): string {
  const en = loc === "en";
  const isInstalledStatus = (s: string): boolean =>
    s === "installed_same" || s === "installed_older" || s === "installed_newer" || s === "installed_diff";
  const installedCount = state.localSignHistory.filter((h) => isInstalledStatus(h.deviceStatus)).length;
  const notInstalledCount = state.localSignHistory.filter((h) => h.deviceStatus === "not_installed").length;
  const filtered = state.localSignHistory.filter((h) => {
    if (state.localHistoryFilter === "installed") {
      return isInstalledStatus(h.deviceStatus);
    }
    if (state.localHistoryFilter === "not_installed") {
      return h.deviceStatus === "not_installed";
    }
    return true;
  });

  const bodyHtml =
    state.localSignHistory.length === 0
      ? `<div class="empty-state-card">
          <div class="row-title">${t(loc, "sign.empty")}</div>
          <div class="row-sub">${t(loc, "sign.emptyGuide")}</div>
        </div>`
      : `
        <div class="store-quick-chips" style="margin-bottom:10px;">
          <button class="filter-chip ${state.localHistoryFilter === "all" ? "active" : ""}" data-local-hist-filter="all">全部 (${state.localSignHistory.length})</button>
          <button class="filter-chip ${state.localHistoryFilter === "installed" ? "active" : ""}" data-local-hist-filter="installed">当前设备已装 (${installedCount})</button>
          <button class="filter-chip ${state.localHistoryFilter === "not_installed" ? "active" : ""}" data-local-hist-filter="not_installed">未装到此设备 (${notInstalledCount})</button>
        </div>
        ${filtered.length === 0 ? `<div class="row-sub" style="padding:16px 0;text-align:center;">当前筛选条件下暂无记录</div>` : `
          <div class="row-list">
            ${filtered.map((h) => {
              const devVer = h.installedVersionOnDevice || h.versionName;
              const statusPill =
                h.deviceStatus === "installed_same"
                  ? `<span class="pill pill-green">已装 v${escapeHtml(devVer)}</span>`
                  : h.deviceStatus === "installed_newer"
                    ? `<span class="pill pill-green">设备已装更高版 v${escapeHtml(devVer)}</span>`
                    : h.deviceStatus === "installed_older" || h.deviceStatus === "installed_diff"
                      ? `<span class="pill pill-amber">可升级 v${escapeHtml(h.installedVersionOnDevice || "?")} → v${escapeHtml(h.versionName)}</span>`
                      : h.deviceStatus === "not_installed"
                        ? `<span class="pill pill-muted">当前设备未装</span>`
                        : `<span class="pill pill-muted">设备离线</span>`;
              const fileHint = h.sourceExists ? "源文件可用" : h.cacheExists ? "使用缓存副本" : "文件已失效";
              const canPush = h.sourceExists || h.cacheExists;
              const lanPushReady = Boolean(state.lanStatus?.peers.some((p) => p.hasLanPairKey));
              const isInstalledHere = isInstalledStatus(h.deviceStatus);
              const footprintHint =
                !isInstalledHere && h.installedDevices.length > 0
                  ? ` · 曾装于 ${h.installedDevices.slice(0, 2).map((d) => d.deviceModel).join("、")}${h.installedDevices.length > 2 ? ` 等 ${h.installedDevices.length} 台` : ""}`
                  : "";
              const subParts = [
                h.displayName !== h.signedBundleName ? h.signedBundleName : "",
                `${h.fileSizeMb.toFixed(1)} MB`,
                formatRelativeTime(h.lastSignedAt),
                fileHint,
              ].filter(Boolean);
              return `
                <div class="list-row">
                  <div style="min-width:0;flex:1;">
                    <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
                      <span class="row-title">${escapeHtml(h.displayName)}</span>
                      <span class="state-muted">本地 v${escapeHtml(h.versionName)}</span>
                      ${statusPill}
                      ${!h.keepOriginalBundle ? `<span class="pill pill-amber">共存版</span>` : ""}
                    </div>
                    <div class="row-sub mono" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" title="${escapeHtml(h.sourcePath || h.cachedHapPath)}">
                      ${escapeHtml(subParts.join(" · "))}${escapeHtml(footprintHint)}
                    </div>
                  </div>
                  <div style="display:flex;align-items:center;gap:6px;flex-shrink:0;">
                    ${h.deviceStatus === "installed_same" || h.deviceStatus === "installed_newer"
                      ? `<button class="btn btn-soft-green btn-sm" data-local-hist-launch="${escapeHtml(h.signedBundleName)}">启动</button>`
                      : h.deviceStatus === "installed_older" || h.deviceStatus === "installed_diff"
                        ? `<button class="btn btn-soft-amber btn-sm" data-local-hist-push="${escapeHtml(h.signedBundleName)}" ${canPush ? "" : "disabled"}>更新推装</button>`
                        : `<button class="btn btn-soft-brand btn-sm" data-local-hist-push="${escapeHtml(h.signedBundleName)}" ${canPush && (activeDevice?.connected || lanPushReady) ? "" : "disabled"}>${activeDevice?.connected ? "一键推装" : "推送到手机"}</button>`}
                    ${h.deviceStatus === "installed_same" && canPush ? `<button class="btn btn-secondary btn-sm" data-local-hist-push="${escapeHtml(h.signedBundleName)}">重装</button>` : ""}
                    ${canPush ? `<button class="btn btn-secondary btn-sm" data-local-hist-load="${escapeHtml(h.signedBundleName)}" title="载入到上方重新查看权限或修改包名">${en ? "Load" : "载入"}</button>` : ""}
                    ${canPush ? `<button class="btn btn-secondary btn-sm" data-local-hist-reveal="${escapeHtml(h.signedBundleName)}" title="在文件管理器中定位安装包">${en ? "Reveal" : "定位"}</button>` : ""}
                    <button class="btn btn-ghost-danger btn-sm" data-local-hist-del="${escapeHtml(h.signedBundleName)}">${en ? "Delete" : "删除"}</button>
                  </div>
                </div>
              `;
            }).join("")}
          </div>
        `}
      `;

  return `
    <section class="panel localsign-history-panel">
      <div class="panel-head">
        <div style="min-width:0;">
          <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
            <h2 class="panel-title">${en ? "Local Sign History" : "本地自签历史"}</h2>
            <span class="panel-meta">${activeDevice?.connected ? `${en ? "Device" : "当前设备"}：${escapeHtml(activeDevice.model)}` : (state.lanStatus?.peers.some((p) => p.hasLanPairKey) ? (en ? "LAN phone online · push to phone" : "局域网手机在线 · 将自动推送至手机自签列表") : (en ? "No device connected" : "当前未连接设备"))}</span>
          </div>
        </div>
        <div style="display:flex;align-items:center;gap:8px;flex-shrink:0;">
          <button class="btn btn-ghost btn-sm" data-jump-tab="renew">${en ? "All Device Apps →" : `全部已装 (${state.managed.length}) →`}</button>
          <button class="btn btn-secondary btn-sm" id="btnRefreshLocalHistory" ${state.busyLocalHistory ? "disabled" : ""}>${state.busyLocalHistory ? (en ? "Refreshing…" : "刷新中…") : (en ? "Refresh Comparison" : "刷新设备比对")}</button>
        </div>
      </div>
      ${bodyHtml}
    </section>
  `;
}

export function renderLocalSignTab(loc: "zh" | "en", activeDevice: DeviceInfo | undefined): string {
  return `
    <div class="localsign-layout">
      ${renderStagedHapSection(loc)}
      ${renderLocalHistorySection(loc, activeDevice)}
    </div>
  `;
}

export function bindLocalSignEvents(): void {
  const openHapPicker = async () => {
    const picked = await pickLocalFile("选择本地鸿蒙安装包 (.hap)", ["hap"]);
    if (picked) {
      await runInspectLocalHap(picked);
    }
  };

  const dropzone = document.getElementById("localHapDropzone");
  dropzone?.addEventListener("click", () => {
    void openHapPicker();
  });

  document.getElementById("btnPickLocalHap")?.addEventListener("click", (e) => {
    e.stopPropagation();
    void openHapPicker();
  });

  document.getElementById("btnClearLocalHap")?.addEventListener("click", () => {
    state.localHapPath = "";
    state.localInspected = null;
    requestRender();
  });

  document.getElementById("btnToggleKeepBundle")?.addEventListener("click", () => {
    state.localKeepOriginalBundle = !state.localKeepOriginalBundle;
    persistPreferences();
    requestRender();
  });

  const customBundleEl = document.getElementById("localCustomBundleInput") as HTMLInputElement | null;
  customBundleEl?.addEventListener("input", (e) => {
    state.localCustomBundle = (e.target as HTMLInputElement).value;
    const badge = document.getElementById("localBundleLenBadge");
    const orig = state.localInspected?.bundleName || "";
    if (badge && orig) {
      const curLen = state.localCustomBundle.trim().length;
      badge.textContent = `${curLen}/${orig.length}`;
      badge.className = `mono ${curLen === orig.length ? "state-ok" : "state-warn"}`;
    }
  });
  customBundleEl?.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      document.getElementById("btnLocalSignAndInstall")?.click();
    }
  });

  document.getElementById("btnSuggestCoexistBundle")?.addEventListener("click", () => {
    const orig = state.localInspected?.bundleName;
    if (!orig) return;
    state.localCustomBundle = suggestCoexistBundleName(orig);
    requestRender();
  });

  document.getElementById("btnLocalSignAndInstall")?.addEventListener("click", async () => {
    const hapPath = state.localHapPath.trim();
    const basePkg = state.localInspected?.bundleName || "dev.arkdock.app";
    const targetPkg = state.localKeepOriginalBundle
      ? basePkg
      : state.localCustomBundle.trim() || suggestCoexistBundleName(basePkg);
    if (!state.localKeepOriginalBundle && state.localInspected?.bundleName) {
      if (!/^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$/.test(targetPkg) || targetPkg.length < 7 || targetPkg.length > 128) {
        showToast(`包名格式无效：${targetPkg}（需以字母开头，仅含字母/数字/下划线与点，长度 7~128）`);
        return;
      }
      if (targetPkg !== basePkg && targetPkg.length !== basePkg.length) {
        showToast(
          `共存改包名长度需与原包名一致（原 ${basePkg.length} 字符，当前 ${targetPkg.length} 字符），否则 .abc 字节码无法原地修补会导致启动白屏`
        );
        return;
      }
    }
    await triggerInstallCheck(targetPkg, {
      displayName:
        state.localInspected?.bundleName === "dev.arkdock.app" || basePkg === "dev.arkdock.app"
          ? "方舟坞 ArkDock"
          : basePkg,
      sourceType: "本地自签",
      versionName: state.localInspected?.versionName || "2.0.0",
      localHapPath: hapPath,
      keepOriginalBundle: state.localKeepOriginalBundle,
    });
  });

  document.getElementById("btnRefreshLocalHistory")?.addEventListener("click", async () => {
    if (state.busyLocalHistory) return;
    state.busyLocalHistory = true;
    requestRender();
    try {
      const devs = await detectDevices(true);
      state.devices = devs;
      if (devs.length > 0 && !devs.some((d) => d.udid === state.selectedUdid)) {
        state.selectedUdid = devs[0].udid;
      }
      const targetUdid = state.selectedUdid || undefined;
      const online = devs.some((d) => d.connected);
      if (online) {
        const [syncRes, hist] = await Promise.all([
          syncDeviceDebugApps(targetUdid),
          listLocalSignHistory(targetUdid),
        ]);
        state.managed = syncRes.apps;
        state.localSignHistory = hist;
        showToast(
          `已刷新比对：本地自签历史 ${hist.length} 条 · 设备全部自签应用 ${syncRes.apps.length} 个`
        );
      } else {
        state.localSignHistory = await listLocalSignHistory(targetUdid);
        showToast(`当前未检测到在线设备，已刷新本地自签历史（共 ${state.localSignHistory.length} 条）`);
      }
    } catch (e) {
      showToast(`刷新失败：${String(e)}`);
    } finally {
      state.busyLocalHistory = false;
      requestRender();
    }
  });

  document.querySelectorAll<HTMLButtonElement>("[data-local-hist-filter]").forEach((btn) => {
    btn.onclick = () => {
      state.localHistoryFilter = (btn.dataset.localHistFilter as typeof state.localHistoryFilter) || "all";
      requestRender();
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-local-hist-launch]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.localHistLaunch || "";
      if (!pkg) return;
      try {
        const msg = await launchInstalledApp(pkg, state.selectedUdid || undefined);
        showToast(msg);
      } catch (e) {
        showToast(`启动失败：${String(e)}`);
      }
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-local-hist-push]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.localHistPush || "";
      const item = state.localSignHistory.find((h) => h.signedBundleName === pkg);
      if (!item) return;
      const hapPath = item.sourceExists ? item.sourcePath : item.cachedHapPath;
      if (!hapPath) {
        showToast("源文件与缓存副本均已不存在，请重新选择 .hap");
        return;
      }
      await triggerInstallCheck(item.signedBundleName, {
        displayName: item.displayName,
        sourceType: "本地自签",
        versionName: item.versionName,
        sizeMb: item.fileSizeMb,
        localHapPath: hapPath,
        keepOriginalBundle: item.keepOriginalBundle,
      });
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-local-hist-load]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.localHistLoad || "";
      const item = state.localSignHistory.find((h) => h.signedBundleName === pkg);
      if (!item) return;
      const hapPath = item.sourceExists ? item.sourcePath : item.cachedHapPath;
      if (!hapPath) return;
      state.localKeepOriginalBundle = item.keepOriginalBundle;
      state.localCustomBundle = item.signedBundleName;
      await runInspectLocalHap(hapPath, { preserveCustomBundle: true });
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-local-hist-reveal]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.localHistReveal || "";
      const item = state.localSignHistory.find((h) => h.signedBundleName === pkg);
      if (!item) return;
      const targetPath = item.sourceExists ? item.sourcePath : item.cachedHapPath;
      if (!targetPath) return;
      try {
        await revealInFinder(targetPath);
      } catch (e) {
        showToast(`无法在文件管理器中定位：${String(e)}`);
      }
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-local-hist-del]").forEach((btn) => {
    btn.onclick = () => {
      const pkg = btn.dataset.localHistDel || "";
      if (!pkg) return;
      openConfirmModal({
        title: "确认删除本地自签历史",
        message: `删除 ${pkg} 的本地自签历史记录（不会卸载手机上的应用，也不删除原始 .hap 文件）。`,
        confirmLabel: "确认删除",
        danger: true,
        onConfirm: async () => {
          try {
            state.localSignHistory = await removeLocalSignHistory(pkg, state.selectedUdid || undefined);
            showToast(`已删除 ${pkg} 的本地自签历史记录`);
            requestRender();
          } catch (e) {
            showToast(`删除失败：${String(e)}`);
          }
        },
      });
    };
  });
}
