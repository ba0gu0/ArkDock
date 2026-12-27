import { t } from "../i18n";
import { navIconSvg } from "./icons";
import type { DeviceInfo } from "../api";
import { requestRender, state, type TabId } from "../state";
import { escapeHtml } from "../utils/format";

export interface CustomSelectOption {
  value: string;
  label: string;
  sub?: string;
  iconSrc?: string;
}

export function renderCustomSelect(opts: {
  id: string;
  value: string;
  options: CustomSelectOption[];
  variant: "toolbar" | "setting";
  ariaLabel: string;
}): string {
  const isOpen = state.openDropdown === opts.id;
  const active = opts.options.find((o) => o.value === opts.value) || opts.options[0];
  const art = (src?: string) => src
    ? `<img class="cselect-device-art" src="${escapeHtml(src)}" alt="" width="24" height="24"/>` : "";
  const chevSvg = `<svg class="cselect-chev" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><polyline points="6 9 12 15 18 9"/></svg>`;
  const checkSvg = `<svg class="cselect-check" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><polyline points="20 6 9 17 4 12"/></svg>`;

  return `
    <div class="cselect ${opts.variant === "toolbar" ? "cselect-toolbar" : "cselect-setting"} ${isOpen ? "open" : ""}" data-cselect-root="${opts.id}">
      <button type="button" class="cselect-trigger" id="${opts.id}" data-cselect-toggle="${opts.id}" aria-haspopup="listbox" aria-expanded="${isOpen ? "true" : "false"}" aria-label="${opts.ariaLabel}">
        ${art(active?.iconSrc)}
        <span class="cselect-label">${active ? escapeHtml(active.label) : "-"}</span>
        ${chevSvg}
      </button>
      ${isOpen ? `
        <div class="cselect-menu" role="listbox" aria-label="${opts.ariaLabel}">
          ${opts.options.map((o) => `
            <button type="button" tabindex="-1" class="cselect-opt ${o.value === opts.value ? "selected" : ""}" role="option" aria-selected="${o.value === opts.value ? "true" : "false"}" data-cselect-id="${opts.id}" data-cselect-val="${escapeHtml(o.value)}">
              ${art(o.iconSrc)}
              <span class="cselect-opt-main">
                <span>${escapeHtml(o.label)}</span>
                ${o.sub ? `<span class="cselect-opt-sub">${escapeHtml(o.sub)}</span>` : ""}
              </span>
              ${o.value === opts.value ? checkSvg : `<span style="width:14px;flex-shrink:0;"></span>`}
            </button>
          `).join("")}
        </div>
      ` : ""}
    </div>
  `;
}

let toastTimer: number | null = null;
let taskResetTimer: number | null = null;

export function showToast(msg: string): void {
  const el = document.getElementById("toast");
  if (!el) return;
  el.textContent = msg;
  el.classList.add("show");
  if (toastTimer !== null) window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => {
    el.classList.remove("show");
    toastTimer = null;
  }, 3000);
}

export function dismissTaskStatus(): void {
  if (taskResetTimer !== null) {
    window.clearTimeout(taskResetTimer);
    taskResetTimer = null;
  }
  state.taskActive = false;
  state.taskState = "idle";
  requestRender();
}

export function setTaskStatus(title: string, sub: string, pct: number, done = false): void {
  const prevActive = state.taskActive;
  const prevState = state.taskState;
  const nextState: "running" | "done" | "error" = done ? "done" : pct >= 100 ? "error" : "running";
  state.taskActive = true;
  state.taskTitle = title;
  state.taskSub = sub;
  state.taskPct = Math.max(0, Math.min(100, pct));
  state.taskState = nextState;
  if (taskResetTimer !== null) {
    window.clearTimeout(taskResetTimer);
    taskResetTimer = null;
  }
  if (nextState === "done") {
    taskResetTimer = window.setTimeout(() => {
      taskResetTimer = null;
      state.taskActive = false;
      state.taskState = "idle";
      requestRender();
    }, 4000);
  }
  const tEl = document.getElementById("sbTaskTitleText");
  const sEl = document.getElementById("sbTaskSub");
  const pEl = document.getElementById("sbTaskPct");
  const fEl = document.getElementById("sbTaskFill");
  if (!prevActive || prevState !== nextState || !tEl || !fEl) {
    requestRender();
    return;
  }
  tEl.textContent = title;
  if (sEl) {
    sEl.textContent = sub;
    sEl.title = sub;
  }
  if (pEl) pEl.textContent = `${Math.round(state.taskPct)}%`;
  fEl.style.width = `${state.taskPct}%`;
  fEl.style.background =
    nextState === "done" ? "var(--green-dot)" : nextState === "error" ? "var(--red)" : "var(--brand)";
}

function renderSidebarTaskFooter(loc: "zh" | "en"): string {
  const dotCls =
    state.taskState === "done" ? "dot-ok" : state.taskState === "error" ? "dot-err" : "dot-brand";
  const barColor =
    state.taskState === "done"
      ? "var(--green-dot)"
      : state.taskState === "error"
        ? "var(--red)"
        : "var(--brand)";
  return `
    <div class="sidebar-footer sidebar-footer-task">
      <div class="footer-task-head">
        <span class="footer-task-title" id="sbTaskTitle">
          <span class="footer-dot ${dotCls}"></span>
          <span class="footer-ellipsis" id="sbTaskTitleText">${escapeHtml(state.taskTitle)}</span>
        </span>
        ${state.taskState === "running"
          ? `<span class="footer-task-pct" id="sbTaskPct">${Math.round(state.taskPct)}%</span>`
          : `<button class="footer-dismiss-btn" id="btnDismissSidebarTask" title="${loc === "zh" ? "收起" : "Dismiss"}">×</button>`
        }
      </div>
      <div class="footer-sub footer-ellipsis" id="sbTaskSub" title="${escapeHtml(state.taskSub)}">${escapeHtml(state.taskSub)}</div>
      <div class="progress-track">
        <div class="progress-fill" id="sbTaskFill" style="width:${state.taskPct}%;background:${barColor}"></div>
      </div>
    </div>
  `;
}

export function renderSidebarFooter(
  loc: "zh" | "en",
  activeDevice: DeviceInfo | undefined,
  renewBadge: number
): string {
  if (state.taskActive) {
    return renderSidebarTaskFooter(loc);
  }

  const avatarChar = state.loggedIn
    ? (state.userName || "A").trim().slice(0, 1).toUpperCase()
    : "?";
  const accountTitle = state.loggedIn
    ? state.userName
    : t(loc, "nav.login");
  const accountSub = state.loggedIn
    ? state.realName
      ? loc === "zh"
        ? `实名 365 天 · ${state.oauthCountry}`
        : `Verified 365d · ${state.oauthCountry}`
      : loc === "zh"
        ? `短周期 14 天 · ${state.oauthCountry}`
        : `Short-term 14d · ${state.oauthCountry}`
    : t(loc, "nav.loginNote");

  const hasExpired = state.managed.some((m) => m.daysLeft <= 0);
  const minDays = state.managed.length ? Math.min(...state.managed.map((m) => m.daysLeft)) : null;
  let row2Tab: TabId = "bootstrap";
  let row2Dot = "dot-muted";
  let row2Label = "";

  if (renewBadge > 0) {
    row2Tab = "renew";
    row2Dot = hasExpired ? "dot-err" : "dot-warn";
    row2Label = loc === "zh" ? `${renewBadge} 个应用待续签` : `${renewBadge} due to renew`;
  } else if (activeDevice?.connected) {
    if (state.managed.length > 0 && minDays !== null) {
      row2Tab = "renew";
      row2Dot = "dot-ok";
      row2Label =
        loc === "zh"
          ? `已管 ${state.managed.length} 应用 · 最短 ${minDays} 天`
          : `${state.managed.length} apps · min ${minDays}d`;
    } else {
      row2Tab = "bootstrap";
      row2Dot = "dot-ok";
      const ch = activeDevice.transport === "wireless" ? (loc === "zh" ? "无线已连" : "Wi-Fi") : (loc === "zh" ? "USB 已连" : "USB");
      row2Label = state.lanStatus?.running
        ? (loc === "zh" ? `${ch} · 局域网就绪` : `${ch} · LAN ready`)
        : `${ch} · ${activeDevice.shortUdid}`;
    }
  } else {
    row2Tab = "bootstrap";
    row2Dot = "dot-muted";
    row2Label = state.lanStatus?.running
      ? (loc === "zh" ? "等待设备 · 局域网待命" : "No device · LAN ready")
      : (loc === "zh" ? "等待设备连接" : "Waiting for device");
  }

  const miniAvatarInner =
    state.loggedIn && state.avatarUrl
      ? `<img class="account-avatar-img" src="${escapeHtml(state.avatarUrl)}" alt="" referrerpolicy="no-referrer" onerror="this.style.display='none';if(this.nextElementSibling)this.nextElementSibling.style.display='inline';" /><span style="display:none;">${escapeHtml(avatarChar)}</span>`
      : state.loggedIn ? escapeHtml(avatarChar) : navIconSvg("account");

  return `
    <div class="sidebar-footer">
      <button class="mini-account-card ${state.loggedIn ? "" : "signed-out"}" data-tab="account" title="${escapeHtml(accountTitle)}">
        <span class="avatar-circle">${miniAvatarInner}</span>
        <span style="min-width:0;flex:1;display:flex;flex-direction:column;">
          <span class="footer-ellipsis" style="font-size:12px;font-weight:600;color:var(--text-1);">${escapeHtml(accountTitle)}</span>
          <span class="footer-ellipsis" style="font-size:11px;color:var(--text-3);">${escapeHtml(accountSub)}</span>
        </span>
      </button>
      <button class="footer-row-btn" data-tab="${row2Tab}" title="${escapeHtml(row2Label)}">
        <span class="footer-row-left">
          <span class="footer-dot ${row2Dot}"></span>
          <span class="footer-ellipsis">${escapeHtml(row2Label)}</span>
        </span>
      </button>
    </div>
  `;
}
