/**
 * [INPUT]: 依赖 ../api 的 scanDevecoStudio / importDevecoOAuth / importDevecoCert、../services/installFlow 的 loadAgcCloudData、../state 全局状态
 * [OUTPUT]: 导出 renderDevecoSection 与 bindDevecoEvents，负责 DevEco Studio 扫描、单选工程证书与一键复用导入
 * [POS]: views/accountView.ts 的子视图模块，承载 DevEco Studio 凭据与证书复用面板
 * [PROTOCOL]: 变更时更新此头部，然后检查 GEMINI.md
 */
import { importDevecoCert, importDevecoOAuth, scanDevecoStudio } from "../api";
import { loadAgcCloudData } from "../services/installFlow";
import { applySessionSummary, requestRender, state } from "../state";
import { showToast } from "../ui/widgets";
import { escapeHtml } from "../utils/format";

export function renderDevecoSection(loc: "zh" | "en"): string {
  const en = loc === "en";
  const scan = state.devecoScan;
  const certs = scan?.certs ?? [];
  const unlockedIndices = certs
    .map((c, idx) => (c.p12Unlocked ? idx : -1))
    .filter((idx) => idx >= 0);
  const selectedIdx =
    state.selectedDevecoCertIndices.find((idx) => unlockedIndices.includes(idx)) ??
    (unlockedIndices.length > 0 ? unlockedIndices[0] : -1);
  const selectedCerts = selectedIdx >= 0 ? [certs[selectedIdx]] : [];
  const hasOAuth = Boolean(scan?.oauth.hasSessionFile);
  const canOneClickImport = selectedCerts.length > 0 || hasOAuth;
  const busyImport = Boolean(state.busyDevecoImport);

  const certsHtml =
    certs.length > 0
      ? `
        <div class="row-list deveco-cert-list">
          ${certs.map((c, idx) => {
            const isSelected = c.p12Unlocked && idx === selectedIdx;
            const statusBadge = c.p12Unlocked
              ? `<span class="state-ok">${en ? "Decrypted · Verified" : "已解密 · 校验通过"}</span>`
              : c.decrypted
                ? `<span class="state-warn">${en ? "Decrypted · Unverified" : "已解密 · 校验待确认"}</span>`
                : `<span class="state-warn">${en ? "Decrypt Failed" : "解密失败"}</span>`;
            const base = c.storeFile.split(/[\\/]/).pop() || c.storeFile;
            const shortStore = base.length > 42 ? `${base.slice(0, 24)}…${base.slice(-14)}` : base;
            return `
              <div class="list-row deveco-cert-row ${isSelected ? "selected" : ""} ${!c.p12Unlocked ? "disabled" : ""}" data-toggle-deveco-cert="${idx}" role="radio" aria-checked="${isSelected ? "true" : "false"}">
                <span class="deveco-checkbox ${isSelected ? "checked" : ""}"></span>
                <div style="min-width:0;flex:1;">
                  <div class="row-title" style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
                    <span>${escapeHtml(c.projectName)}</span>
                    <span class="pill pill-blue">${escapeHtml(c.configName)} · ${escapeHtml(c.keyAlias)}</span>
                    ${statusBadge}
                  </div>
                  <div class="row-sub mono" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" title="${escapeHtml(c.storeFile)}">${escapeHtml(shortStore)} · ${en ? `${c.passwordLen}-char pwd` : `密码 ${c.passwordLen} 位`} · ${c.certFileExists ? (en ? "with .cer" : "含 .cer") : (en ? "no .cer" : "无 .cer")}</div>
                </div>
                ${isSelected ? `<span class="pill pill-blue" style="flex-shrink:0;">${en ? "Active Pick" : "导入此项"}</span>` : ""}
              </div>
            `;
          }).join("")}
        </div>
      `
      : scan
        ? `<div class="row-sub" style="padding:10px 0;text-align:center;">${en ? "No signing configs found in recent DevEco Studio projects" : "未在本机 DevEco Studio 最近工程中发现签名配置"}</div>`
        : "";

  const importSummary =
    selectedCerts.length > 0
      ? (hasOAuth && !state.loggedIn
        ? (en
          ? `Will reuse DevEco OAuth + "${selectedCerts[0].projectName}" as active signing cert`
          : `将复用 DevEco OAuth 并导入「${selectedCerts[0].projectName}」作为当前生效证书`)
        : (en
          ? `Will set "${selectedCerts[0].projectName}" as active signing cert (single-cert mode)`
          : `单证书模式：将导入「${selectedCerts[0].projectName}」设为当前生效调试证书`))
      : hasOAuth
        ? (en ? "Will reuse detected DevEco OAuth session only" : "仅复用检测到的 DevEco OAuth 会话（签名时自动建证）")
        : (en ? "Select a verified certificate to import" : "未检测到可直接复用的 DevEco 证书");

  const importBtnLabel = busyImport
    ? (en ? "Importing…" : "导入中…")
    : (en ? "One-Click Import" : "一键复用导入");

  return `
    <section class="panel">
      <div class="panel-head">
        <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
          <h2 class="panel-title">${en ? "Reuse DevEco Studio OAuth & Cert" : "一键复用 DevEco Studio 账号与证书"}</h2>
          ${scan?.oauth.ideDetected
            ? `<span class="state-ok">${en ? "Detected" : "已检测"} ${escapeHtml(scan.oauth.ideVersion)} · ${en ? "Region" : "站点"} ${escapeHtml(scan.oauth.countryCode)}</span>`
            : `<span class="state-muted">${en ? "Optional · avoids extra cloud slots" : "可选 · 直接复用 1 组证书免占新槽位"}</span>`}
        </div>
        <button class="btn btn-secondary btn-sm" id="btnScanDeveco" ${state.busyDevecoScan || busyImport ? "disabled" : ""}>
          ${state.busyDevecoScan ? (en ? "Scanning…" : "扫描中…") : scan ? (en ? "Rescan DevEco" : "重新扫描") : (en ? "Scan DevEco" : "扫描 DevEco")}
        </button>
      </div>
      <div class="row-sub" style="margin-bottom:10px;">
        ${scan
          ? escapeHtml(scan.oauth.note)
          : (en ? "Detect local DevEco Studio login session and pick 1 verified signing cert to reuse directly." : "自动检测本机 DevEco Studio 登录会话与工程签名，任选 1 组直接复用即可（无需管理多张证书）。")}
      </div>
      ${certsHtml}
      ${scan && (unlockedIndices.length > 0 || hasOAuth) ? `
        <div class="deveco-import-bar">
          <div style="display:flex;align-items:center;gap:10px;flex:1;min-width:0;">
            <span class="row-sub" style="flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${escapeHtml(importSummary)}</span>
          </div>
          <button class="btn btn-soft-brand btn-sm" id="btnDevecoOneClickImport" ${!canOneClickImport || busyImport || state.busyDevecoScan || state.busyOAuth ? "disabled" : ""}>
            ${importBtnLabel}
          </button>
        </div>
      ` : ""}
    </section>
  `;
}

export function bindDevecoEvents(): void {
  document.getElementById("btnScanDeveco")?.addEventListener("click", async () => {
    if (state.busyDevecoScan) return;
    state.busyDevecoScan = true;
    requestRender();
    try {
      const res = await scanDevecoStudio();
      state.devecoScan = res;
      const firstUnlocked = res.certs.findIndex((c) => c.p12Unlocked);
      state.selectedDevecoCertIndices = firstUnlocked >= 0 ? [firstUnlocked] : [];
      if (res.oauth.countryCode) {
        state.oauthCountry = res.oauth.countryCode;
      }
      showToast(`已扫描 DevEco Studio：发现 ${res.certs.length} 组工程证书${res.oauth.hasSessionFile ? "与 OAuth 会话" : ""}`);
    } catch (e) {
      showToast(`扫描 DevEco Studio 失败：${String(e)}`);
    } finally {
      state.busyDevecoScan = false;
      requestRender();
    }
  });

  document.querySelectorAll<HTMLElement>("[data-toggle-deveco-cert]").forEach((row) => {
    row.addEventListener("click", () => {
      const idx = Number(row.dataset.toggleDevecoCert ?? "-1");
      const item = state.devecoScan?.certs[idx];
      if (!item || !item.p12Unlocked || state.busyDevecoImport) return;
      state.selectedDevecoCertIndices = [idx];
      requestRender();
    });
  });

  document.getElementById("btnDevecoOneClickImport")?.addEventListener("click", async () => {
    const scan = state.devecoScan;
    if (!scan || state.busyDevecoImport || state.busyDevecoScan) return;
    const selectedCerts = state.selectedDevecoCertIndices
      .map((idx) => scan.certs[idx])
      .filter((c): c is NonNullable<typeof c> => Boolean(c && c.p12Unlocked));
    if (selectedCerts.length === 0 && !scan.oauth.hasSessionFile) return;

    state.busyDevecoImport = selectedCerts.length > 0 ? `0/${selectedCerts.length}` : "OAuth";
    requestRender();
    try {
      let oauthNote = "";
      let oauthImported = false;
      if (scan.oauth.hasSessionFile && (!state.loggedIn || selectedCerts.length === 0)) {
        const oauthRes = await importDevecoOAuth();
        applySessionSummary(oauthRes.session);
        if (oauthRes.countryCode) {
          state.oauthCountry = oauthRes.countryCode;
        }
        oauthImported = Boolean(oauthRes.imported);
        oauthNote = oauthRes.message;
      }

      let okCount = 0;
      let pairedCount = 0;
      const failed: string[] = [];
      for (let i = 0; i < selectedCerts.length; i++) {
        const cert = selectedCerts[i];
        state.busyDevecoImport = `${i + 1}/${selectedCerts.length}`;
        requestRender();
        try {
          const certRes = await importDevecoCert(cert.projectDir, cert.configName);
          applySessionSummary(certRes.session);
          okCount += 1;
          if (certRes.pairedWithAgc) pairedCount += 1;
        } catch (err) {
          failed.push(`${cert.projectName}: ${String(err)}`);
        }
      }

      if (selectedCerts.length === 0) {
        showToast(oauthNote || "已复用 DevEco OAuth 会话");
      } else if (failed.length === 0) {
        const pairInfo = pairedCount > 0 ? `（${pairedCount} 组已匹配云端槽位）` : "";
        const prefix = oauthImported ? "已一键复用 DevEco 账号并导入" : "已一键导入";
        showToast(`${prefix} ${okCount} 组 DevEco 证书${pairInfo}`);
      } else {
        showToast(`导入完成：成功 ${okCount} 组，失败 ${failed.length} 组（${failed[0]}）`);
      }

      if (state.loggedIn) {
        await loadAgcCloudData(true);
      }
    } catch (e) {
      showToast(`DevEco 一键导入失败：${String(e)}`);
    } finally {
      state.busyDevecoImport = "";
      requestRender();
    }
  });
}
