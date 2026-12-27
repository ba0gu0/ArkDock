import { t } from "../i18n";
import {
  batchRenewApps,
  detectDevices,
  getBundledMobileInfo,
  listManagedApps,
  removeManagedApp,
  renewSingleApp,
  syncDeviceDebugApps,
  syncLatestMobileHap,
  toggleAutoRenew,
  type DeviceInfo,
  type ManagedAppRecord,
} from "../api";
import { executeInstallPipeline, getOnlinePairedLanPeer, triggerInstallCheck } from "../services/installFlow";
import { canUpdate } from "../services/storeStatus";
import { getActiveDevice, openConfirmModal, requestRender, state } from "../state";
import { setTaskStatus, showToast } from "../ui/widgets";
import { escapeHtml, isAppDownloadable } from "../utils/format";

function isAppExpired(m: ManagedAppRecord): boolean {
  return m.status === "expired" || m.daysLeft <= 0;
}

function isAppSoon(m: ManagedAppRecord): boolean {
  return !isAppExpired(m) && (m.status === "soon" || m.daysLeft <= 7);
}

function sourcePillClass(sourceType: string, isSelf: boolean): string {
  if (isSelf || sourceType === "本体") return "pill-blue";
  if (sourceType.includes("商店")) return "pill-green";
  if (sourceType.includes("设备")) return "pill-amber";
  return "pill-muted";
}

export function renderRenewTab(
  loc: "zh" | "en",
  activeDevice: DeviceInfo | undefined,
  soonCount: number,
  expiredCount: number,
  totalCacheMb: string
): string {
  const en = loc === "en";
  const online = Boolean(activeDevice?.connected);
  const maxDays = state.certValidDays > 0 ? state.certValidDays : (state.realName ? 365 : 14);
  const autoOnCount = state.managed.filter((m) => m.autoRenew).length;
  const autoOffCount = state.managed.length - autoOnCount;
  const cachedCount = state.managed.filter((m) => m.cacheMb > 0).length;
  const dueTotal = soonCount + expiredCount;
  const dueAutoCount = state.managed.filter(
    (m) => m.autoRenew && (isAppSoon(m) || isAppExpired(m))
  ).length;

  const filtered = state.managed.filter((m) => {
    if (state.renewFilter === "due") return isAppSoon(m) || isAppExpired(m);
    if (state.renewFilter === "auto_off") return !m.autoRenew;
    return true;
  });

  const batchDisabled =
    !online || state.busyRenew || state.managed.length === 0 || dueAutoCount === 0;
  const batchLabel = state.busyRenew
    ? (en ? "Renewing…" : "正在批量续签…")
    : !online
      ? (en ? "Batch Renew Due" : "一键批量续签")
      : dueAutoCount > 0
        ? (en ? `Renew Due (${dueAutoCount})` : `一键续签 (${dueAutoCount})`)
        : (en ? "No Due Apps" : "暂无临期项");
  const batchTitle = !online
    ? (en ? "Connect an online device first" : "请先连接在线设备（USB 或无线调试）")
    : dueAutoCount === 0
      ? (en
        ? "All auto-renew apps have >7 days left; use row Renew to resign early"
        : "当前开启自动续签的应用余量均大于 7 天；如需提前重签请点击对应行「立即续签」")
      : (en ? "Resign all due apps (ArkDock self last)" : "批量重签全部临期或已过期应用（本体置底最后执行）");

  const ledgerMeta = activeDevice
    ? `${escapeHtml(activeDevice.model)} · ${activeDevice.shortUdid} · ${state.realName ? (en ? `Verified ${maxDays}d track` : `实名 ${maxDays} 天轨道`) : (en ? `Short ${maxDays}d track` : `短周期 ${maxDays} 天轨道`)}`
    : (en ? "Offline Cache Ledger (Default) · Connect device to sync live status" : "离线缓存账本（默认）· 连接设备后自动同步在机状态");

  return `
    ${!online ? `
      <div class="offline-warning-banner">
        <span>${en ? "No online device detected. Connect your HarmonyOS device via USB or Wi-Fi debug to sync and renew." : "当前未检测到在线设备，连接手机（USB 或无线调试）后即可实时同步并执行续签。"}</span>
        <button class="btn btn-secondary btn-sm" data-jump-tab="bootstrap">${en ? "Connect Device" : "前往连接设备"}</button>
      </div>
    ` : ""}
    <div class="metrics-4">
      <button type="button" class="metric-card metric-card-btn ${state.renewFilter === "all" ? "active" : ""}" data-renew-filter="all">
        <div class="metric-label">${en ? "Managed Apps" : "已托管应用"}</div>
        <div class="metric-val">${state.managed.length}</div>
        <div class="metric-sub">${en ? `${autoOnCount} auto-renew enabled` : `已开启自动续签 ${autoOnCount} 项`}</div>
      </button>
      <button type="button" class="metric-card metric-card-btn ${state.renewFilter === "due" ? "active" : ""}" data-renew-filter="due">
        <div class="metric-label">${en ? "Expiring Soon (≤7d)" : "即将过期 (≤7 天)"}</div>
        <div class="metric-val" style="color:${soonCount > 0 ? "var(--amber)" : "var(--text-2)"};">${soonCount}</div>
        <div class="metric-sub">${en ? "Auto-included within 7 days" : "到期前 7 天自动纳入批量"}</div>
      </button>
      <button type="button" class="metric-card metric-card-btn" data-renew-filter="due">
        <div class="metric-label">${en ? "Expired" : "已过期"}</div>
        <div class="metric-val" style="color:${expiredCount > 0 ? "var(--red)" : "var(--text-2)"};">${expiredCount}</div>
        <div class="metric-sub">${en ? "Resign required to launch" : "需重签后方可继续打开"}</div>
      </button>
      <div class="metric-card">
        <div class="metric-label">${en ? "Renew Cache" : "续签缓存"}</div>
        <div class="metric-val">${totalCacheMb} MB</div>
        <div class="metric-sub">${en ? `${cachedCount}/${state.managed.length} local .hap cached` : `已缓存 ${cachedCount} / ${state.managed.length} 个本地包`}</div>
      </div>
    </div>
    <section class="panel">
      <div class="panel-head">
        <div style="min-width:0;">
          <h2 class="panel-title">${en ? "Managed Apps on Device" : "当前设备托管应用清单"}</h2>
          <div class="row-sub mono" style="margin-top:2px;">${ledgerMeta}</div>
        </div>
        <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;flex-shrink:0;">
          <button class="btn btn-secondary btn-sm" id="btnScanDebugApps" ${state.busyScanDebugApps || !online ? "disabled" : ""} title="${online ? (en ? "Scan debug/self-signed apps installed on device" : "扫描当前手机上所有已安装的调试/自签应用并纳入托管清单") : (en ? "Connect an online device first" : "请先连接在线设备")}">
            ${state.busyScanDebugApps ? (en ? "Scanning…" : "扫描中…") : (en ? "Scan Debug Apps" : "扫描已装自签应用")}
          </button>
          <button class="btn btn-secondary btn-sm" id="btnRefreshManaged" ${state.busyRefresh ? "disabled" : ""}>${state.busyRefresh ? (en ? "Refreshing…" : "刷新中…") : (en ? "Refresh Status" : "刷新设备状态")}</button>
          <button class="btn ${dueAutoCount > 0 ? "btn-soft-amber" : "btn-secondary"} btn-sm" id="btnBatchRenew" ${batchDisabled ? "disabled" : ""} title="${escapeHtml(batchTitle)}">
            ${batchLabel}
          </button>
        </div>
      </div>
      ${state.managed.length > 0 ? `
        <div class="renew-subbar">
          <div class="segmented" role="tablist">
            <button class="seg-item ${state.renewFilter === "all" ? "active" : ""}" data-renew-filter="all">${en ? "All" : "全部"} (${state.managed.length})</button>
            <button class="seg-item ${state.renewFilter === "due" ? "active" : ""}" data-renew-filter="due">${en ? "Due / Expired" : "临期与过期"} (${dueTotal})</button>
            <button class="seg-item ${state.renewFilter === "auto_off" ? "active" : ""}" data-renew-filter="auto_off">${en ? "Auto Off" : "已关自动"} (${autoOffCount})</button>
          </div>
          <span class="row-sub">${en ? "Order: regular apps first, ArkDock self last" : "批量续签顺序：普通应用优先，方舟坞本体置底执行"}</span>
        </div>
      ` : ""}
      ${state.managed.length === 0 ? `
        <div class="empty-state-card">
          <div class="panel-title">${en ? "No managed self-signed apps yet" : "当前设备暂无托管自签应用"}</div>
          <div class="row-sub">${en ? "Apps installed via Store or Local Sign are tracked here for signature expiry monitoring and one-click renewal." : "通过开源商店或本地自签安装的应用会自动登记到此处，方便统一监控到期时间与续签。"}</div>
          <div style="display:flex;gap:8px;margin-top:8px;">
            <button class="btn btn-soft-brand btn-sm" data-jump-tab="store">${en ? "Open Store" : "前往开源商店"}</button>
            <button class="btn btn-secondary btn-sm" data-jump-tab="localsign">${en ? "Local Sign" : "前往本地自签"}</button>
          </div>
        </div>
      ` : filtered.length === 0 ? `
        <div class="empty-state-card" style="padding:28px 20px;">
          <div class="panel-title" style="font-size:14px;">${state.renewFilter === "due" ? (en ? "All managed apps are healthy" : "暂无临期或已过期应用") : (en ? "All managed apps have auto-renew enabled" : "暂无关闭自动续签的应用")}</div>
          <div class="row-sub">${en ? "Switch back to All to inspect every tracked app." : "当前筛选条件下没有匹配记录，可切换回「全部」查看完整托管清单。"}</div>
          <button class="btn btn-secondary btn-sm" data-renew-filter="all" style="margin-top:6px;">${en ? "Show All" : "查看全部"}</button>
        </div>
      ` : `
        <div class="renew-table-head">
          <span>${en ? "App & Package" : "应用与包名"}</span>
          <span>${en ? "Signature Left" : "签名余量"}</span>
          <span class="renew-col-center">${en ? "Renew" : "单次续签"}</span>
          <span class="renew-col-center">${en ? "Ledger" : "托管"}</span>
          <span class="renew-col-center">${en ? "Auto" : "自动续签"}</span>
        </div>
        <div class="row-list">
          ${filtered.map((m) => {
            const isSelf = m.status === "self" || m.bundleName === "dev.arkdock.app";
            const expired = isAppExpired(m);
            const soon = isAppSoon(m);
            const pct = expired ? 0 : Math.min(100, Math.max(6, Math.round((m.daysLeft / maxDays) * 100)));
            const barCls = expired ? "red" : soon ? "amber" : "green";
            const singleBusy = state.busySingleRenew === m.bundleName;
            const singleDisabled = !online || Boolean(state.busySingleRenew) || state.busyRenew;
            const storeMatch = state.apps.find((a) => a.originalBundleName === m.bundleName && isAppDownloadable(a));
            const storeUpdatable = storeMatch ? canUpdate(storeMatch) : false;
            const canPushUpdate = online || Boolean(getOnlinePairedLanPeer(activeDevice?.udid));
            const updateBtnHtml = isSelf
              ? `<button class="btn btn-soft-brand btn-sm" data-update-managed="dev.arkdock.app" ${!canPushUpdate || state.busyInstall || state.busyBootstrap ? "disabled" : ""} title="${en ? "Install or push latest ArkDock mobile build" : "拉取并更新最新版方舟坞到手机（调试直装 / 局域网降级推送）"}">${en ? "Update App" : "更新新版"}</button>`
              : storeMatch
                ? `<button class="btn ${storeUpdatable ? "btn-soft-amber" : "btn-secondary"} btn-sm" data-update-managed="${escapeHtml(m.bundleName)}" ${!canPushUpdate || state.busyInstall ? "disabled" : ""} title="${en ? "Download and update to latest store release" : "拉取商店最新版本并更新到手机（调试直装 / 局域网降级推送）"}">${storeUpdatable ? (en ? `Update v${escapeHtml((storeMatch.latestVersion || "").replace(/^v/i, ""))}` : `升级 v${escapeHtml((storeMatch.latestVersion || "").replace(/^v/i, ""))}`) : (en ? "Update Latest" : "更新最新")}</button>`
                : "";
            const cacheMeta = m.cacheMb > 0
              ? `${m.cacheMb.toFixed(1)} MB ${en ? "cached" : "缓存"}`
              : `<span class="state-warn">${en ? "No local .hap cache" : "未缓存本地 .hap"}</span>`;
            return `
            <div class="list-row renew-row">
              <div style="min-width:0;">
                <div class="row-title" style="display:flex;align-items:center;gap:8px;min-width:0;">
                  <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(m.displayName)}</span>
                  <span class="pill ${sourcePillClass(m.sourceType, isSelf)}" style="flex-shrink:0;">${escapeHtml(m.sourceType)}</span>
                </div>
                <div class="row-sub mono row-sub-ellipsis" title="${escapeHtml(m.bundleName)}">
                  ${escapeHtml(m.bundleName)} · v${escapeHtml(m.versionName)} · ${cacheMeta}
                </div>
              </div>
              <div class="renew-bar-wrap">
                <div style="display:flex;justify-content:space-between;font-size:11.5px;">
                  <span class="${expired ? "state-err" : soon ? "state-warn" : "state-ok"}">
                    ${expired ? (en ? "Expired" : "已过期") : (en ? `${m.daysLeft}d left` : `剩 ${m.daysLeft} 天`)}
                  </span>
                  <span class="row-sub">${pct}%</span>
                </div>
                <div class="bar-track"><div class="bar-fill ${barCls}" style="width:${pct}%;"></div></div>
              </div>
              <div class="renew-col-center" style="display:flex;gap:6px;justify-content:center;flex-wrap:wrap;">
                ${updateBtnHtml}
                <button class="btn ${expired || soon ? "btn-soft-amber" : "btn-secondary"} btn-sm renew-action-btn" data-single-renew="${escapeHtml(m.bundleName)}" ${singleDisabled ? "disabled" : ""} title="${online ? (en ? "Resign and reinstall this app now" : "立即重签并覆盖安装此应用") : (en ? "Connect an online device first" : "请先连接在线设备")}">
                  ${singleBusy ? (en ? "Renewing…" : "续签中…") : (en ? "Renew" : "立即续签")}
                </button>
              </div>
              <div class="renew-col-center">
                ${isSelf
                  ? `<span class="pill pill-muted renew-self-lock" title="${en ? "ArkDock app is protected from removal" : "方舟坞本体受保护，不可从托管清单移除"}">${en ? "Locked" : "受保护"}</span>`
                  : `<button class="btn btn-ghost-danger btn-sm renew-remove-btn" data-remove-managed="${escapeHtml(m.bundleName)}" ${state.busyRemoveManaged === m.bundleName ? "disabled" : ""}>${en ? "Remove" : "移除"}</button>`}
              </div>
              <div class="renew-col-center">
                <span class="renew-auto-label">${t(loc, "renew.auto")}</span>
                <button role="switch" aria-checked="${m.autoRenew}" class="switch ${m.autoRenew ? "on" : ""}" data-toggle-renew="${escapeHtml(m.bundleName)}" aria-label="${en ? "Toggle auto-renew" : "切换自动续签"}" title="${m.autoRenew ? (en ? "Auto-renew enabled" : "已开启自动续签，点击关闭") : (en ? "Auto-renew disabled" : "已关闭自动续签，点击开启")}"></button>
              </div>
            </div>
          `;
          }).join("")}
        </div>
      `}
    </section>
  `;
}

export function bindRenewEvents(): void {
  document.querySelectorAll<HTMLElement>("[data-renew-filter]").forEach((el) => {
    el.addEventListener("click", () => {
      const next = el.dataset.renewFilter as "all" | "due" | "auto_off" | undefined;
      if (next && state.renewFilter !== next) {
        state.renewFilter = next;
        requestRender();
      }
    });
  });

  document.querySelectorAll<HTMLButtonElement>("[data-toggle-renew]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.toggleRenew || "";
      if (!pkg) return;
      try {
        state.managed = await toggleAutoRenew(pkg, state.selectedUdid || undefined);
        requestRender();
        showToast(`已更新 ${pkg} 自动续签状态`);
      } catch (e) {
        showToast(`更新自动续签状态失败：${String(e)}`);
      }
    };
  });

  document.getElementById("btnScanDebugApps")?.addEventListener("click", async () => {
    if (state.busyScanDebugApps) return;
    state.busyScanDebugApps = true;
    requestRender();
    try {
      const res = await syncDeviceDebugApps(state.selectedUdid || undefined);
      state.managed = res.apps;
      showToast(
        res.newlyAdded > 0
          ? `已扫描设备自签应用：共发现 ${res.scannedTotal} 个，新纳入托管 ${res.newlyAdded} 个`
          : `已扫描设备自签应用：共发现 ${res.scannedTotal} 个，均已在托管清单中`
      );
    } catch (e) {
      showToast(`扫描设备自签应用失败：${String(e)}`);
    } finally {
      state.busyScanDebugApps = false;
      requestRender();
    }
  });

  document.getElementById("btnRefreshManaged")?.addEventListener("click", async () => {
    if (state.busyRefresh) return;
    state.busyRefresh = true;
    requestRender();
    try {
      const devs = await detectDevices(true);
      state.devices = devs;
      if (devs.length > 0 && !devs.some((d) => d.udid === state.selectedUdid)) {
        state.selectedUdid = devs[0].udid;
      }
      const targetUdid = state.selectedUdid || undefined;
      if (devs.some((d) => d.connected)) {
        const res = await syncDeviceDebugApps(targetUdid);
        state.managed = res.apps;
        showToast(
          res.newlyAdded > 0
            ? `已全量扫描并同步在线设备：共 ${state.managed.length} 项自签应用（新纳入 ${res.newlyAdded} 项）`
            : `已全量同步在线设备自签应用（共 ${state.managed.length} 项）`
        );
      } else {
        state.managed = await listManagedApps(targetUdid);
        showToast(`当前未检测到在线设备，已刷新离线账本（共 ${state.managed.length} 项）`);
      }
    } catch (e) {
      showToast(`刷新设备状态失败：${String(e)}`);
    } finally {
      state.busyRefresh = false;
      requestRender();
    }
  });

  document.querySelectorAll<HTMLButtonElement>("[data-update-managed]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.updateManaged || "";
      if (!pkg || state.busyInstall) return;
      if (pkg === "dev.arkdock.app") {
        try {
          const res = await Promise.race([
            syncLatestMobileHap(undefined, false),
            new Promise<null>((resolve) => window.setTimeout(() => resolve(null), 3500)),
          ]);
          if (res && (res.status === "updated" || res.status === "up_to_date")) {
            state.bundledMobile = await getBundledMobileInfo();
          }
        } catch {
          // 离线时使用本地内置/已缓存最新包
        }
        const active = getActiveDevice();
        const lanPeer = !active?.connected ? getOnlinePairedLanPeer(state.selectedUdid || undefined) : null;
        await executeInstallPipeline({
          bundleName: "dev.arkdock.app",
          displayName: "方舟坞 ArkDock",
          sourceType: active?.connected ? "ArkDock 官方更新" : "电脑端同步推送",
          versionName: state.bundledMobile.versionName || "2.0.0",
          keepOriginalBundle: true,
          targetUdid: active?.connected ? active.udid : lanPeer?.deviceUdid,
          preferLanPush: !active?.connected,
        });
        return;
      }
      await triggerInstallCheck(pkg, { forceFreshDownload: true });
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-single-renew]").forEach((btn) => {
    btn.onclick = async () => {
      const pkg = btn.dataset.singleRenew || "";
      if (!pkg || state.busySingleRenew) return;
      state.busySingleRenew = pkg;
      requestRender();
      try {
        const renewedDays = state.certValidDays > 0 ? state.certValidDays : (state.realName ? 365 : 14);
        state.managed = await renewSingleApp(state.realName, pkg, state.selectedUdid || undefined);
        showToast(`已完成 ${pkg} 续签（${renewedDays} 天）`);
      } catch (e) {
        showToast(`续签失败：${String(e)}`);
      } finally {
        state.busySingleRenew = "";
        requestRender();
      }
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-remove-managed]").forEach((btn) => {
    btn.onclick = () => {
      const pkg = btn.dataset.removeManaged || "";
      if (!pkg || state.busyRemoveManaged) return;
      const appName = state.managed.find((m) => m.bundleName === pkg)?.displayName || pkg;
      openConfirmModal({
        title: "确认从托管清单移除",
        message: `仅从续签监控清单移除「${appName} (${pkg})」，不会卸载手机上已安装的应用。`,
        confirmLabel: "确认移除",
        danger: true,
        onConfirm: async () => {
          state.busyRemoveManaged = pkg;
          requestRender();
          try {
            state.managed = await removeManagedApp(pkg, state.selectedUdid || undefined);
            showToast(`已从托管账本移除 ${pkg}`);
          } catch (e) {
            showToast(`移除失败：${String(e)}`);
          } finally {
            state.busyRemoveManaged = "";
            requestRender();
          }
        },
      });
    };
  });

  document.getElementById("btnBatchRenew")?.addEventListener("click", async () => {
    if (state.busyRenew) return;
    state.busyRenew = true;
    setTaskStatus("批量续签中…", "普通 App 优先，ArkDock 本体置底", 55, false);
    requestRender();
    try {
      const res = await batchRenewApps(state.realName, state.selectedUdid || undefined);
      state.managed = res.apps;
      if (res.renewedCount > 0) {
        setTaskStatus("批量续签完成", `已重签 ${res.renewedCount} 项 · ${res.targetDays} 天`, 100, true);
      } else {
        setTaskStatus("无需批量续签", "当前无临期或过期项", 100, true);
      }
      showToast(res.message);
    } catch (e) {
      setTaskStatus("批量续签未完成", String(e).slice(0, 32), 100, false);
      showToast(`续签失败：${String(e)}`);
    } finally {
      state.busyRenew = false;
      requestRender();
    }
  });
}
