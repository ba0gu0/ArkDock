import { fetchRepoReadme, openExternalUrl } from "../api";
import { resolveLocale } from "../i18n";
import { triggerInstallCheck } from "../services/installFlow";
import { extractGithubRepoRef, formatStarsCount, renderMarkdownToSafeHtml } from "../services/readmeRenderer";
import { canUpdate, storeStatusPill } from "../services/storeStatus";
import { requestOverlayRender, state } from "../state";
import { showToast } from "../ui/widgets";
import {
  compatLabel,
  escapeHtml,
  formatMb,
  isAppDownloadable,
  renderAppIconHtml,
} from "../utils/format";

async function ensureReadmeLoaded(slug: string, forceReload = false): Promise<void> {
  const existing = state.readmeCache[slug];
  if (!forceReload && (existing?.loading || existing?.data)) {
    return;
  }
  state.readmeCache[slug] = { loading: true, data: forceReload ? existing?.data : undefined };
  requestOverlayRender();
  try {
    const data = await fetchRepoReadme(slug, forceReload);
    state.readmeCache[slug] = { loading: false, data };
    if (forceReload) {
      showToast(`已从 GitHub 刷新 ${slug} 的 README 并更新本地缓存`);
    }
  } catch (e) {
    state.readmeCache[slug] = { loading: false, error: String(e), data: existing?.data };
    if (forceReload) {
      showToast(`刷新 README 失败：${String(e)}`);
    }
  }
  requestOverlayRender();
}

export function openReadmeModalForApp(appId: string): void {
  const app = state.apps.find((a) => a.id === appId);
  if (!app) return;
  const ghRef = extractGithubRepoRef(app.sourceRepo, app.updateUrl);
  if (!ghRef) {
    showToast("该应用未关联 GitHub 仓库，暂无 README 可查看");
    return;
  }
  state.readmeModalAppId = app.id;
  void ensureReadmeLoaded(ghRef.slug, false);
  requestOverlayRender();
}

function renderReadmeModalBodyHtml(repoSlug: string, repoUrl: string): string {
  const entry = state.readmeCache[repoSlug];
  if (!entry || (entry.loading && !entry.data)) {
    return `
      <div class="readme-loading">
        <div class="readme-skeleton w-60"></div>
        <div class="readme-skeleton w-100"></div>
        <div class="readme-skeleton w-85"></div>
        <div class="readme-skeleton w-92"></div>
        <div class="row-sub" style="margin-top:6px;">正在加载 ${escapeHtml(repoSlug)} 的 README 文档（加载后将自动缓存到本地）…</div>
      </div>
    `;
  }
  if (!entry.data) {
    return `
      <div class="choice-card" style="gap:10px;max-width:520px;margin:32px auto;">
        <div style="font-size:14px;font-weight:600;color:var(--text-1);">暂未加载到 README 文档</div>
        <div class="row-sub">${escapeHtml(entry.error || "网络不可达或仓库未包含 README.md")}</div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;">
          <button class="btn btn-soft-brand btn-sm" id="btnRetryReadme" data-readme-slug="${escapeHtml(repoSlug)}">重试加载</button>
          <a class="repo-inline-link" href="${escapeHtml(repoUrl)}" data-ext-url="${escapeHtml(repoUrl)}">在浏览器打开 GitHub ↗</a>
        </div>
      </div>
    `;
  }
  const html = renderMarkdownToSafeHtml(entry.data.content, entry.data.rawBaseUrl, entry.data.repoUrl);
  return `<article class="readme-prose">${html}</article>`;
}

function renderCenteredReadmeModalHtml(): string {
  const app = state.apps.find((a) => a.id === state.readmeModalAppId);
  const ghRef = app ? extractGithubRepoRef(app.sourceRepo, app.updateUrl) : null;
  if (!app || !ghRef) {
    return `<div class="readme-modal-backdrop" id="readmeModalBackdrop"></div>`;
  }
  const entry = state.readmeCache[ghRef.slug];
  const starLabel = formatStarsCount(app.stars);
  const cacheTag = entry?.data
    ? (entry.data.fromCache ? "本地缓存" : "已缓存本地")
    : (entry?.loading ? "加载中…" : "");

  return `
    <div class="readme-modal-backdrop open" id="readmeModalBackdrop" role="dialog" aria-modal="true" aria-label="${escapeHtml(app.name)} README">
      <div class="readme-modal-box">
        <div class="readme-modal-head">
          <div class="drawer-app-head">
            ${renderAppIconHtml(app, "", true)}
            <div style="min-width:0;flex:1;">
              <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
                <h3 style="margin:0;font-size:17px;font-weight:700;color:var(--text-1);">${escapeHtml(app.name)}</h3>
                <span class="state-muted mono" style="font-size:12px;">${escapeHtml(app.latestVersion || `v${app.versionName}`)}</span>
                ${starLabel ? `<span class="star-badge">★ ${escapeHtml(starLabel)}</span>` : ""}
                ${entry?.data?.filename ? `<span class="pill pill-muted mono">${escapeHtml(entry.data.filename)}</span>` : ""}
                ${cacheTag ? `<span class="readme-cache-pill">${escapeHtml(cacheTag)}</span>` : ""}
              </div>
              <div style="display:flex;align-items:center;gap:12px;margin-top:4px;flex-wrap:wrap;">
                <a class="repo-inline-link mono" href="${escapeHtml(ghRef.url)}" data-ext-url="${escapeHtml(ghRef.url)}">
                  github.com/${escapeHtml(ghRef.slug)} ↗
                </a>
                <span class="row-sub mono" style="margin:0;font-size:11.5px;">${escapeHtml(app.originalBundleName)}</span>
              </div>
            </div>
          </div>
          <div style="display:flex;align-items:center;gap:8px;flex-shrink:0;">
            <button class="btn btn-secondary btn-sm" id="btnRefreshReadmeModal" data-readme-slug="${escapeHtml(ghRef.slug)}" ${entry?.loading ? "disabled" : ""}>
              ${entry?.loading ? "刷新中…" : "刷新原文"}
            </button>
            <button class="drawer-close-btn" id="btnCloseReadmeModal" title="关闭 (Esc)" aria-label="关闭">×</button>
          </div>
        </div>
        <div class="readme-modal-body" id="readmeModalBody">
          ${renderReadmeModalBodyHtml(ghRef.slug, ghRef.url)}
        </div>
      </div>
    </div>
  `;
}

export function renderStoreDrawerHtml(): string {
  const drawerApp = state.apps.find((a) => a.id === state.drawerAppId);
  const ghRef = drawerApp ? extractGithubRepoRef(drawerApp.sourceRepo, drawerApp.updateUrl) : null;
  const starLabel = drawerApp ? formatStarsCount(drawerApp.stars) : "";
  const screenshots = (drawerApp?.screenshots || []).filter((u) => /^https?:\/\//i.test(u));

  return `
    <div class="drawer-backdrop ${drawerApp ? "open" : ""}" id="drawerBackdrop">
      ${drawerApp ? `
        <div class="drawer-panel">
          <div class="drawer-header">
            <div class="drawer-app-head">
              ${renderAppIconHtml(drawerApp, "", true)}
              <div style="min-width:0;flex:1;">
                <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
                  <h3 style="margin:0;font-size:17px;font-weight:700;color:var(--text-1);">${escapeHtml(drawerApp.name)}</h3>
                  <span class="state-muted mono" style="font-size:12px;">${escapeHtml(drawerApp.latestVersion || `v${drawerApp.versionName}`)}</span>
                  ${starLabel ? `<span class="star-badge">★ ${escapeHtml(starLabel)}</span>` : ""}
                </div>
                <div class="row-sub mono" style="margin-top:2px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(drawerApp.originalBundleName)} · ${escapeHtml(drawerApp.license)} · ${formatMb(drawerApp.sizeBytes)}</div>
                ${ghRef ? `
                  <div style="margin-top:4px;">
                    <a class="repo-inline-link mono" href="${escapeHtml(ghRef.url)}" data-ext-url="${escapeHtml(ghRef.url)}" title="在系统浏览器打开 GitHub 项目主页">
                      github.com/${escapeHtml(ghRef.slug)} ↗
                    </a>
                  </div>
                ` : ""}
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

            <p style="margin:0;font-size:var(--fs-body);color:var(--text-2);line-height:1.6;">${escapeHtml(drawerApp.summary)}</p>

            ${screenshots.length > 0 ? `
              <div class="choice-card">
                <div style="font-size:var(--fs-meta);font-weight:600;color:var(--text-1)">界面预览（点击放大）</div>
                <div class="app-screenshots-strip">
                  ${screenshots.map((u) => `<img class="app-screenshot-thumb" src="${escapeHtml(u)}" alt="" loading="lazy" referrerpolicy="no-referrer" data-zoom-src="${escapeHtml(u)}" onerror="this.remove()" />`).join("")}
                </div>
              </div>
            ` : ""}

            ${ghRef ? `
              <button class="btn btn-secondary" id="btnOpenDrawerReadme" data-readme-app-id="${escapeHtml(drawerApp.id)}" style="width:100%;justify-content:space-between;">
                <span>查看完整项目 README（居中大屏 · 本地缓存）</span>
                <span style="color:var(--brand);font-weight:600;">展开阅读 ↗</span>
              </button>
            ` : ""}

            ${drawerApp.sha256 ? `<div class="row-sub mono" style="word-break:break-all;font-size:11.5px;">SHA-256: ${escapeHtml(drawerApp.sha256)}</div>` : ""}
          </div>

          <div class="drawer-footer">
            ${isAppDownloadable(drawerApp)
              ? `<button class="btn btn-primary" style="width:100%;" data-install-pkg="${escapeHtml(drawerApp.originalBundleName)}">${drawerApp.installedOnDevice ? (canUpdate(drawerApp) ? "更新并推装到手机" : "重新签名并安装") : "重签并推装到手机"}</button>`
              : `<button class="btn btn-secondary" style="width:100%;" disabled>示例模板 · 暂未配置下载地址</button>`}
          </div>
        </div>
      ` : ""}
    </div>
    ${renderCenteredReadmeModalHtml()}
    <div class="readme-lightbox" id="readmeLightbox" hidden>
      <img id="readmeLightboxImg" alt="" />
      <span class="readme-lightbox-hint">点击任意处关闭预览</span>
    </div>
  `;
}

let readmeEscBound = false;

export function bindStoreDrawerEvents(): void {
  const drawer = document.getElementById("drawerBackdrop");
  const modal = document.getElementById("readmeModalBackdrop");
  const lightbox = document.getElementById("readmeLightbox");
  const lightboxImg = document.getElementById("readmeLightboxImg") as HTMLImageElement | null;

  const openLightbox = (src: string, alt = "") => {
    if (!lightbox || !lightboxImg || !src) return;
    lightboxImg.src = src;
    lightboxImg.alt = alt;
    lightbox.hidden = false;
  };
  if (lightbox && lightboxImg) {
    lightbox.onclick = () => {
      lightbox.hidden = true;
      lightboxImg.src = "";
    };
  }

  const bindExtLinks = (root: HTMLElement | null) => {
    root?.querySelectorAll<HTMLElement>("[data-ext-url]").forEach((el) => {
      el.onclick = (e) => {
        e.preventDefault();
        e.stopPropagation();
        const url = el.dataset.extUrl || "";
        if (!url) return;
        void openExternalUrl(url).catch((err) => { showToast(`打开链接失败：${String(err)}`); });
      };
    });
  };
  bindExtLinks(drawer);
  bindExtLinks(modal);

  drawer?.querySelectorAll<HTMLButtonElement>("[data-install-pkg]").forEach((btn) => {
    btn.onclick = async (e) => {
      e.stopPropagation();
      await triggerInstallCheck(btn.dataset.installPkg || "");
    };
  });

  drawer?.querySelector<HTMLButtonElement>("#btnOpenDrawerReadme")?.addEventListener("click", (e) => {
    const appId = (e.currentTarget as HTMLButtonElement).dataset.readmeAppId || "";
    if (appId) openReadmeModalForApp(appId);
  });

  drawer?.querySelectorAll<HTMLImageElement>("[data-zoom-src]").forEach((img) => {
    img.onclick = (e) => {
      e.stopPropagation();
      openLightbox(img.dataset.zoomSrc || img.src, img.alt);
    };
  });

  document.getElementById("btnCloseDrawer")?.addEventListener("click", () => {
    state.drawerAppId = null;
    requestOverlayRender();
  });

  drawer?.addEventListener("click", (e) => {
    if (e.target === e.currentTarget) {
      state.drawerAppId = null;
      requestOverlayRender();
    }
  });

  // Centered README Modal bindings
  if (modal) {
    modal.querySelector<HTMLButtonElement>("#btnCloseReadmeModal")?.addEventListener("click", () => {
      state.readmeModalAppId = null;
      requestOverlayRender();
    });
    modal.addEventListener("click", (e) => {
      if (e.target === e.currentTarget) {
        state.readmeModalAppId = null;
        requestOverlayRender();
      }
    });
    modal.querySelector<HTMLButtonElement>("#btnRefreshReadmeModal")?.addEventListener("click", (e) => {
      const slug = (e.currentTarget as HTMLButtonElement).dataset.readmeSlug || "";
      if (slug) void ensureReadmeLoaded(slug, true);
    });
    modal.querySelector<HTMLButtonElement>("#btnRetryReadme")?.addEventListener("click", (e) => {
      const slug = (e.currentTarget as HTMLButtonElement).dataset.readmeSlug || "";
      if (slug) void ensureReadmeLoaded(slug, true);
    });
    modal.querySelectorAll<HTMLElement>("[data-readme-anchor]").forEach((el) => {
      el.onclick = (e) => {
        e.preventDefault();
        const rawAnchor = decodeURIComponent(el.dataset.readmeAnchor || "").toLowerCase();
        if (!rawAnchor) return;
        const prose = modal.querySelector<HTMLElement>(".readme-prose");
        if (!prose) return;
        const headings = Array.from(prose.querySelectorAll<HTMLElement>("h1,h2,h3,h4,h5,h6"));
        const target = headings.find((h) => h.id.toLowerCase() === rawAnchor)
          || headings.find((h) => (h.textContent || "").trim().toLowerCase().replace(/\s+/g, "-") === rawAnchor);
        if (target) target.scrollIntoView({ behavior: "smooth", block: "start" });
      };
    });
    modal.querySelectorAll<HTMLButtonElement>("[data-copy-code]").forEach((btn) => {
      btn.onclick = (e) => {
        e.preventDefault();
        const codeEl = btn.closest(".readme-code-block")?.querySelector("pre code");
        const text = codeEl?.textContent || "";
        if (!text) return;
        void navigator.clipboard.writeText(text).then(() => {
          const orig = btn.textContent || "复制";
          btn.textContent = "已复制";
          btn.classList.add("copied");
          showToast("已复制代码块到剪贴板");
          window.setTimeout(() => {
            btn.textContent = orig;
            btn.classList.remove("copied");
          }, 1400);
        }).catch(() => { showToast("复制失败，请手动选中复制"); });
      };
    });
    modal.querySelectorAll<HTMLImageElement>(".readme-prose img.readme-img").forEach((img) => {
      img.style.cursor = "zoom-in";
      img.onclick = (e) => {
        if (img.closest("a[data-ext-url]")) return;
        e.preventDefault();
        e.stopPropagation();
        openLightbox(img.currentSrc || img.src, img.alt || "");
      };
    });
  }

  if (!readmeEscBound) {
    readmeEscBound = true;
    window.addEventListener("keydown", (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      const lb = document.getElementById("readmeLightbox");
      if (lb && !lb.hidden) {
        lb.hidden = true;
        return;
      }
      if (state.readmeModalAppId) {
        state.readmeModalAppId = null;
        requestOverlayRender();
      }
    });
  }
}
