import { canUpdate, storeCheckSummary, storeStatusPill } from "../services/storeStatus";
import { listManagedApps, listRepos, refreshStoreSources } from "../api";
import { resolveLocale, t } from "../i18n";
import { triggerInstallCheck } from "../services/installFlow";
import { requestRender, state } from "../state";
import { uiIconSvg } from "../ui/icons";
import { renderCustomSelect, setTaskStatus, showToast } from "../ui/widgets";
import {
  appIconGradient,
  compatLabel,
  compatTooltip,
  escapeHtml,
  formatMb,
  isAppDownloadable,
} from "../utils/format";

function getDetectedCategories(): Array<{ name: string; count: number }> {
  const counts = new Map<string, number>();
  for (const app of state.apps) {
    const cat = (app.category || "未分类").trim() || "未分类";
    counts.set(cat, (counts.get(cat) || 0) + 1);
  }
  return Array.from(counts.entries()).map(([name, count]) => ({ name, count }));
}

export function renderStoreGridHtml(): string {
  const loc = resolveLocale(state.localePref);
  const filteredApps = state.apps.filter((a) => {
    const appCat = (a.category || "未分类").trim() || "未分类";
    const matchCompat = state.compatFilter === "all" || a.signCompatibility === state.compatFilter;
    const matchCategory = state.storeCategoryFilter === "all" || appCat === state.storeCategoryFilter;
    const matchQuick =
      state.storeQuickFilter === "all" ||
      (state.storeQuickFilter === "ready" && isAppDownloadable(a)) ||
      (state.storeQuickFilter === "installed" && Boolean(a.installedOnDevice)) ||
      (state.storeQuickFilter === "updatable" && canUpdate(a));
    const matchRepo =
      state.storeRepoFilter === "all" ||
      (a.repoUrl || a.repoName || "") === state.storeRepoFilter;
    const kw = state.searchKw.trim().toLowerCase();
    const matchKw =
      !kw ||
      a.name.toLowerCase().includes(kw) ||
      a.originalBundleName.toLowerCase().includes(kw) ||
      a.summary.toLowerCase().includes(kw) ||
      appCat.toLowerCase().includes(kw) ||
      (a.sourceKind || "").toLowerCase().includes(kw) ||
      (a.repoName || "").toLowerCase().includes(kw);
    return matchCompat && matchCategory && matchQuick && matchRepo && matchKw;
  });

  if (filteredApps.length === 0) {
    const empty = state.apps.length === 0;
    return `
      <div class="empty-state-card">
        <div class="panel-title">${t(loc, empty ? "store.noSource" : "store.noResults")}</div>
        <button class="btn btn-soft-brand" id="btnResetStoreFilter">
          ${t(loc, empty ? "store.connect" : "store.reset")}
        </button>
      </div>`;
  }

  return filteredApps
    .map((a) => {
      const downloadable = isAppDownloadable(a);
      const displayVer = a.latestVersion
        ? a.latestVersion.startsWith("v") || a.latestVersion.startsWith("V")
          ? a.latestVersion
          : `v${a.latestVersion}`
        : `v${a.versionName}`;
      const sourceBadge = downloadable ? a.sourceKind || "JSON 清单" : "示例模板（待配源）";
      const badgeCls = !downloadable
        ? "pill-muted"
        : a.probeLevel === "L1"
          ? "pill-blue"
          : a.probeLevel === "L3"
            ? "pill-amber"
            : "pill-muted";
      const statusPill = a.installedOnDevice || a.checkStatus === "error"
        ? storeStatusPill(a, loc) : "";
      const updating = canUpdate(a);
      const actionLabel = t(loc, !downloadable ? "store.unconfigured"
        : updating ? "store.update" : a.installedOnDevice ? "store.reinstall" : "store.install");
      const actionBtnCls = !downloadable || (a.installedOnDevice && !updating)
        ? "btn btn-secondary btn-sm"
        : updating ? "btn btn-soft-amber btn-sm" : "btn btn-soft-brand btn-sm";
      return `
        <div class="app-card ${downloadable ? "" : "app-card-placeholder"}" data-open-drawer="${escapeHtml(a.id)}"
          tabindex="0" aria-label="${escapeHtml(a.name)}" aria-haspopup="dialog">
          <div class="app-head">
            <div class="app-monogram" style="background:${appIconGradient(a.id)}">${escapeHtml(a.name.slice(0, 2).toUpperCase())}</div>
            <div style="min-width:0;flex:1;">
              <div style="display:flex;align-items:center;gap:5px;flex-wrap:wrap;">
                <span class="panel-title" style="font-size:13px;line-height:1.25;">${escapeHtml(a.name)}</span>
                <span class="state-muted" style="font-size:11.5px;">${escapeHtml(displayVer)}</span>
                ${statusPill}
              </div>
              <div class="row-sub mono" style="font-size:11px;margin-top:1px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(a.originalBundleName)}</div>
            </div>
          </div>
          <div class="app-summary">${escapeHtml(a.summary)}</div>
          <div style="display:flex;align-items:center;gap:5px;flex-wrap:wrap;">
            ${a.category ? `<span class="pill pill-muted">${escapeHtml(a.category)}</span>` : ""}
            <span class="pill ${badgeCls}">${escapeHtml(sourceBadge)}</span>
            ${a.hasNativeSo ? `<span class="pill pill-muted">.so</span>` : ""}
            ${a.repoName ? `<span class="row-sub" style="font-size:11px;">${escapeHtml(a.repoName)}</span>` : ""}
          </div>
          <div class="row-sub mono" style="font-size:11px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">
            ${a.resolvedAssetName ? `${escapeHtml(a.resolvedAssetName)} · ` : ""}${formatMb(a.sizeBytes)} · ${escapeHtml(a.license)}
          </div>
          ${a.checkError ? `<div class="row-sub" style="font-size:11px;color:var(--red);">${escapeHtml(a.checkError)}</div>` : ""}
          <div class="app-foot">
            <span class="${a.signCompatibility === "full" ? "state-ok" : a.signCompatibility === "trimmed" ? "state-warn" : "state-err"}" title="${escapeHtml(compatTooltip(a.signCompatibility))}">${compatLabel(a.signCompatibility)}</span>
            ${downloadable
              ? `<button class="${actionBtnCls}" data-install-pkg="${escapeHtml(a.originalBundleName)}">${actionLabel}</button>`
              : `<button class="${actionBtnCls}" disabled title="该条目为示例模板，尚未配置真实 Release 下载地址">${actionLabel}</button>`}
          </div>
        </div>
      `;
    })
    .join("");
}

export function renderStoreTab(loc: "zh" | "en"): string {
  const detectedCategories = getDetectedCategories();
  return `
    <section class="panel store-filters">
      <div class="store-toolbar">
        <div class="search-wrap">
          ${uiIconSvg("search")}
          <input class="text-input" id="storeSearchInput" value="${escapeHtml(state.searchKw)}" placeholder="${t(loc, "searchPlaceholder")}" />
          <button type="button" class="icon-action" id="btnClearStoreSearch" title="${t(loc, "store.clear")}" aria-label="${t(loc, "store.clear")}" style="position:absolute;right:6px;top:50%;transform:translateY(-50%);width:22px;height:22px;display:${state.searchKw ? "inline-flex" : "none"};">×</button>
        </div>
        <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
          <div class="segmented" role="tablist">
            ${(["all", "full", "trimmed", "manual_acl"] as const).map((c) => `
              <button class="seg-item ${state.compatFilter === c ? "active" : ""}" data-compat="${c}" title="${escapeHtml(compatTooltip(c))}">${compatLabel(c)}</button>
            `).join("")}
          </div>
          <button class="btn btn-secondary btn-sm" id="btnRefreshStoreSources" ${state.busyCheckUpdates ? "disabled" : ""}>
            ${state.busyCheckUpdates ? (loc === "en" ? "Checking…" : "检测版本中…") : (loc === "en" ? "Check Updates" : "检查更新")}
          </button>
          <button class="btn btn-secondary btn-sm" id="btnOpenRepoModal">${t(loc, "manageRepos")} (${state.repos.length})</button>
        </div>
      </div>
      <div class="store-quick-bar">
        <div class="store-quick-chips">
          ${([
            { id: "all", label: `${loc === "en" ? "All" : "全部"} (${state.apps.length})` },
            { id: "ready", label: `${loc === "en" ? "Installable" : "可直接安装"} (${state.apps.filter((a) => isAppDownloadable(a)).length})` },
            { id: "installed", label: `${loc === "en" ? "Installed" : "已安装"} (${state.apps.filter((a) => a.installedOnDevice).length})` },
            { id: "updatable", label: `${loc === "en" ? "Updatable" : "可更新"} (${state.apps.filter(canUpdate).length})` },
          ] as const).map((q) => `
            <button class="filter-chip ${state.storeQuickFilter === q.id ? "active" : ""}" data-store-quick="${q.id}">${q.label}</button>
          `).join("")}
        </div>
        ${state.repos.length >= 2 ? `
          <div style="display:flex;align-items:center;gap:6px;">
            <span class="row-sub">${loc === "en" ? "Source:" : "软件源："}</span>
            ${renderCustomSelect({
              id: "storeRepoFilterSelect",
              value: state.storeRepoFilter,
              variant: "setting",
              ariaLabel: loc === "en" ? "Filter by source" : "按软件源筛选",
              options: [
                { value: "all", label: loc === "en" ? "All Sources" : "全部软件源" },
                ...state.repos.map((r) => ({ value: r.url, label: r.name })),
              ],
            })}
          </div>
        ` : ""}
      </div>
      ${detectedCategories.length > 1 || state.storeCategoryFilter !== "all" ? `
        <div class="store-quick-bar" style="margin-top:-4px;">
          <div class="store-quick-chips">
            <button class="filter-chip ${state.storeCategoryFilter === "all" ? "active" : ""}" data-store-cat="all">${loc === "en" ? "All Categories" : "全部分类"} (${state.apps.length})</button>
            ${detectedCategories.map((c) => `
              <button class="filter-chip ${state.storeCategoryFilter === c.name ? "active" : ""}" data-store-cat="${escapeHtml(c.name)}">${escapeHtml(c.name)} (${c.count})</button>
            `).join("")}
          </div>
        </div>
      ` : ""}
    </section>
    <div class="app-grid" id="storeAppGrid">
      ${renderStoreGridHtml()}
    </div>
  `;
}

export function renderStoreDrawerHtml(): string {
  const drawerApp = state.apps.find((a) => a.id === state.drawerAppId);
  return `
    <div class="drawer-backdrop ${drawerApp ? "open" : ""}" id="drawerBackdrop">
      ${drawerApp ? `
        <div class="drawer-panel">
          <div class="drawer-header">
            <div class="drawer-app-head">
              <div class="app-monogram" style="background:${appIconGradient(drawerApp.id)}">${escapeHtml(drawerApp.name.slice(0, 2).toUpperCase())}</div>
              <div style="min-width:0;flex:1;">
                <div style="display:flex;align-items:baseline;gap:8px;flex-wrap:wrap;">
                  <h3 style="margin:0;font-size:17px;font-weight:700;color:var(--text-1);">${escapeHtml(drawerApp.name)}</h3>
                  <span class="state-muted mono" style="font-size:12px;">${escapeHtml(drawerApp.latestVersion || `v${drawerApp.versionName}`)}</span>
                </div>
                <div class="row-sub mono" style="margin-top:2px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(drawerApp.originalBundleName)} · ${escapeHtml(drawerApp.license)} · ${formatMb(drawerApp.sizeBytes)}</div>
              </div>
            </div>
            <button class="drawer-close-btn" id="btnCloseDrawer" title="关闭" aria-label="关闭">×</button>
          </div>

          <div class="drawer-body">
            <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
              ${drawerApp.category ? `<span class="pill pill-muted">${escapeHtml(drawerApp.category)}</span>` : ""}
              <span class="pill ${drawerApp.signCompatibility === "full" ? "pill-green" : drawerApp.signCompatibility === "trimmed" ? "pill-warn" : "pill-muted"}">${compatLabel(drawerApp.signCompatibility)}</span>
              <span class="pill pill-blue">${escapeHtml(drawerApp.sourceKind || "JSON 清单")}</span>
              ${drawerApp.repoName ? `<span class="pill pill-muted">${escapeHtml(drawerApp.repoName)}</span>` : ""}
              ${storeStatusPill(drawerApp, resolveLocale(state.localePref))}
            </div>

            <p style="margin:0;font-size:var(--fs-body);color:var(--text-2);line-height:1.55;">${escapeHtml(drawerApp.summary)}</p>

            ${drawerApp.updateUrl ? `
              <div class="choice-card">
                <div style="font-size:var(--fs-meta);font-weight:600;color:var(--text-1)">上游软件地址与识别结果</div>
                <div class="row-sub mono" style="word-break:break-all;">${escapeHtml(drawerApp.updateUrl)}</div>
                ${drawerApp.resolvedAssetName ? `<div class="row-sub mono" style="color:var(--green-dot);">已匹配附件：${escapeHtml(drawerApp.resolvedAssetName)}</div>` : ""}
              </div>
            ` : ""}

            <div class="choice-card safe">
              <div style="font-size:var(--fs-meta);font-weight:600;color:var(--brand)">ACL 兼容性说明</div>
              <div class="row-sub">${escapeHtml(drawerApp.aclNote)}</div>
            </div>

            ${drawerApp.sha256 ? `<div class="row-sub mono" style="word-break:break-all;font-size:11.5px;">SHA-256: ${escapeHtml(drawerApp.sha256)}</div>` : ""}
            ${drawerApp.changelog ? `<pre style="font-family:var(--font-mono);font-size:12px;background:var(--bg-surface-subtle);padding:10px 12px;border-radius:10px;white-space:pre-wrap;margin:0;color:var(--text-2);line-height:1.5;">${escapeHtml(drawerApp.changelog)}</pre>` : ""}
          </div>

          <div class="drawer-footer">
            ${isAppDownloadable(drawerApp)
              ? `<button class="btn btn-primary" style="width:100%;" data-install-pkg="${escapeHtml(drawerApp.originalBundleName)}">${drawerApp.installedOnDevice ? (canUpdate(drawerApp) ? "更新并推装到手机" : "重新签名并安装") : "重签并推装到手机"}</button>`
              : `<button class="btn btn-secondary" style="width:100%;" disabled>示例模板 · 暂未配置下载地址</button>`}
          </div>
        </div>
      ` : ""}
    </div>
  `;
}

export function bindStoreGridEvents(): void {
  document.querySelectorAll<HTMLElement>("[data-open-drawer]").forEach((card) => {
    card.onkeydown = (event) => {
      if (event.target !== card || !["Enter", " "].includes(event.key)) return;
      event.preventDefault();
      card.click();
    };
    card.onclick = () => {
      state.drawerAppId = card.dataset.openDrawer || null;
      requestRender();
    };
  });
  document.querySelectorAll<HTMLButtonElement>("[data-install-pkg]").forEach((btn) => {
    btn.onclick = async (e) => {
      e.stopPropagation();
      await triggerInstallCheck(btn.dataset.installPkg || "");
    };
  });
  document.getElementById("btnResetStoreFilter")?.addEventListener("click", () => {
    if (!state.apps.length) {
      document.getElementById("btnOpenRepoModal")?.click();
      return;
    }
    state.searchKw = "";
    state.compatFilter = "all";
    state.storeCategoryFilter = "all";
    state.storeQuickFilter = "all";
    state.storeRepoFilter = "all";
    requestRender();
  });
}

export function bindStoreEvents(): void {
  document.getElementById("btnOpenRepoModal")?.addEventListener("click", () => {
    state.repoError = "";
    state.activeModal = "repo";
    requestRender();
  });

  document.getElementById("btnRefreshStoreSources")?.addEventListener("click", async () => {
    if (state.busyCheckUpdates) return;
    state.busyCheckUpdates = true;
    const loc = resolveLocale(state.localePref);
    const repoCount = t(loc, "store.repoCount", { n: state.repos.length });
    setTaskStatus(t(loc, "store.checking"), repoCount, 45, false);
    requestRender();
    try {
      const udid = state.selectedUdid || undefined;
      const [apps, repos, managed] = await Promise.all([
        refreshStoreSources(udid),
        listRepos(),
        listManagedApps(udid),
      ]);
      state.apps = apps;
      state.repos = repos;
      state.managed = managed;
      const summary = storeCheckSummary(apps, loc);
      setTaskStatus(t(loc, "store.done"), summary, 100, true);
      showToast(summary);
    } catch (e) {
      const message = t(loc, "store.checkFailed");
      setTaskStatus(message, String(e).slice(0, 32), 100, false);
      showToast(`${message} · ${String(e)}`);
    } finally {
      state.busyCheckUpdates = false;
      requestRender();
    }
  });

  const searchEl = document.getElementById("storeSearchInput") as HTMLInputElement | null;
  const clearSearchBtn = document.getElementById("btnClearStoreSearch") as HTMLButtonElement | null;
  const refreshStoreGridOnly = () => {
    if (clearSearchBtn) clearSearchBtn.style.display = state.searchKw ? "inline-flex" : "none";
    const grid = document.getElementById("storeAppGrid");
    if (grid) {
      grid.innerHTML = renderStoreGridHtml();
      bindStoreGridEvents();
    }
  };
  searchEl?.addEventListener("input", (e) => {
    state.searchKw = (e.target as HTMLInputElement).value;
    refreshStoreGridOnly();
  });
  clearSearchBtn?.addEventListener("click", () => {
    state.searchKw = "";
    if (searchEl) {
      searchEl.value = "";
      searchEl.focus();
    }
    refreshStoreGridOnly();
  });

  document.querySelectorAll<HTMLButtonElement>("[data-compat]").forEach((btn) => {
    btn.onclick = () => {
      state.compatFilter = btn.dataset.compat || "all";
      requestRender();
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-store-quick]").forEach((btn) => {
    btn.onclick = () => {
      state.storeQuickFilter = (btn.dataset.storeQuick as typeof state.storeQuickFilter) || "all";
      requestRender();
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-store-cat]").forEach((btn) => {
    btn.onclick = () => {
      state.storeCategoryFilter = btn.dataset.storeCat || "all";
      requestRender();
    };
  });

  bindStoreGridEvents();

  document.getElementById("btnCloseDrawer")?.addEventListener("click", () => {
    state.drawerAppId = null;
    requestRender();
  });

  document.getElementById("drawerBackdrop")?.addEventListener("click", (e) => {
    if (e.target === e.currentTarget) {
      state.drawerAppId = null;
      requestRender();
    }
  });
}
