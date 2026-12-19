import { version } from "../../package.json";
import { t, type ResolvedLocale, type ThemePref } from "../i18n";
import { countUpgradeableDevices, getTabSubPill, getTabTitle } from "../services/shellMeta";
import { getActiveDevice, state } from "../state";
import { arkDockLogoSvg, navIconSvg, uiIconSvg } from "../ui/icons";
import { deviceArtUrl, resolveDeviceArtId } from "../ui/deviceArt";
import { renderCustomSelect, renderSidebarFooter } from "../ui/widgets";

function themeButton(loc: ResolvedLocale, mode: ThemePref): string {
  const active = state.themePref === mode;
  const key = mode === "system" ? "themeSystem" : mode === "dark" ? "themeDark" : "themeLight";
  const icon = mode === "system" ? "monitor" : mode === "dark" ? "moon" : "sun";
  return `<button class="theme-seg-btn ${active ? "active" : ""}" data-theme-pick="${mode}"
    aria-pressed="${active}" title="${t(loc, key)}" aria-label="${t(loc, key)}">
    ${uiIconSvg(icon)}
  </button>`;
}

export function sidebar(loc: ResolvedLocale, renewBadge: number): string {
  const activeDevice = getActiveDevice();
  const savedSidebarW = Math.min(
    320,
    Math.max(180, Number(localStorage.getItem("arkdock_sidebar_width") || 224) || 224)
  );
  return `
      <aside class="sidebar" id="appSidebar" style="width:${savedSidebarW}px;">
        <div class="brand-lockup">
          <div class="brand-mark" aria-hidden="true">${arkDockLogoSvg()}</div>
          <div>
            <div class="brand-title">${t(loc, "brandName")}</div>
            <div class="brand-ver">${loc === "zh" ? "ArkDock " : ""}v${version}</div>
          </div>
        </div>

        <div class="nav-group-label">${t(loc, "nav.tools")}</div>
        <nav class="nav-group" aria-label="${t(loc, "nav.tools")}">
          ${(() => {
            const upgradeCount = countUpgradeableDevices();
            const coreItems = [
              ["bootstrap", t(loc, "navBootstrap"),
                upgradeCount > 0 ? t(loc, "nav.updates", { n: upgradeCount }) : "", "blue"],
              ["store", t(loc, "navStore"), "", ""],
              ["localsign", t(loc, "navLocalSign"), "", ""],
              ["renew", t(loc, "navRenew"), renewBadge > 0 ? String(renewBadge) : "", "amber"],
            ] as const;
            return coreItems.map(([id, label, badge, cls]) => `
              <button class="nav-item ${state.tab === id ? "active" : ""}" data-tab="${id}"
                aria-current="${state.tab === id ? "page" : "false"}">
                <span class="nav-left">${navIconSvg(id)}<span>${label}</span></span>
                ${badge ? `<span class="nav-count ${cls}">${badge}</span>` : ""}
              </button>
            `).join("");
          })()}
        </nav>

        <div class="nav-group-label">${t(loc, "nav.preferences")}</div>
        <nav class="nav-group" aria-label="${t(loc, "nav.preferences")}">
          ${([
            ["account", t(loc, "navAccount")],
            ["settings", t(loc, "navSettings")],
          ] as const).map(([id, label]) => `
            <button class="nav-item ${state.tab === id ? "active" : ""}" data-tab="${id}"
                aria-current="${state.tab === id ? "page" : "false"}">
              <span class="nav-left">${navIconSvg(id)}<span>${label}</span></span>
            </button>
          `).join("")}
        </nav>

        ${renderSidebarFooter(loc, activeDevice, renewBadge)}
      </aside>
      <div class="sidebar-resizer" id="sidebarResizer" title="${t(loc, "nav.resize")}"></div>

  `;
}

export function header(loc: ResolvedLocale): string {
  const activeDevice = getActiveDevice();
  const usbConnected = activeDevice?.connected;
  return `
        <header class="ws-header">
          <div class="ws-title-group">
            <h1 class="ws-title">${getTabTitle(loc, state.tab)}</h1>
            <span class="ws-sub-pill">${getTabSubPill(loc, state.tab)}</span>
          </div>

          <div class="ws-toolbar">
            <div class="device-toolbar-group">
              <div class="device-select-wrap">
                <span class="status-dot ${usbConnected ? "" : "offline"}"></span>
                ${state.devices.length > 0 ? renderCustomSelect({
                  id: "deviceSelect",
                  value: activeDevice?.udid || "",
                  variant: "toolbar",
                  ariaLabel: t(loc, "nav.target"),
                  options: state.devices.map((d) => ({
                    value: d.udid,
                    label: d.model,
                    iconSrc: deviceArtUrl(resolveDeviceArtId(d.model)),
                    sub: `${d.connectKey} · ${d.shortUdid} · ${d.transport === "wireless" ? "Wi-Fi" : "USB"} · ${d.apiVersion}`,
                  })),
                }) : `
                  <span style="font-size:var(--fs-meta);color:var(--text-3);padding-right:10px;">${t(loc, "noOnlineDevice")}</span>
                `}
              </div>
              <button class="toolbar-icon-btn ${state.busyRefresh ? "spinning" : ""}" id="btnRefreshDevices" ${state.busyRefresh ? "disabled" : ""} title="${t(loc, "refreshDevices")}" aria-label="${t(loc, "refreshDevices")}">
                ${uiIconSvg("refresh")}
              </button>
            </div>

            <div class="lang-pill" title="Language">
              ${uiIconSvg("globe")}
              ${renderCustomSelect({
                id: "localeSelect",
                value: state.localePref,
                variant: "toolbar",
                ariaLabel: "Language",
                options: [
                  { value: "system", label: t(loc, "langSystem") },
                  { value: "zh", label: t(loc, "langZh") },
                  { value: "en", label: t(loc, "langEn") },
                ],
              })}
            </div>

            <div class="theme-seg" role="group" aria-label="${t(loc, "settingsThemeLabel")}">
              ${(["system", "light", "dark"] as const).map(mode => themeButton(loc, mode)).join("")}
            </div>
          </div>
        </header>`;
}

export function toolchainNotice(loc: ResolvedLocale): string {
  if (!state.hdcToolchain || state.hdcToolchain.available) return "";
  if (!["bootstrap", "localsign", "renew", "store"].includes(state.tab)) return "";
  const busy = state.busyRedetectHdc;
  return `<div class="banner-hdc-error" role="alert">
    <span>${t(loc, "tool.unavailable")}</span>
    <div class="banner-hdc-actions">
      <button class="btn btn-ghost btn-sm" id="btnRedetectHdc" ${busy ? "disabled" : ""}>
        ${t(loc, busy ? "tool.checking" : "tool.retry")}
      </button>
      <button class="btn btn-secondary btn-sm" data-jump-tab="settings">
        ${t(loc, "tool.open")}
      </button>
    </div>
  </div>`;
}
