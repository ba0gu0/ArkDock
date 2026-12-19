import { t } from "../i18n";
import { navIconSvg } from "../ui/icons";
import {
  oauthLogin,
  oauthRefresh,
} from "../api";
import { loadAgcCloudData } from "../services/installFlow";
import { applySessionSummary, requestRender, state } from "../state";
import { renderCustomSelect, setTaskStatus, showToast } from "../ui/widgets";
import { escapeHtml } from "../utils/format";
import { bindDevecoEvents, renderDevecoSection } from "./devecoSectionView";

function renderAccountHero(loc: "zh" | "en"): string {
  const en = loc === "en";
  const accountMetaParts: string[] = [];
  if (state.userId) accountMetaParts.push(`User ID: ${state.userId}`);
  if (state.teamId && state.teamId !== state.userId) accountMetaParts.push(`Team ID: ${state.teamId}`);
  if (state.oauthCountry) accountMetaParts.push(`${en ? "Region" : "站点"}: ${state.oauthCountry}`);
  const accountMetaLine = accountMetaParts.join(" · ");

  const initialChar = escapeHtml((state.userName || "A").trim().slice(0, 1).toUpperCase());
  const avatarInner =
    state.loggedIn && state.avatarUrl
      ? `<img class="account-avatar-img" src="${escapeHtml(state.avatarUrl)}" alt="" referrerpolicy="no-referrer" onerror="this.style.display='none';if(this.nextElementSibling)this.nextElementSibling.style.display='inline';" /><span style="display:none;">${initialChar}</span>`
      : state.loggedIn ? initialChar : navIconSvg("account");

  return `
    <section class="account-hero">
      <div style="display:flex;align-items:center;gap:14px;min-width:0;">
        <div class="account-avatar">${avatarInner}</div>
        <div style="min-width:0;">
          <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
            <span class="panel-title">${state.loggedIn ? escapeHtml(state.userName) : (en ? "Not Signed In to Huawei Developer" : "未登录华为开发者账号")}</span>
            ${state.loggedIn
              ? `<span class="${state.realName ? "state-ok" : "state-warn"}">${state.realName ? (en ? "Verified 365d" : "实名 365 天") : (en ? "Short-term 14d" : "短周期 14 天")}</span>`
              : `<span class="state-muted">${en ? "Region" : "站点"} ${escapeHtml(state.oauthCountry)}</span>`}
          </div>
          ${state.loggedIn && accountMetaLine ? `<div class="row-sub mono" style="margin-top:2px;word-break:break-all;">${escapeHtml(accountMetaLine)}</div>` : ""}
          ${state.loggedIn && state.certSha256 ? `<div class="row-sub mono" style="margin-top:2px;word-break:break-all;">${en ? "Cert SHA-256" : "签名指纹"}: ${escapeHtml(state.certSha256)}</div>` : ""}
          <div class="row-sub" style="margin-top:2px;">
            ${state.loggedIn
              ? (en ? "Used for desktop signing & optional initial sync; routine sync never overwrites mobile credentials (~/.arkdock/)." : "仅用于电脑端签名及首次装机可选同步；日常同步不再覆写手机端账号（凭据保存于 ~/.arkdock/）")
              : t(loc, "account.auth")}
          </div>
        </div>
      </div>
      <div style="display:flex;gap:8px;flex-shrink:0;flex-wrap:wrap;align-items:center;">
        ${!state.loggedIn ? `
          ${renderCustomSelect({
            id: "oauthCountrySelect",
            value: state.oauthCountry,
            variant: "setting",
            ariaLabel: en ? "OAuth Region" : "OAuth 站点区域",
            options: [
              { value: "CN", label: en ? "China (CN)" : "中国区 (CN)" },
              { value: "DE", label: en ? "Europe (DE)" : "欧洲区 (DE)" },
              { value: "SG", label: en ? "Asia-Pacific (SG)" : "亚太区 (SG)" },
              { value: "RU", label: en ? "Russia (RU)" : "俄罗斯 (RU)" },
            ],
          })}
          <button class="btn btn-primary btn-sm" id="btnOAuthLogin" ${state.busyOAuth ? "disabled" : ""}>
            ${state.busyOAuth ? (en ? "Waiting for Browser…" : "等待浏览器授权…") : (en ? "Huawei OAuth Sign In" : "华为 OAuth 登录")}
          </button>
        ` : `
          <button class="btn btn-secondary btn-sm" id="btnRefreshToken" ${state.busyOAuth ? "disabled" : ""}>
            ${state.busyOAuth ? (en ? "Refreshing…" : "刷新中…") : (en ? "Refresh Token" : "刷新 Token")}
          </button>
          <button class="btn btn-ghost-danger btn-sm" id="btnOpenSignOut">${en ? "Sign Out" : "注销"}</button>
        `}
      </div>
    </section>
  `;
}

function normHex(raw: string): string {
  return (raw || "").replace(/[:\-\s]/g, "").toLowerCase();
}

function renderAgcCertsSection(): string {
  const hasUsable = state.certs.some((c) => c.certType === "1" && (c.canDirectUse || c.paired));
  const activeFp = normHex(state.certSha256);
  let quotaBanner = "";
  if (state.loggedIn) {
    if (hasUsable) {
      quotaBanner = `
        <div class="row-sub" style="padding:8px 12px;margin-bottom:10px;border-radius:8px;background:rgba(16,185,129,0.10);color:var(--green,#10b981);">
          单证书自动托管已就绪：电脑签名与首次装机同步均使用当前生效证书；同华为账号换证书重签不影响应用数据。
        </div>
      `;
    } else if (state.debugCertCount >= state.maxDebugCerts) {
      quotaBanner = `
        <div class="row-sub" style="padding:8px 12px;margin-bottom:10px;border-radius:8px;background:rgba(59,130,246,0.10);color:var(--brand,#0a59f7);">
          云端调试槽位已满（${state.debugCertCount}/${state.maxDebugCerts}）：下次签名将按 DevEco 模式自动替换最旧证书并新建，同华为账号不影响应用数据，也可手动删除任意槽位。
        </div>
      `;
    }
  }

  const debugCerts = state.certs.filter((c) => c.certType === "1");
  const otherCerts = state.certs.filter((c) => c.certType !== "1");
  const emptySlots = Math.max(0, state.maxDebugCerts - debugCerts.length);

  return `
    <section class="panel">
      <div class="panel-head">
        <div style="display:flex;align-items:center;gap:10px;">
          <h2 class="panel-title">AGC 云端调试证书池</h2>
          <span class="pill ${state.debugCertCount >= state.maxDebugCerts ? "pill-amber" : "pill-blue"}">调试槽位 ${state.debugCertCount} / ${state.maxDebugCerts}</span>
        </div>
        <button class="btn btn-ghost btn-sm" id="btnRefreshAgcCerts" ${!state.loggedIn || state.busyCerts ? "disabled" : ""}>
          ${state.busyCerts ? "同步中…" : "刷新云端"}
        </button>
      </div>
      ${quotaBanner}
      ${!state.loggedIn ? `
        <div class="row-sub" style="padding:20px 0;text-align:center;">请先点击上方「华为 OAuth 登录」以管理 AGC 云端证书与设备</div>
      ` : state.certs.length === 0 ? `
        <div class="row-sub" style="padding:20px 0;text-align:center;">${state.busyCerts ? "正在从 AGC 拉取云端证书列表…" : "当前账号暂无云端证书，首次真机自签时将自动创建"}</div>
      ` : `
        <div class="slot-grid">
          ${debugCerts.map((c) => {
            const usable = Boolean(c.canDirectUse || c.paired);
            const cFp = normHex(c.sha256);
            const isActive =
              usable &&
              Boolean(activeFp && cFp && (cFp === activeFp || cFp.startsWith(activeFp) || activeFp.startsWith(cFp)));
            const sourceBadge = isActive
              ? "当前使用"
              : usable
                ? (c.mappingSource === "deveco_imported" ? "DevEco 可复用" : "本机可用")
                : "云端槽位";
            const badgeClass = isActive ? "pill-green" : usable ? "pill-blue" : "pill-muted";
            const shortSha = c.sha256 && c.sha256.length > 16 ? `${c.sha256.slice(0, 8)}…${c.sha256.slice(-6)}` : c.sha256 || "-";
            return `
              <div class="slot-box ${isActive ? "usable" : ""}">
                <div style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
                  <span style="font-weight:650;font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" title="${escapeHtml(c.certName || c.id)}">${escapeHtml(c.certName || c.id)}</span>
                  <span class="pill ${badgeClass}">${sourceBadge}</span>
                </div>
                <div class="row-sub mono" title="${escapeHtml(c.sha256 || "")}">SHA-256: ${escapeHtml(shortSha)}</div>
                <div style="display:flex;justify-content:space-between;align-items:center;margin-top:auto;padding-top:4px;">
                  <span class="row-sub mono">到期 ${escapeHtml(c.expireTime || "-")}</span>
                  <button class="btn btn-ghost-danger btn-sm" data-rm-cert="${escapeHtml(c.id)}" ${state.busyCerts ? "disabled" : ""}>删除</button>
                </div>
              </div>
            `;
          }).join("")}
          ${Array.from({ length: emptySlots }).map((_, idx) => `
            <div class="slot-box empty">
              <span class="row-sub">槽位 ${debugCerts.length + idx + 1} · 空闲可用</span>
            </div>
          `).join("")}
        </div>
        ${otherCerts.length > 0 ? `
          <div class="row-list" style="margin-top:12px;">
            ${otherCerts.map((c) => `
              <div class="list-row">
                <div style="min-width:0;flex:1;">
                  <div class="row-title" style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
                    <span>${escapeHtml(c.certName || c.id)}</span>
                    <span class="pill pill-muted">发布证书</span>
                  </div>
                  <div class="row-sub mono" style="word-break:break-all;">SHA-256: ${escapeHtml(c.sha256 || "-")} · 到期 ${escapeHtml(c.expireTime || "-")}</div>
                </div>
                <span class="row-sub">只读</span>
              </div>
            `).join("")}
          </div>
        ` : ""}
      `}
    </section>
  `;
}

function renderAgcDevicesSection(): string {
  if (!state.loggedIn) return "";
  return `
    <section class="panel">
      <div class="panel-head">
        <h2 class="panel-title">AGC 云端已注册调试设备</h2>
        <span class="panel-meta">已注册 ${state.agcDevices.length} / 100</span>
      </div>
      <div class="row-list">
        ${state.agcDevices.length === 0 ? `
          <div class="row-sub" style="padding:16px 0;text-align:center;">${state.busyCerts ? "正在拉取云端设备列表…" : "暂无云端已注册设备（首次真机自签时将自动注册 UDID）"}</div>
        ` : state.agcDevices.map((d) => `
          <div class="list-row">
            <div style="min-width:0;flex:1;">
              <div class="row-title">${escapeHtml(d.deviceName || "未命名设备")}</div>
              <div class="row-sub mono" style="word-break:break-all;">UDID ${escapeHtml(d.udid || d.shortUdid)} · 类型 ${escapeHtml(d.deviceType || "phone")}</div>
            </div>
            <span class="state-ok">已注册</span>
          </div>
        `).join("")}
      </div>
    </section>
  `;
}

export function renderAccountTab(loc: "zh" | "en" = "zh"): string {
  return `
    <div class="focused-stack">
      ${renderAccountHero(loc)}
      ${renderDevecoSection(loc)}
      ${renderAgcCertsSection()}
      ${renderAgcDevicesSection()}
    </div>
  `;
}

export function bindAccountEvents(): void {
  document.getElementById("btnOAuthLogin")?.addEventListener("click", async () => {
    if (state.busyOAuth) return;
    state.busyOAuth = true;
    setTaskStatus("等待华为浏览器授权…", `站点 ${state.oauthCountry}`, 30, false);
    requestRender();
    try {
      const session = await oauthLogin(state.oauthCountry);
      applySessionSummary(session);
      setTaskStatus("华为 OAuth 登录成功", session.userName, 100, true);
      showToast(`已登录华为开发者账号：${session.userName}`);
      requestRender();
      await loadAgcCloudData(true);
    } catch (e) {
      setTaskStatus("OAuth 登录未完成", String(e).slice(0, 36), 100, false);
      showToast(`华为 OAuth 登录失败：${String(e)}`);
    } finally {
      state.busyOAuth = false;
      requestRender();
    }
  });

  document.getElementById("btnRefreshToken")?.addEventListener("click", async () => {
    if (state.busyOAuth) return;
    state.busyOAuth = true;
    requestRender();
    try {
      const session = await oauthRefresh();
      applySessionSummary(session);
      showToast("已静默刷新华为 OAuth Token");
      await loadAgcCloudData(true);
    } catch (e) {
      showToast(`刷新 Token 失败：${String(e)}`);
    } finally {
      state.busyOAuth = false;
      requestRender();
    }
  });

  document.getElementById("btnRefreshAgcCerts")?.addEventListener("click", async () => {
    await loadAgcCloudData(false);
  });

  bindDevecoEvents();

  document.getElementById("btnOpenSignOut")?.addEventListener("click", () => {
    state.activeModal = "signOut";
    requestRender();
  });

  document.querySelectorAll<HTMLButtonElement>("[data-rm-cert]").forEach((btn) => {
    btn.onclick = () => {
      const id = btn.dataset.rmCert;
      if (!id || state.busyCerts) return;
      const cert = state.certs.find((c) => c.id === id);
      if (!cert) return;
      state.pendingDeleteCert = cert;
      state.activeModal = "deleteCert";
      requestRender();
    };
  });
}
