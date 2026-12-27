import {
  listManagedApps,
  listRepos,
  refreshStoreSources,
  type SourceAppItem,
} from "../api";
import { resolveLocale, t } from "../i18n";
import { observeDeferredIcons } from "../services/iconLoader";
import { triggerInstallCheck } from "../services/installFlow";
import { extractGithubRepoRef, formatStarsCount } from "../services/readmeRenderer";
import { canUpdate, storeCheckSummary, storeStatusPill } from "../services/storeStatus";
import { requestOverlayRender, requestRender, state } from "../state";
import { uiIconSvg } from "../ui/icons";
import { renderCustomSelect, setTaskStatus, showToast } from "../ui/widgets";
import {
  compatLabel,
  compatTooltip,
  escapeHtml,
  formatMb,
  isAppDownloadable,
  renderAppIconHtml,
} from "../utils/format";
import {
  bindStoreDrawerEvents,
  openReadmeModalForApp,
  renderStoreDrawerHtml,
} from "./storeDrawerView";

export { bindStoreDrawerEvents, renderStoreDrawerHtml };

const INITIAL_STORE_BATCH = 18;
const APPEND_STORE_BATCH = 18;
const SEARCH_DEBOUNCE_MS = 120;

let activeFilteredApps: SourceAppItem[] = [];
let renderedCardCount = 0;
let sentinelObserver: IntersectionObserver | null = null;
let searchDebounceTimer: number | null = null;

function matchesBaseStoreFilters(a: SourceAppItem, ignoreCategory: boolean): boolean {
  const appCat = (a.category || "未分类").trim() || "未分类";
  const matchCompat = state.compatFilter === "all" || a.signCompatibility === state.compatFilter;
  const matchCategory = ignoreCategory || state.storeCategoryFilter === "all" || appCat === state.storeCategoryFilter;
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
    (a.sourceRepo || "").toLowerCase().includes(kw) ||
    (a.license || "").toLowerCase().includes(kw) ||
    (a.sourceKind || "").toLowerCase().includes(kw) ||
    (a.repoName || "").toLowerCase().includes(kw);
  return matchCompat && matchCategory && matchQuick && matchRepo && matchKw;
}

function getDetectedCategories(): Array<{ name: string; count: number; total: number }> {
  const totals = new Map<string, number>();
  const matched = new Map<string, number>();
  for (const app of state.apps) {
    const cat = (app.category || "未分类").trim() || "未分类";
    totals.set(cat, (totals.get(cat) || 0) + 1);
    if (matchesBaseStoreFilters(app, true)) {
      matched.set(cat, (matched.get(cat) || 0) + 1);
    }
  }
  return Array.from(totals.entries()).map(([name, total]) => ({
    name,
    count: matched.get(name) || 0,
    total,
  }));
}

export function getStoreGridFingerprint(loc: "zh" | "en"): string {
  const filtered = state.apps.filter((a) => matchesBaseStoreFilters(a, false));
  const parts = filtered.map(
    (a) =>
      `${a.id}|${a.latestVersion || a.versionName}|${a.installedOnDevice ? 1 : 0}|${a.installedVersion || ""}|${a.hasUpdate ? 1 : 0}|${a.checkStatus || ""}|${a.checkError || ""}|${a.iconUrl || ""}`
  );
  return `${loc}#${filtered.length}#${parts.join(";")}`;
}

function renderSingleAppCardHtml(a: SourceAppItem, loc: "zh" | "en"): string {
  const downloadable = isAppDownloadable(a);
  const displayVer = a.latestVersion
    ? a.latestVersion.startsWith("v") || a.latestVersion.startsWith("V")
      ? a.latestVersion
      : `v${a.latestVersion}`
    : `v${a.versionName}`;
  const starLabel = formatStarsCount(a.stars);
  const ghRef = extractGithubRepoRef(a.sourceRepo, a.updateUrl);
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
        ${renderAppIconHtml(a)}
        <div style="min-width:0;flex:1;">
          <div style="display:flex;align-items:center;gap:5px;flex-wrap:wrap;">
            <span class="panel-title" style="font-size:13px;line-height:1.25;">${escapeHtml(a.name)}</span>
            <span class="state-muted" style="font-size:11.5px;">${escapeHtml(displayVer)}</span>
            ${starLabel ? `<span class="star-badge" title="GitHub Stars">★ ${escapeHtml(starLabel)}</span>` : ""}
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
      </div>
      <div class="row-sub mono" style="font-size:11px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">
        ${a.resolvedAssetName ? `${escapeHtml(a.resolvedAssetName)} · ` : ""}${formatMb(a.sizeBytes)} · ${escapeHtml(a.license)}
      </div>
      ${a.checkError ? `<div class="row-sub" style="font-size:11px;color:var(--red);">${escapeHtml(a.checkError)}</div>` : ""}
      <div class="app-foot">
        <span class="${a.signCompatibility === "full" ? "state-ok" : a.signCompatibility === "trimmed" ? "state-warn" : "state-err"}" title="${escapeHtml(compatTooltip(a.signCompatibility))}">${compatLabel(a.signCompatibility)}</span>
        <div style="display:flex;align-items:center;gap:6px;">
          ${ghRef ? `<button class="btn btn-ghost btn-sm" data-open-readme="${escapeHtml(a.id)}" title="居中大图查看项目 README">README</button>` : ""}
          ${downloadable
            ? `<button class="${actionBtnCls}" data-install-pkg="${escapeHtml(a.originalBundleName)}">${actionLabel}</button>`
            : `<button class="${actionBtnCls}" disabled title="该条目为示例模板，尚未配置真实 Release 下载地址">${actionLabel}</button>`}
        </div>
      </div>
    </div>
  `;
}

function renderSentinelHtml(remaining: number): string {
  if (remaining <= 0) return "";
  return `
    <div class="store-load-sentinel" id="storeLoadSentinel">
      <button type="button" class="btn btn-secondary btn-sm" id="btnLoadMoreStoreApps">加载更多应用（剩余 ${remaining} 个）</button>
    </div>
  `;
}

export function renderStoreGridHtml(): string {
  const loc = resolveLocale(state.localePref);
  activeFilteredApps = state.apps.filter((a) => matchesBaseStoreFilters(a, false));

  if (activeFilteredApps.length === 0) {
    renderedCardCount = 0;
    const empty = state.apps.length === 0;
    return `
      <div class="empty-state-card">
        <div class="panel-title">${t(loc, empty ? "store.noSource" : "store.noResults")}</div>
        <button class="btn btn-soft-brand" id="btnResetStoreFilter">
          ${t(loc, empty ? "store.connect" : "store.reset")}
        </button>
      </div>`;
  }

  const initialSlice = activeFilteredApps.slice(0, INITIAL_STORE_BATCH);
  renderedCardCount = initialSlice.length;
  const remaining = activeFilteredApps.length - renderedCardCount;
  return initialSlice.map((a) => renderSingleAppCardHtml(a, loc)).join("") + renderSentinelHtml(remaining);
}

function appendNextStoreBatch(): void {
  const grid = document.getElementById("storeAppGrid");
  if (!grid || renderedCardCount >= activeFilteredApps.length) return;
  const loc = resolveLocale(state.localePref);
  const nextSlice = activeFilteredApps.slice(renderedCardCount, renderedCardCount + APPEND_STORE_BATCH);
  if (nextSlice.length === 0) return;

  const sentinel = document.getElementById("storeLoadSentinel");
  const batchHtml = nextSlice.map((a) => renderSingleAppCardHtml(a, loc)).join("");
  if (sentinel) {
    sentinel.insertAdjacentHTML("beforebegin", batchHtml);
  } else {
    grid.insertAdjacentHTML("beforeend", batchHtml);
  }
  renderedCardCount += nextSlice.length;
  const remaining = activeFilteredApps.length - renderedCardCount;
  if (sentinel) {
    if (remaining <= 0) {
      sentinel.remove();
      sentinelObserver?.disconnect();
      sentinelObserver = null;
    } else {
      const btn = sentinel.querySelector<HTMLButtonElement>("#btnLoadMoreStoreApps");
      if (btn) btn.textContent = `加载更多应用（剩余 ${remaining} 个）`;
    }
  }
  observeDeferredIcons(grid, document.querySelector(".ws-body"));
}

export function renderStoreTab(loc: "zh" | "en", preserveGridPlaceholder = false): string {
  const detectedCategories = getDetectedCategories();
  const baseMatchedCount = state.apps.filter((a) => matchesBaseStoreFilters(a, true)).length;
  const updatableApps = state.apps.filter((a) => canUpdate(a) && isAppDownloadable(a));
  const hasPlaceholder = state.apps.some((a) => !isAppDownloadable(a));
  const quickOptions: Array<{ id: "all" | "ready" | "installed" | "updatable"; label: string }> = [
    { id: "all", label: `${loc === "en" ? "All" : "全部"} (${state.apps.length})` },
    ...(hasPlaceholder ? [{ id: "ready" as const, label: `${loc === "en" ? "Installable" : "可直接安装"} (${state.apps.filter((a) => isAppDownloadable(a)).length})` }] : []),
    { id: "installed", label: `${loc === "en" ? "Installed" : "已安装"} (${state.apps.filter((a) => a.installedOnDevice).length})` },
    { id: "updatable", label: `${loc === "en" ? "Updatable" : "可更新"} (${state.apps.filter(canUpdate).length})` },
  ];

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
          ${updatableApps.length > 0 ? `
            <button class="btn btn-soft-amber btn-sm" id="btnUpdateAllStoreApps" ${state.busyInstall || state.busyCheckUpdates ? "disabled" : ""}>
              ${loc === "en" ? `Update All (${updatableApps.length})` : `一键更新全部 (${updatableApps.length})`}
            </button>
          ` : ""}
          <button class="btn btn-secondary btn-sm" id="btnRefreshStoreSources" ${state.busyCheckUpdates ? "disabled" : ""} title="${loc === "en" ? "Check updates for installed apps only (refresh catalogs in Sources)" : "仅检查手机已安装应用的最新版本（刷新软件源请点击右侧「软件源」）"}">
            ${state.busyCheckUpdates ? (loc === "en" ? "Checking…" : "检测已装更新…") : (loc === "en" ? "Check Updates" : "检查更新")}
          </button>
          <button class="btn btn-secondary btn-sm" id="btnOpenRepoModal">${t(loc, "manageRepos")} (${state.repos.length})</button>
        </div>
      </div>

      ${detectedCategories.length > 1 || state.storeCategoryFilter !== "all" ? `
        <div class="store-cat-strip" id="storeCategoryBar">
          <button class="filter-chip ${state.storeCategoryFilter === "all" ? "active" : ""}" data-store-cat="all">${loc === "en" ? "All Categories" : "全部分类"} (${baseMatchedCount})</button>
          ${detectedCategories.map((c) => `
            <button class="filter-chip ${state.storeCategoryFilter === c.name ? "active" : ""}" data-store-cat="${escapeHtml(c.name)}">${escapeHtml(c.name)} (${c.count})</button>
          `).join("")}
        </div>
      ` : ""}

      <div class="store-quick-bar">
        <div class="store-quick-chips">
          ${quickOptions.map((q) => `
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
    </section>
    <div class="app-grid" id="storeAppGrid">
      ${preserveGridPlaceholder ? "" : renderStoreGridHtml()}
    </div>
  `;
}

export function bindStoreGridEvents(): void {
  const grid = document.getElementById("storeAppGrid");
  if (!grid) return;

  // Single delegated click & keyboard listener on the grid container (O(1) regardless of app count)
  grid.onclick = (e: MouseEvent) => {
    const target = e.target as HTMLElement | null;
    if (!target) return;
    if (target.closest("#btnLoadMoreStoreApps")) {
      appendNextStoreBatch();
      return;
    }
    if (target.closest("#btnResetStoreFilter")) {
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
      return;
    }
    const installBtn = target.closest<HTMLButtonElement>("[data-install-pkg]");
    if (installBtn && !installBtn.disabled) {
      e.stopPropagation();
      void triggerInstallCheck(installBtn.dataset.installPkg || "");
      return;
    }
    const readmeBtn = target.closest<HTMLButtonElement>("[data-open-readme]");
    if (readmeBtn) {
      e.stopPropagation();
      const appId = readmeBtn.dataset.openReadme || "";
      if (appId) openReadmeModalForApp(appId);
      return;
    }
    const card = target.closest<HTMLElement>("[data-open-drawer]");
    if (card) {
      state.drawerAppId = card.dataset.openDrawer || null;
      requestOverlayRender();
    }
  };

  grid.onkeydown = (e: KeyboardEvent) => {
    if (!["Enter", " "].includes(e.key)) return;
    const card = e.target as HTMLElement | null;
    if (!card?.dataset?.openDrawer) return;
    e.preventDefault();
    state.drawerAppId = card.dataset.openDrawer;
    requestOverlayRender();
  };

  // Lazy-append remaining batches only as the user scrolls near the bottom
  sentinelObserver?.disconnect();
  sentinelObserver = null;
  const sentinel = document.getElementById("storeLoadSentinel");
  const scrollRoot = document.querySelector(".ws-body");
  if (sentinel && typeof IntersectionObserver !== "undefined") {
    sentinelObserver = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) {
          appendNextStoreBatch();
        }
      },
      { root: scrollRoot, rootMargin: "320px 0px" }
    );
    sentinelObserver.observe(sentinel);
  }

  observeDeferredIcons(grid, scrollRoot);
}

export function bindStoreEvents(): void {
  document.getElementById("btnOpenRepoModal")?.addEventListener("click", () => {
    state.repoError = "";
    state.activeModal = "repo";
    requestOverlayRender();
  });

  document.getElementById("btnUpdateAllStoreApps")?.addEventListener("click", async () => {
    if (state.busyInstall || state.busyCheckUpdates) return;
    const queue = state.apps.filter((a) => canUpdate(a) && isAppDownloadable(a));
    if (queue.length === 0) return;
    for (const app of queue) {
      await triggerInstallCheck(app.originalBundleName, { forceFreshDownload: true });
      if (state.activeModal === "conflict") {
        showToast(`更新 ${app.name} 需要确认签名冲突决策，已暂停批量队列`);
        break;
      }
    }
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
  let composing = false;
  const refreshStoreGridAndCategories = () => {
    if (clearSearchBtn) clearSearchBtn.style.display = state.searchKw ? "inline-flex" : "none";
    const grid = document.getElementById("storeAppGrid");
    if (grid) {
      grid.innerHTML = renderStoreGridHtml();
      bindStoreGridEvents();
    }
    const catBar = document.getElementById("storeCategoryBar");
    if (catBar) {
      const loc = resolveLocale(state.localePref);
      const baseCount = state.apps.filter((a) => matchesBaseStoreFilters(a, true)).length;
      const cats = getDetectedCategories();
      catBar.innerHTML =
        `<button class="filter-chip ${state.storeCategoryFilter === "all" ? "active" : ""}" data-store-cat="all">${loc === "en" ? "All Categories" : "全部分类"} (${baseCount})</button>` +
        cats.map((c) => `<button class="filter-chip ${state.storeCategoryFilter === c.name ? "active" : ""}" data-store-cat="${escapeHtml(c.name)}">${escapeHtml(c.name)} (${c.count})</button>`).join("");
      catBar.querySelectorAll<HTMLButtonElement>("[data-store-cat]").forEach((btn) => {
        btn.onclick = () => {
          state.storeCategoryFilter = btn.dataset.storeCat || "all";
          requestRender();
        };
      });
    }
  };
  const scheduleSearchRefresh = () => {
    if (clearSearchBtn) clearSearchBtn.style.display = state.searchKw ? "inline-flex" : "none";
    if (searchDebounceTimer !== null) window.clearTimeout(searchDebounceTimer);
    searchDebounceTimer = window.setTimeout(() => {
      searchDebounceTimer = null;
      refreshStoreGridAndCategories();
    }, SEARCH_DEBOUNCE_MS);
  };
  searchEl?.addEventListener("compositionstart", () => { composing = true; });
  searchEl?.addEventListener("compositionend", (e) => {
    composing = false;
    state.searchKw = (e.target as HTMLInputElement).value;
    scheduleSearchRefresh();
  });
  searchEl?.addEventListener("input", (e) => {
    if (composing) return;
    state.searchKw = (e.target as HTMLInputElement).value;
    scheduleSearchRefresh();
  });
  clearSearchBtn?.addEventListener("click", () => {
    if (searchDebounceTimer !== null) {
      window.clearTimeout(searchDebounceTimer);
      searchDebounceTimer = null;
    }
    state.searchKw = "";
    if (searchEl) {
      searchEl.value = "";
      searchEl.focus();
    }
    refreshStoreGridAndCategories();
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
}
