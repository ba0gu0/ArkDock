import type { FusedDeviceItem } from "../services/deviceInventory";
import { state } from "../state";
import { deviceArtUrl, resolveDeviceArtId } from "../ui/deviceArt";
import { t, type ResolvedLocale } from "../i18n";
import { escapeHtml } from "../utils/format";

function renderPinDrawer(item: FusedDeviceItem): string {
  const activePin =
    state.lanPinPair && state.lanPinPair.deviceUdid.toUpperCase() === item.udid.toUpperCase()
      ? state.lanPinPair
      : null;
  if (!activePin) return "";
  const digits = activePin.pinInput.padEnd(6, " ").slice(0, 6).split("");
  return `
    <div class="pin-drawer">
      <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
        <span style="font-size:12px;font-weight:600;color:var(--text-1);">输入手机屏幕显示的 6 位配对码</span>
        <span class="row-sub mono">60s 有效</span>
      </div>
      <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;">
        <div class="pin-cells" id="lanPinCells">
          ${digits
            .map(
              (ch, i) =>
                `<input class="pin-cell" id="lanPinCell-${i}" data-pin-idx="${i}" maxlength="1" inputmode="numeric" value="${ch.trim()}" ${activePin.busy ? "disabled" : ""} />`
            )
            .join("")}
        </div>
        <div style="display:flex;gap:6px;">
          <button class="btn btn-soft-teal btn-sm" id="btnConfirmLanPin" ${activePin.busy ? "disabled" : ""}>${activePin.busy ? "验证中…" : "验证配对"}</button>
          <button class="btn btn-ghost btn-sm" id="btnCancelLanPin" ${activePin.busy ? "disabled" : ""}>取消</button>
        </div>
      </div>
    </div>
  `;
}

function deviceActions(item: FusedDeviceItem, isTarget: boolean, loc: ResolvedLocale): string {
  const bundledVer = state.bundledMobile.versionName || "2.0.0";
  const hasDebugChannel = item.usbOnline || item.wirelessOnline;
  const lanPaired = Boolean(item.lanPeer?.hasLanPairKey);
  const actions: string[] = [];
  if (hasDebugChannel && !item.bootstrapped) {
    actions.push(
      `<button class="btn btn-primary btn-sm"
        data-open-install-arkdock="${escapeHtml(item.udid)}"
        data-install-ck="${escapeHtml(item.connectKey || "")}"
        data-install-model="${escapeHtml(item.model)}"
        ${state.busyBootstrap ? "disabled" : ""}>
        ${t(loc, "device.install")} v${escapeHtml(bundledVer)}
      </button>`
    );
  } else if (hasDebugChannel && item.hasUpgrade) {
    actions.push(
      `<button class="btn btn-primary btn-sm"
        data-upgrade-arkdock="${escapeHtml(item.udid)}"
        data-upgrade-ck="${escapeHtml(item.connectKey || "")}"
        ${state.busyBootstrap ? "disabled" : ""}>
        ${t(loc, "device.update")}
      </button>`
    );
  }

  if (hasDebugChannel && item.bootstrapped) {
    actions.push(
      `<button class="btn ${item.hasUpgrade ? "btn-secondary" : "btn-primary"} btn-sm"
        data-sync-hdc="${escapeHtml(item.udid)}"
        data-sync-ck="${escapeHtml(item.connectKey || "")}"
        ${state.busyBootstrap ? "disabled" : ""}>
        ${t(loc, "device.sync")}
      </button>`
    );
  } else if (item.lanPeer && lanPaired) {
    actions.push(
      `<button class="btn btn-primary btn-sm"
        data-lan-ip="${escapeHtml(item.lanPeer.ip)}"
        data-lan-port="${item.lanPeer.port}"
        data-lan-udid="${escapeHtml(item.udid)}"
        ${state.busyBootstrap ? "disabled" : ""}>
        ${t(loc, "device.syncLan")}
      </button>`
    );
  } else if (item.lanPeer && !lanPaired) {
    const busyPin = Boolean(state.lanPinPair?.busy);
    actions.push(
      `<button class="btn btn-soft-brand btn-sm"
        data-lan-pair-ip="${escapeHtml(item.lanPeer.ip)}"
        data-lan-pair-port="${item.lanPeer.port}"
        data-lan-pair-udid="${escapeHtml(item.udid)}"
        data-lan-pair-model="${escapeHtml(item.model)}"
        ${state.busyBootstrap || busyPin ? "disabled" : ""}>
        ${t(loc, "device.code")}
      </button>`
    );
  }

  if (hasDebugChannel && !isTarget) {
    actions.push(
      `<button class="btn btn-secondary btn-sm"
        data-select-udid="${escapeHtml(item.udid)}">
        ${t(loc, "device.set")}
      </button>`
    );
  }
  if (item.wirelessOnline && item.wirelessAddr) {
    actions.push(
      `<button class="btn btn-ghost btn-sm"
        data-disconnect-wireless-addr="${escapeHtml(item.wirelessAddr)}">
        ${t(loc, "wirelessDisconnect")}
      </button>`
    );
  }
  if (!hasDebugChannel && item.wirelessAddr) {
    actions.push(
      `<button class="btn btn-soft-brand btn-sm"
        data-reconnect-addr="${escapeHtml(item.wirelessAddr)}"
        ${state.busyWireless ? "disabled" : ""}>
        ${t(loc, "device.reconnect")}
      </button>`
    );
  }

  return actions.join("");
}

function channels(item: FusedDeviceItem, loc: ResolvedLocale): string {
  const labels = [];
  if (item.usbOnline) labels.push(t(loc, "device.usb"));
  if (item.wirelessOnline) labels.push(t(loc, "sync.wifi"));
  if (item.lanPeer) {
    const paired = item.lanPeer.hasLanPairKey;
    const debug = item.usbOnline || item.wirelessOnline;
    const status = paired ? "device.paired" : "device.unpaired";
    labels.push(t(loc, debug ? "device.active" : status));
  } else if (item.online && item.bootstrapped) {
    labels.push(t(loc, "device.inactive"));
  }
  if (item.transportSwitched && item.firstTransport && item.transport) {
    const from = item.firstTransport === "wireless" ? "Wi-Fi" : "USB";
    const to = item.transport === "wireless" ? "Wi-Fi" : "USB";
    labels.push(`${from} → ${to}`);
  }
  if (!item.online) labels.push(t(loc, "offline"));
  return labels.map(label => `<span>${label}</span>`).join("");
}

function deviceNote(item: FusedDeviceItem, loc: ResolvedLocale): string {
  if (!item.online) return t(loc, "device.hintOffline");
  if (!item.bootstrapped && !item.lanPeer) return t(loc, "device.hintInstall");
  if (item.lanPeer && !item.lanPeer.hasLanPairKey && !item.wirelessOnline && !item.usbOnline) {
    return t(loc, "device.hintPair");
  }
  if (item.hasUpgrade) {
    const key = item.wirelessOnline || item.usbOnline ? "device.hintUpdate" : "device.hintDebug";
    return t(loc, key, { version: state.bundledMobile.versionName.replace(/^v/i, "") });
  }
  if (item.lastSyncedAt) {
    const time = new Intl.DateTimeFormat(loc, {
      dateStyle: "short", timeStyle: "short"
    }).format(item.lastSyncedAt * 1000);
    return t(loc, "device.last", { time });
  }
  return t(loc, "device.hintSync");
}

export function renderFusedDeviceCard(
  item: FusedDeviceItem,
  activeUdid: string,
  loc: ResolvedLocale
): string {
  const isTarget = item.online && item.udid.toUpperCase() === activeUdid.toUpperCase();
  const lan = item.lanPeer;
  const endpoint = lan ? `${lan.ip}:${lan.port}` : item.wirelessAddr;
  const address = item.connectKey || endpoint || t(loc, "device.unknown");
  const version = item.installedVersion?.replace(/^v/i, "");
  const status = version ? `ArkDock v${version}` : t(loc, "device.ready");
  const managed = isTarget && state.managed.length
    ? t(loc, "device.managed", { n: state.managed.length }) : "";
  const target = isTarget ? "primary-target" : "";
  const actions = deviceActions(item, isTarget, loc);
  const artId = resolveDeviceArtId(item.model);
  const preview = deviceArtUrl(artId);
  return `
    <article class="device-card ${target} ${item.online ? "" : "is-offline"}" data-device-art="${artId}">
      <div class="device-info">
        <div class="conn-bar">
          ${isTarget ? `<strong>${t(loc, "device.target")}</strong>` : ""}
          ${channels(item, loc)}
        </div>
        <h3 class="device-name">
          <img class="device-model-icon" src="${preview}" alt="" width="39" height="36"/>
          <span>${escapeHtml(item.model)}</span>
        </h3>
        <div class="device-details" title="${escapeHtml(item.udid)}">
          <span>UDID ${escapeHtml(item.shortUdid)}</span>
          <span>${escapeHtml(item.apiVersion)}</span>
          <span>${escapeHtml(address)}</span>
        </div>
        <div class="device-note">
          ${item.bootstrapped ? `<span>${escapeHtml(status)}</span>` : ""}
          <span>${escapeHtml(deviceNote(item, loc))}</span>
        </div>
        ${renderPinDrawer(item)}
        <div class="device-actions">
          ${actions}
          ${managed ? `<button class="btn btn-ghost btn-sm" data-tab="renew">
            ${managed}
          </button>` : ""}
        </div>
      </div>
      <img class="device-illustration device-model-preview" src="${preview}" alt="" width="180" height="140"/>
    </article>`;
}
