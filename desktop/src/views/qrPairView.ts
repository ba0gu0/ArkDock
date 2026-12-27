import { createLanQrToken, type QrPairTokenInfo } from "../api";
import { t, type ResolvedLocale } from "../i18n";
import { requestRender, state } from "../state";
import { escapeHtml } from "../utils/format";
import { renderQrSvg } from "../utils/qrSvg";

let expiryTimer: number | undefined;

function qrContent(token: QrPairTokenInfo, ips: string[], loc: ResolvedLocale): string {
  const port = token.port || state.lanStatus?.lanPort || 18996;
  const payload = `arkdock://pair?ips=${ips.join(",")}&port=${port}` +
    `&token=${encodeURIComponent(token.token)}&exp=${token.expiresAt}&v=4`;
  const time = new Intl.DateTimeFormat(loc, { timeStyle: "medium" })
    .format(token.expiresAt * 1000);
  return `
    <div class="qr-graphic">${renderQrSvg(payload, 224)}</div>
    <div class="row-sub">${t(loc, "qr.pair")}</div>
    <div class="qr-info">${t(loc, "qr.ttl", { time })}</div>
    <div class="qr-addresses mono">
      ${ips.map(ip => `<span>${escapeHtml(ip)}:${port}</span>`).join("")}
    </div>`;
}

export function renderLanQrModal(loc: ResolvedLocale): string {
  if (!state.showQrModal) return "";
  const token = state.qrPairToken;
  const fallback = state.lanStatus?.lanIp;
  const ips = token?.ips.length ? token.ips : (state.lanStatus?.lanIps || []);
  const addresses = ips.length || !fallback ? ips : [fallback];
  const expired = token && token.expiresAt * 1000 <= Date.now();
  const busy = state.busyQrToken;
  const ready = token && !expired && !busy && addresses.length;
  const message = busy ? "qr.issue" : expired ? "qr.expired" : "qr.failed";
  return `
    <div class="modal-backdrop open" id="lanQrBackdrop">
      <section class="modal-box qr-box" role="dialog" aria-modal="true" aria-labelledby="qrTitle">
        <div class="qr-heading">
          <h2 class="panel-title" id="qrTitle">${t(loc, "qr.title")}</h2>
          <button class="icon-action" id="btnCloseQrModal" aria-label="${t(loc, "qr.close")}">
            ×
          </button>
        </div>
        ${ready ? qrContent(token, addresses, loc)
          : `<div class="qr-message row-sub" role="status">${t(loc, message)}</div>`}
        ${busy ? "" : `<button class="btn ${ready ? "btn-secondary" : "btn-primary"}"
          id="btnRefreshQrToken">${t(loc, ready || expired ? "qr.refresh" : "qr.retry")}</button>`}
      </section>
    </div>`;
}

export function renderLanPinModal(loc: ResolvedLocale): string {
  const activePin = state.lanPinPair;
  if (!activePin) return "";
  const digits = activePin.pinInput.padEnd(6, " ").slice(0, 6).split("");
  const title = loc === "en" ? "LAN Security Pairing" : "局域网安全配对";
  const hint = loc === "en"
    ? `Connected to ${activePin.model} (${activePin.peerIp}). Enter the 6-digit PIN shown on your phone (valid 60s).`
    : `已连接 ${activePin.model}（${activePin.peerIp}），请输入手机屏幕显示的 6 位配对码（60 秒内有效）：`;
  const confirmText = activePin.busy
    ? (loc === "en" ? "Verifying…" : "验证中…")
    : (loc === "en" ? "Verify & Pair" : "验证配对");
  const cancelText = loc === "en" ? "Cancel" : "取消";
  return `
    <div class="modal-backdrop open" id="lanPinBackdrop">
      <section class="modal-box qr-box" role="dialog" aria-modal="true" aria-labelledby="lanPinTitle">
        <div class="qr-heading">
          <h2 class="panel-title" id="lanPinTitle">${title}</h2>
          <button class="icon-action" id="btnCloseLanPin" ${activePin.busy ? "disabled" : ""} aria-label="${cancelText}">
            ×
          </button>
        </div>
        <div class="row-sub">${escapeHtml(hint)}</div>
        <div class="pin-cells" id="lanPinCells" style="justify-content:center;">
          ${digits
            .map(
              (ch, i) =>
                `<input class="pin-cell" id="lanPinCell-${i}" data-pin-idx="${i}" maxlength="1" inputmode="numeric" value="${ch.trim()}" ${activePin.busy ? "disabled" : ""} />`
            )
            .join("")}
        </div>
        <div style="display:flex;gap:8px;justify-content:center;width:100%;">
          <button class="btn btn-secondary" id="btnCancelLanPin" ${activePin.busy ? "disabled" : ""}>${cancelText}</button>
          <button class="btn btn-primary" id="btnConfirmLanPin" ${activePin.busy ? "disabled" : ""}>${confirmText}</button>
        </div>
      </section>
    </div>`;
}

async function openOrRefreshQr(): Promise<void> {
  state.showQrModal = true;
  if (state.busyQrToken) {
    requestRender();
    return;
  }
  window.clearTimeout(expiryTimer);
  state.busyQrToken = true;
  state.qrPairToken = null;
  requestRender();
  try {
    const token = await createLanQrToken();
    state.qrPairToken = token;
    if (state.lanStatus && token.ips.length) {
      state.lanStatus = {
        ...state.lanStatus, lanIp: token.ips[0], lanIps: token.ips,
        lanPort: token.port || state.lanStatus.lanPort,
      };
    }
    expiryTimer = window.setTimeout(() => {
      if (state.showQrModal) requestRender();
    }, Math.max(0, token.expiresAt * 1000 - Date.now()) + 50);
  } catch (error) {
    console.warn("Unable to create a local pairing code", error);
  } finally {
    state.busyQrToken = false;
    requestRender();
  }
}

export function bindQrEvents(): void {
  const close = () => {
    state.showQrModal = false;
    requestRender();
  };
  const backdrop = document.getElementById("lanQrBackdrop");
  document.getElementById("btnToggleQrPair")?.addEventListener("click", openOrRefreshQr);
  document.getElementById("btnRefreshQrToken")?.addEventListener("click", openOrRefreshQr);
  document.getElementById("btnCloseQrModal")?.addEventListener("click", close);
  backdrop?.addEventListener("click", e => { if (e.target === backdrop) close(); });
  backdrop?.addEventListener("keydown", e => {
    if (e.key !== "Tab") return;
    e.preventDefault();
    const retry = document.getElementById("btnRefreshQrToken");
    const cancel = document.getElementById("btnCloseQrModal");
    (retry && document.activeElement !== retry ? retry : cancel)?.focus();
  });
}
