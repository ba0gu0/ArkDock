import { addRepo, loadDefaultSource, pickLocalFile, removeRepo, syncStoreSources } from "../api";
import { executeInstallPipeline, triggerInstallCheck } from "../services/installFlow";
import { isModalBusy, openConfirmModal, requestOverlayRender, requestRender, state } from "../state";
import { showToast } from "../ui/widgets";
import { escapeHtml, suggestCoexistBundleName } from "../utils/format";
import { bindAccountModalEvents, renderAccountModals } from "./accountModalsView";

function renderConflictModal(): string {
  const isRelease = state.conflictProvisionType.toLowerCase() === "release";
  const isAppGallery = state.conflictDistributionType.toLowerCase() === "app_gallery";
  const isSameAccountDebug = !isRelease && state.conflictSameAccount;
  const coexistPkg = suggestCoexistBundleName(state.conflictBundle);

  const titleHtml = isRelease
    ? `<div style="font-size:16px;font-weight:800;color:var(--red)">${isAppGallery ? "检测到应用市场正式版（release）" : "检测到发布签名版（release）"}</div>`
    : isSameAccountDebug
      ? `<div style="font-size:16px;font-weight:800;color:var(--brand)">检测到同华为账号的另一张调试证书</div>`
      : `<div style="font-size:16px;font-weight:800;color:var(--amber,#d97706)">检测到未匹配的调试签名证书</div>`;

  const noticeBoxStyle = isRelease
    ? "padding:10px 12px;border-radius:8px;background:rgba(239,68,68,0.09);border:1px solid rgba(239,68,68,0.28);font-size:12px;color:var(--text-1);line-height:1.6;"
    : isSameAccountDebug
      ? "padding:10px 12px;border-radius:8px;background:rgba(10,89,247,0.08);border:1px solid rgba(10,89,247,0.24);font-size:12px;color:var(--text-1);line-height:1.6;"
      : "padding:10px 12px;border-radius:8px;background:rgba(245,158,11,0.10);border:1px solid rgba(245,158,11,0.30);font-size:12px;color:var(--text-1);line-height:1.6;";

  const noticeBodyHtml = isRelease
    ? `<div><strong>调试签名无法覆盖 release 签名：</strong>${isAppGallery ? "该应用来自华为应用市场（app_gallery），" : "该应用采用 release 发布签名（含企业签名或发布证书自签），"}ArkDock 当前使用的个人调试证书（debug）无法直接覆盖。</div><div>如需保留原应用和数据，请选择<strong>等长改包名共存安装</strong>；如必须使用原包名，请<strong>先自行在手机桌面手动卸载原应用（手动卸载会清空数据）</strong>后再重新检测安装。</div>`
    : isSameAccountDebug
      ? `<div><strong>已在本账号证书池中匹配到该签名指纹：</strong></div><div>• 在 HarmonyOS NEXT API 26 真机实测中，同一华为账号换调试证书<strong>直接覆盖会保留应用数据</strong>（后续系统版本策略不绝对保证）。</div><div>• 覆盖后会更新 <code>appId</code> 与签名指纹，依赖签名指纹鉴权的第三方 SDK 及手机端旧 <code>.p7b</code> 续签缓存会受影响。</div>`
      : `<div><strong>未在当前账号现存证书池中匹配到该指纹：</strong></div><div>• <strong>若为同一华为账号已删除的旧调试证</strong>：API 26 真机实测直接覆盖可保留应用数据，仅更新 <code>appId</code> 与签名指纹。</div><div>• <strong>若为其他华为账号签名</strong>：按鸿蒙签名校验机制预计会被系统拒装（尚未做双账号真机实测），涉及重要数据时建议优先改包名共存或先自行备份。</div>`;

  return `
    <div class="modal-backdrop ${state.activeModal === "conflict" ? "open" : ""}" data-modal-backdrop>
      <div class="modal-box">
        ${titleHtml}
        <div style="font-size:12.5px;color:var(--text-2);line-height:1.55">
          目标包名 <code>${escapeHtml(state.conflictBundle)}</code>：${escapeHtml(state.conflictReason)}
        </div>
        <div style="${noticeBoxStyle}">
          ${noticeBodyHtml}
        </div>
        ${isSameAccountDebug ? `
          <div class="choice-card safe">
            <div style="font-size:13px;font-weight:700;color:var(--brand)">方案 1 · 直接覆盖安装（同账号保留数据，推荐）</div>
            <div style="display:flex;justify-content:flex-end;gap:8px;">
              <button class="btn btn-secondary btn-sm" data-close-modal>取消</button>
              <button class="btn btn-primary btn-sm" id="btnConfirmOverwrite">直接覆盖安装</button>
            </div>
          </div>
          <div class="choice-card">
            <div style="font-size:13px;font-weight:700;color:var(--text-1)">方案 2 · 改包名共存安装（独立沙箱，不影响原版签名）</div>
            <button class="btn btn-secondary btn-sm" id="btnCoexistInstall">使用等长共存包名 ${coexistPkg} 安装</button>
          </div>
        ` : `
          <div class="choice-card safe">
            <div style="font-size:13px;font-weight:700;color:var(--brand)">方案 1 · 改包名共存安装（保留原版与数据，推荐）</div>
            <button class="btn btn-primary btn-sm" id="btnCoexistInstall">使用等长共存包名 ${coexistPkg} 安装</button>
          </div>
          ${isRelease ? `
            <div class="choice-card">
              <div style="font-size:13px;font-weight:700;color:var(--text-1)">方案 2 · 自行卸载原应用后，按原包名安装</div>
              <div style="display:flex;justify-content:flex-end;gap:8px;">
                <button class="btn btn-secondary btn-sm" data-close-modal>取消</button>
                <button class="btn btn-primary btn-sm" id="btnRecheckConflictInstall">我已手动卸载，重新检测安装</button>
              </div>
            </div>
          ` : `
            <div class="choice-card">
              <div style="font-size:13px;font-weight:700;color:var(--text-1)">方案 2 · 原包名尝试直接覆盖 / 卸载后重装</div>
              <div style="display:flex;justify-content:flex-end;gap:8px;flex-wrap:wrap;">
                <button class="btn btn-secondary btn-sm" data-close-modal>取消</button>
                <button class="btn btn-secondary btn-sm" id="btnRecheckConflictInstall">已手动卸载，重检安装</button>
                <button class="btn btn-primary btn-sm" id="btnConfirmOverwrite">直接覆盖安装</button>
              </div>
            </div>
          `}
        `}
      </div>
    </div>
  `;
}

function formatRepoUpdatedLabel(raw: string): string {
  const trimmed = (raw || "").trim();
  if (!trimmed) return "";
  if (trimmed.startsWith("ts:")) {
    const secs = Number(trimmed.slice(3));
    if (Number.isFinite(secs) && secs > 0) {
      const d = new Date(secs * 1000);
      const pad = (n: number) => String(n).padStart(2, "0");
      return `更新于 ${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
    }
  }
  return trimmed;
}

function renderRepoModal(): string {
  const modalBusy = state.busyRepoAdd || state.busyRepoSync;
  const syncNoticeStyle = state.repoSyncHasError
    ? "padding:8px 10px;border-radius:8px;background:rgba(245,158,11,0.10);border:1px solid rgba(245,158,11,0.32);font-size:12px;color:var(--text-1);line-height:1.5;"
    : "padding:8px 10px;border-radius:8px;background:rgba(10,89,247,0.08);border:1px solid rgba(10,89,247,0.22);font-size:12px;color:var(--text-1);line-height:1.5;";
  return `
    <div class="modal-backdrop ${state.activeModal === "repo" ? "open" : ""}" data-modal-backdrop>
      <div class="modal-box">
        <div style="display:flex;justify-content:space-between;align-items:center;gap:8px;">
          <div style="font-size:16px;font-weight:800">管理开源软件源 (JSON)</div>
          <div style="display:flex;align-items:center;gap:6px;">
            <button class="btn btn-soft-brand btn-sm" id="btnSyncAllRepos" ${modalBusy ? "disabled" : ""}>
              ${state.busyRepoSync && state.busyRepoSyncUrl === "__all__" ? "正在更新全部源…" : "更新全部源"}
            </button>
            <button class="btn btn-secondary btn-sm" data-close-modal ${modalBusy ? "disabled" : ""}>关闭</button>
          </div>
        </div>
        <div style="font-size:12px;color:var(--text-2);line-height:1.5;">
          在这里拉取并更新软件源目录（失败时自动保留上次成功的历史内容，不会清空商店列表）；商店页「检查更新」仅核对手机已安装应用的版本。
        </div>
        ${state.repoSyncMessage ? `<div style="${syncNoticeStyle}">${escapeHtml(state.repoSyncMessage)}</div>` : ""}
        <div style="display:flex;flex-direction:column;gap:8px;max-height:240px;overflow:auto;">
          ${state.repos.map((r) => {
            const kindLabel = r.builtin
              ? "官方远程源"
              : r.url.startsWith("http://") || r.url.startsWith("https://")
                ? "远程 JSON"
                : "本地 JSON";
            const updatedLabel = formatRepoUpdatedLabel(r.updated);
            const syncErr = state.repoSyncErrors[r.url] || "";
            const isSyncingThis = state.busyRepoSync && state.busyRepoSyncUrl === r.url;
            return `
              <div class="check-row" style="align-items:flex-start;">
                <div style="min-width:0;flex:1;">
                  <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
                    <span style="font-size:13px;font-weight:700">${escapeHtml(r.name)}</span>
                    <span class="pill ${r.builtin ? "pill-blue" : "pill-muted"}">${kindLabel}</span>
                    <span class="row-sub">${r.apps} 个应用${updatedLabel ? ` · ${escapeHtml(updatedLabel)}` : ""}</span>
                  </div>
                  <div style="font-size:11px;color:var(--text-3);font-family:var(--font-mono);word-break:break-all;margin-top:2px;">${escapeHtml(r.url)}</div>
                  ${syncErr ? `<div style="font-size:11px;color:var(--amber,#d97706);margin-top:3px;">更新失败（已保留历史内容）：${escapeHtml(syncErr)}</div>` : ""}
                </div>
                <div style="display:flex;align-items:center;gap:6px;flex-shrink:0;">
                  <button class="btn btn-secondary btn-sm" data-sync-repo="${escapeHtml(r.url)}" ${modalBusy ? "disabled" : ""}>
                    ${isSyncingThis ? "更新中…" : "更新"}
                  </button>
                  ${r.builtin ? "" : `<button class="btn btn-secondary btn-sm" style="color:var(--red)" data-rm-repo="${escapeHtml(r.url)}" ${modalBusy ? "disabled" : ""}>移除</button>`}
                </div>
              </div>
            `;
          }).join("")}
        </div>
        <div style="display:flex;flex-direction:column;gap:8px;border-top:1px solid var(--border);padding-top:12px;">
          <input class="text-input" id="newRepoNameInput" value="${escapeHtml(state.repoNameDraft)}" placeholder="软件源名称（留空则自动读取 JSON 内 repoName）" />
          <div style="display:flex;gap:8px;">
            <input class="text-input mono" style="flex:1;" id="newRepoUrlInput" value="${escapeHtml(state.repoUrlDraft)}" placeholder="远程 https://.../source.json 或本地路径" />
            <button class="btn btn-secondary btn-sm" id="btnPickLocalRepoJson" ${modalBusy ? "disabled" : ""}>选择本地 JSON…</button>
          </div>
          ${state.repoError ? `<div style="font-size:12px;color:var(--red);">${escapeHtml(state.repoError)}</div>` : ""}
          <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
            <button class="btn-link-inline" id="btnToggleRepoSchema">${state.showRepoSchemaExample ? "收起 JSON 格式示例" : "查看 JSON 格式示例"}</button>
            <button class="btn btn-primary btn-sm" id="btnAddRepoConfirm" ${modalBusy ? "disabled" : ""}>
              ${state.busyRepoAdd ? "正在校验并解析 JSON…" : "添加并解析软件源"}
            </button>
          </div>
          ${state.showRepoSchemaExample ? `
            <pre class="json-example-box">{
  "repoName": "我的社区软件源",
  "apps": [{
    "id": "demo-app",
    "name": "示例应用",
    "originalBundleName": "com.example.app",
    "updateUrl": "https://github.com/owner/repo/releases/latest/download/update.json",
    "summary": "支持 GitHub Release 仓库地址或工具自带的 update.json 清单"
  }]
}</pre>
          ` : ""}
        </div>
      </div>
    </div>
  `;
}

function renderConfirmActionModal(): string {
  const c = state.pendingConfirm;
  return `
    <div class="modal-backdrop ${state.activeModal === "confirmAction" && c ? "open" : ""}" data-modal-backdrop>
      ${c ? `
        <div class="modal-box" style="width:420px;max-width:92vw;">
          <div style="font-size:15.5px;font-weight:800;color:${c.danger ? "var(--red)" : "var(--text-1)"};">${escapeHtml(c.title)}</div>
          <div style="font-size:12.5px;color:var(--text-2);line-height:1.55;">${escapeHtml(c.message)}</div>
          <div style="display:flex;justify-content:flex-end;gap:8px;">
            <button class="btn btn-secondary btn-sm" data-close-modal>取消</button>
            <button class="btn ${c.danger ? "btn-danger" : "btn-primary"} btn-sm" id="btnConfirmPendingAction">${escapeHtml(c.confirmLabel)}</button>
          </div>
        </div>
      ` : ""}
    </div>
  `;
}

export function renderModalsHtml(): string {
  return `${renderConflictModal()}${renderRepoModal()}${renderAccountModals()}${renderConfirmActionModal()}`;
}

function bindConflictAndRepoModalEvents(): void {
  const runRepoSync = async (targetUrl?: string): Promise<void> => {
    if (state.busyRepoSync || state.busyRepoAdd) return;
    state.busyRepoSync = true;
    state.busyRepoSyncUrl = targetUrl || "__all__";
    state.repoSyncHasError = false;
    state.repoSyncMessage = targetUrl ? "正在更新选定软件源…" : "正在更新全部软件源…";
    requestOverlayRender();
    try {
      const res = await syncStoreSources(targetUrl, state.selectedUdid || undefined);
      state.repos = res.repos;
      if (res.apps.length > 0 || res.repos.length === 0) {
        state.apps = res.apps;
      }
      const nextErrors: Record<string, string> = targetUrl ? { ...state.repoSyncErrors } : {};
      for (const r of res.results) {
        if (r.ok) {
          delete nextErrors[r.url];
        } else {
          nextErrors[r.url] = r.error || "加载失败";
        }
      }
      state.repoSyncErrors = nextErrors;
      state.repoSyncHasError = res.failed > 0;
      state.repoSyncMessage = res.summary;
      showToast(res.summary);
    } catch (e) {
      state.repoSyncHasError = true;
      state.repoSyncMessage = `软件源更新失败，已保留历史内容：${String(e)}`;
      showToast(state.repoSyncMessage);
    } finally {
      state.busyRepoSync = false;
      state.busyRepoSyncUrl = "";
      requestRender();
    }
  };

  document.getElementById("btnSyncAllRepos")?.addEventListener("click", () => {
    void runRepoSync();
  });

  document.querySelectorAll<HTMLButtonElement>("[data-sync-repo]").forEach((btn) => {
    btn.onclick = () => {
      const url = btn.dataset.syncRepo || "";
      if (url) void runRepoSync(url);
    };
  });

  document.getElementById("newRepoNameInput")?.addEventListener("input", (e) => { state.repoNameDraft = (e.target as HTMLInputElement).value; });
  const repoUrlInput = document.getElementById("newRepoUrlInput") as HTMLInputElement | null;
  repoUrlInput?.addEventListener("input", (e) => { state.repoUrlDraft = (e.target as HTMLInputElement).value; });
  repoUrlInput?.addEventListener("keydown", (e) => { if (e.key === "Enter") document.getElementById("btnAddRepoConfirm")?.click(); });

  document.getElementById("btnPickLocalRepoJson")?.addEventListener("click", async () => {
    const picked = await pickLocalFile("选择本地 JSON 软件源", ["json"]);
    if (picked) {
      state.repoUrlDraft = picked;
      if (repoUrlInput) repoUrlInput.value = picked;
    }
  });

  document.getElementById("btnToggleRepoSchema")?.addEventListener("click", () => {
    state.showRepoSchemaExample = !state.showRepoSchemaExample;
    requestRender();
  });

  document.getElementById("btnAddRepoConfirm")?.addEventListener("click", async () => {
    if (state.busyRepoAdd) return;
    const url = state.repoUrlDraft.trim();
    if (!url) {
      state.repoError = "请输入远程 https://.../source.json 或本地 .json 文件路径";
      requestRender();
      return;
    }
    state.busyRepoAdd = true;
    state.repoError = "";
    requestRender();
    try {
      state.repos = await addRepo(state.repoNameDraft, url);
      state.apps = await loadDefaultSource(state.selectedUdid || undefined);
      state.repoNameDraft = "";
      state.repoUrlDraft = "";
      state.activeModal = null;
      showToast(`已解析并订阅软件源，当前商店共 ${state.apps.length} 个应用`);
    } catch (e) {
      state.repoError = String(e);
    } finally {
      state.busyRepoAdd = false;
      requestRender();
    }
  });

  document.querySelectorAll<HTMLButtonElement>("[data-rm-repo]").forEach((btn) => {
    btn.onclick = () => {
      const url = btn.dataset.rmRepo || "";
      if (!url) return;
      const repoName = state.repos.find((r) => r.url === url)?.name || url;
      openConfirmModal({
        title: "确认移除软件源",
        message: `移除「${repoName}」后，该源下的应用将从开源商店列表中移除（不影响手机已安装的应用）。`,
        confirmLabel: "确认移除",
        danger: true,
        onConfirm: async () => {
          try {
            state.repos = await removeRepo(url);
            if (state.storeRepoFilter === url) state.storeRepoFilter = "all";
            state.apps = await loadDefaultSource(state.selectedUdid || undefined);
            requestRender();
            showToast("已移除软件源并刷新应用列表");
          } catch (e) {
            showToast(`移除软件源失败：${String(e)}`);
          }
        },
      });
    };
  });

  document.getElementById("btnCoexistInstall")?.addEventListener("click", async () => {
    const target = suggestCoexistBundleName(state.conflictBundle);
    const pending = state.pendingInstall;
    state.activeModal = null;
    state.conflictBundle = "";
    state.pendingInstall = null;
    requestRender();
    await executeInstallPipeline({
      bundleName: target,
      displayName: pending ? `${pending.displayName} (共存版)` : target,
      sourceType: pending?.sourceType || "本地自签",
      versionName: pending?.versionName,
      sizeMb: pending?.sizeMb,
      localHapPath: pending?.localHapPath,
      remoteHapUrl: pending?.remoteHapUrl,
      keepOriginalBundle: false,
    });
  });

  document.getElementById("btnRecheckConflictInstall")?.addEventListener("click", async () => {
    const target = state.conflictBundle;
    const pending = state.pendingInstall;
    state.activeModal = null;
    state.conflictBundle = "";
    state.conflictProvisionType = "";
    state.pendingInstall = null;
    requestRender();
    await triggerInstallCheck(target, pending || undefined);
  });

  document.getElementById("btnConfirmOverwrite")?.addEventListener("click", async () => {
    const target = state.conflictBundle;
    const pending = state.pendingInstall;
    state.activeModal = null;
    state.conflictBundle = "";
    state.conflictProvisionType = "";
    state.pendingInstall = null;
    requestRender();
    await executeInstallPipeline({
      bundleName: target,
      displayName: pending?.displayName || target,
      sourceType: pending?.sourceType || "本地自签",
      versionName: pending?.versionName,
      sizeMb: pending?.sizeMb,
      localHapPath: pending?.localHapPath,
      remoteHapUrl: pending?.remoteHapUrl,
      keepOriginalBundle: true,
    });
  });
}

export function bindModalEvents(): void {
  document.querySelectorAll<HTMLElement>("[data-close-modal]").forEach((btn) => {
    btn.onclick = () => {
      if (isModalBusy()) {
        showToast("当前操作正在执行，请稍候完成");
        return;
      }
      state.activeModal = null;
      state.pendingConfirm = null;
      requestRender();
    };
  });

  document.querySelectorAll<HTMLElement>("[data-modal-backdrop]").forEach((bd) => {
    bd.onclick = (e) => {
      if (e.target === bd) {
        if (isModalBusy()) {
          showToast("当前操作正在执行，请稍候完成");
          return;
        }
        state.activeModal = null;
        state.pendingConfirm = null;
        requestRender();
      }
    };
  });

  bindAccountModalEvents();
  bindConflictAndRepoModalEvents();
  document.getElementById("btnConfirmPendingAction")?.addEventListener("click", async () => {
    const action = state.pendingConfirm;
    state.pendingConfirm = null;
    state.activeModal = null;
    requestRender();
    if (action) {
      await action.onConfirm();
    }
  });
}
