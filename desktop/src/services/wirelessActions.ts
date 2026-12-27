import {
  confirmLanPinPair,
  connectWirelessDevice,
  detectDevices,
  disconnectWirelessDevice,
  discoverWirelessHdc,
  listKnownDevices,
  listManagedApps,
  loadDefaultSource,
  scanLanPeers,
  startLanPinPair,
  syncViaLan,
} from "../api";
import { requestRender, state } from "../state";
import { setTaskStatus, showToast } from "../ui/widgets";
import { triggerImmediateDeviceRefresh } from "./bootstrapEvents";
import { syncCurrentDeviceAppsAndRefresh } from "./installFlow";

let lanPinInitInFlight = false;

export async function initiateLanPinPair(params: {
  peerIp: string;
  peerPort: number;
  deviceUdid: string;
  model: string;
  autoFromQr?: boolean;
}): Promise<void> {
  if (state.busyBootstrap || state.lanPinPair?.busy || lanPinInitInFlight) return;
  const { peerIp, peerPort, deviceUdid, model, autoFromQr } = params;
  if (!deviceUdid) return;
  lanPinInitInFlight = true;
  state.showQrModal = false;
  setTaskStatus("等待手机端响应生成 6 位配对码…", model || "HarmonyOS Device", 25, false);
  requestRender();
  try {
    const init = await startLanPinPair({ peerIp: peerIp || "lan", peerPort: peerPort || 18996, deviceUdid });
    state.lanPinPair = {
      peerIp: peerIp || "lan",
      peerPort: peerPort || 18996,
      deviceUdid,
      model: model || "HarmonyOS Device",
      sessionId: init.sessionId,
      phonePubHex: init.phonePubHex,
      saltHex: init.saltHex,
      expiresAt: init.expiresAt,
      pinInput: "",
      busy: false,
    };
    setTaskStatus("等待输入手机 6 位配对码", model || "HarmonyOS Device", 50, false);
    showToast("手机屏幕已显示 6 位配对码，请在 60 秒内输入完成安全配对");
  } catch (e) {
    setTaskStatus("局域网配对未响应", String(e).slice(0, 32), 100, false);
    showToast(autoFromQr ? `已扫码发现设备，但自动发起配对失败：${String(e)}` : `发起局域网配对失败：${String(e)}`);
  } finally {
    lanPinInitInFlight = false;
    requestRender();
  }
}

export function bindLanPinModalEvents(): void {
  const pinCells = Array.from(document.querySelectorAll<HTMLInputElement>("#lanPinCells .pin-cell"));
  if (pinCells.length === 6 && state.lanPinPair) {
    const syncCellsToState = () => {
      if (state.lanPinPair) {
        state.lanPinPair.pinInput = pinCells.map((el) => el.value.replace(/\D/g, "").slice(0, 1)).join("");
      }
    };
    pinCells.forEach((cell, idx) => {
      cell.oninput = () => {
        const clean = cell.value.replace(/\D/g, "");
        cell.value = clean.slice(0, 1);
        syncCellsToState();
        if (cell.value && idx < 5) pinCells[idx + 1]?.focus();
      };
      cell.onkeydown = (ev) => {
        if (ev.key === "Backspace" && !cell.value && idx > 0) {
          pinCells[idx - 1]?.focus();
        } else if (ev.key === "Enter") {
          (document.getElementById("btnConfirmLanPin") as HTMLButtonElement | null)?.click();
        }
      };
      cell.onpaste = (ev) => {
        const pasted = (ev.clipboardData?.getData("text") || "").replace(/\D/g, "").slice(0, 6);
        if (!pasted) return;
        ev.preventDefault();
        pasted.split("").forEach((ch, i) => {
          if (pinCells[i]) pinCells[i].value = ch;
        });
        syncCellsToState();
        pinCells[Math.min(5, pasted.length)]?.focus();
      };
    });
    const activeEl = document.activeElement;
    if (!(activeEl instanceof HTMLElement && activeEl.closest("#lanPinBackdrop")) && !state.lanPinPair.busy) {
      const firstEmpty = pinCells.find((el) => !el.value) || pinCells[0];
      firstEmpty?.focus({ preventScroll: true });
    }
  }

  const closePin = () => {
    if (state.lanPinPair?.busy) return;
    state.lanPinPair = null;
    requestRender();
  };
  const backdrop = document.getElementById("lanPinBackdrop");
  backdrop?.addEventListener("click", (e) => { if (e.target === backdrop) closePin(); });
  const btnCancelPin = document.getElementById("btnCancelLanPin");
  if (btnCancelPin) btnCancelPin.onclick = closePin;
  const btnClosePin = document.getElementById("btnCloseLanPin");
  if (btnClosePin) btnClosePin.onclick = closePin;

  const btnConfirmPin = document.getElementById("btnConfirmLanPin");
  if (btnConfirmPin) {
    btnConfirmPin.onclick = async () => {
      const sess = state.lanPinPair;
      if (!sess || sess.busy) return;
      const pin6 = sess.pinInput.trim();
      if (!/^\d{6}$/.test(pin6)) {
        showToast("请输入完整的 6 位数字配对码");
        return;
      }
      sess.busy = true;
      setTaskStatus("正在 ECDH 协商并验证 6 位码…", sess.model, 70, false);
      requestRender();
      try {
        const res = await confirmLanPinPair({
          peerIp: sess.peerIp,
          peerPort: sess.peerPort,
          deviceUdid: sess.deviceUdid,
          model: sess.model,
          sessionId: sess.sessionId,
          phonePubHex: sess.phonePubHex,
          saltHex: sess.saltHex,
          pin6,
        });
        state.lanPinPair = null;
        const [nextLan, known] = await Promise.all([scanLanPeers(), listKnownDevices()]);
        state.lanStatus = nextLan;
        state.knownDevices = known;
        setTaskStatus("局域网安全配对完成", sess.model, 100, true);
        showToast(res.message || "安全配对成功，现在可通过局域网免线加密同步");
      } catch (e) {
        if (state.lanPinPair) state.lanPinPair.busy = false;
        showToast(`6 位码配对失败：${String(e)}`);
      }
      requestRender();
    };
  }
}

export async function doWirelessConnect(addr: string): Promise<void> {
  const trimmed = addr.trim();
  if (!trimmed) {
    showToast("请输入无线调试地址，例如 192.168.1.25:38911");
    return;
  }
  state.busyWireless = true;
  setTaskStatus("无线调试连接中…", trimmed, 45, false);
  requestRender();
  try {
    const devs = await connectWirelessDevice(trimmed);
    state.devices = devs;
    state.knownDevices = await listKnownDevices();
    const connectedDev = devs.find(
      (d) =>
        d.wirelessAddr?.toLowerCase() === trimmed.toLowerCase() ||
        d.connectKey.toLowerCase() === trimmed.toLowerCase()
    );
    if (connectedDev) {
      state.selectedUdid = connectedDev.udid;
      void syncCurrentDeviceAppsAndRefresh(connectedDev.udid, { force: true });
      state.wirelessInput = "";
      state.discoveredWireless = state.discoveredWireless.map((d) =>
        d.addr === trimmed ? { ...d, alreadyConnected: true } : d
      );
      setTaskStatus("无线调试已连接", `${connectedDev.model} · ${connectedDev.shortUdid}`, 100, true);
      showToast(`已无线连接 ${connectedDev.model}（UDID ${connectedDev.shortUdid}）`);
    } else {
      setTaskStatus("等待手机确认无线调试授权…", trimmed, 70, false);
      showToast(`已向 ${trimmed} 发起无线调试连接，请在手机弹窗允许调试（确认后将自动上线）`);
      window.setTimeout(() => triggerImmediateDeviceRefresh(true), 1500);
      window.setTimeout(() => triggerImmediateDeviceRefresh(true), 3500);
    }
  } catch (e) {
    setTaskStatus("无线连接失败", String(e), 100, false);
    showToast(String(e));
  } finally {
    state.busyWireless = false;
    requestRender();
  }
}

export function bindWirelessAndLanEvents(): void {
  const wirelessInputEl = document.getElementById("wirelessAddrInput") as HTMLInputElement | null;
  wirelessInputEl?.addEventListener("input", (e) => {
    state.wirelessInput = (e.target as HTMLInputElement).value;
  });
  wirelessInputEl?.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter") {
      void doWirelessConnect(state.wirelessInput);
    }
  });

  document.getElementById("btnConnectWireless")?.addEventListener("click", async () => {
    await doWirelessConnect(state.wirelessInput);
  });

  document.querySelectorAll<HTMLButtonElement>("[data-reconnect-addr]").forEach((btn) => {
    btn.onclick = async () => {
      await doWirelessConnect(btn.dataset.reconnectAddr || "");
    };
  });

  const handleDisconnectWireless = async (addr: string) => {
    if (!addr) return;
    try {
      state.devices = await disconnectWirelessDevice(addr);
      state.knownDevices = await listKnownDevices();
      if (!state.devices.some((d) => d.udid === state.selectedUdid)) {
        state.selectedUdid = state.devices[0]?.udid || "";
      }
      requestRender();
      showToast(`已断开无线连接 ${addr}`);
    } catch (e) {
      showToast(`断开失败：${String(e)}`);
    }
  };

  document.querySelectorAll<HTMLButtonElement>("[data-disconnect-wireless-addr]").forEach((btn) => {
    btn.onclick = async () => {
      await handleDisconnectWireless(btn.dataset.disconnectWirelessAddr || "");
    };
  });

  document.getElementById("btnUnifiedScan")?.addEventListener("click", async () => {
    if (state.busyWirelessDiscover || state.busyLanScan) return;
    state.busyWirelessDiscover = true;
    state.busyLanScan = true;
    requestRender();
    try {
      const [devsRes, knownRes, wirelessRes, lanRes] = await Promise.allSettled([
        detectDevices(true),
        listKnownDevices(),
        discoverWirelessHdc(),
        scanLanPeers(),
      ]);
      if (devsRes.status === "fulfilled") {
        state.devices = devsRes.value;
        if (!state.devices.some((d) => d.udid === state.selectedUdid)) {
          state.selectedUdid = state.devices[0]?.udid || "";
        }
      }
      if (knownRes.status === "fulfilled") {
        state.knownDevices = knownRes.value;
      }
      if (state.selectedUdid) {
        void syncCurrentDeviceAppsAndRefresh(state.selectedUdid, { force: true });
      }
      const wirelessList = wirelessRes.status === "fulfilled" ? wirelessRes.value : [];
      state.discoveredWireless = wirelessList;
      if (lanRes.status === "fulfilled") {
        state.lanStatus = lanRes.value;
      }
      const onlineDebugCount = state.devices.filter((d) => d.connected).length;
      const newWireless = wirelessList.filter((d) => !d.alreadyConnected).length;
      const lanPeers = state.lanStatus?.peers.length || 0;
      const parts: string[] = [];
      if (onlineDebugCount > 0) parts.push(`${onlineDebugCount} 台调试设备在线`);
      if (newWireless > 0) parts.push(`${newWireless} 个可连接无线端口`);
      if (lanPeers > 0) parts.push(`${lanPeers} 台同 Wi-Fi 设备`);
      if (parts.length > 0) {
        showToast(`扫描完成：${parts.join("、")}`);
      } else {
        showToast("扫描完成：暂未发现设备（USB 请在手机允许调试，或点击右侧「扫码连接」）");
      }
    } catch (e) {
      showToast(`扫描失败：${String(e)}`);
    } finally {
      state.busyWirelessDiscover = false;
      state.busyLanScan = false;
      requestRender();
    }
  });

  document.querySelectorAll<HTMLButtonElement>("[data-discover-addr]").forEach((btn) => {
    btn.onclick = async () => {
      const addr = btn.dataset.discoverAddr || "";
      if (!addr || state.busyWireless) return;
      state.wirelessInput = addr;
      await doWirelessConnect(addr);
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-lan-pair-ip]").forEach((btn) => {
    btn.onclick = async () => {
      await initiateLanPinPair({
        peerIp: btn.dataset.lanPairIp || "",
        peerPort: Number(btn.dataset.lanPairPort || "18997"),
        deviceUdid: btn.dataset.lanPairUdid || "",
        model: btn.dataset.lanPairModel || "HarmonyOS Device",
      });
    };
  });

  document.querySelectorAll<HTMLButtonElement>("[data-lan-ip]").forEach((btn) => {
    btn.onclick = async () => {
      if (state.busyBootstrap) return;
      const peerIp = btn.dataset.lanIp || "";
      const peerPort = Number(btn.dataset.lanPort || "18997");
      const deviceUdid = btn.dataset.lanUdid || "";
      if (!peerIp || !deviceUdid) return;
      state.busyBootstrap = true;
      state.syncPhase = "running";
      setTaskStatus("局域网加密同步中…", `${peerIp}:${peerPort}`, 35, false);
      requestRender();
      try {
        const res = await syncViaLan({ peerIp, peerPort, deviceUdid });
        state.bootstrapLogs = res.logs;
        state.syncPhase = "done";
        const [known, managed, apps] = await Promise.all([
          listKnownDevices(),
          listManagedApps(deviceUdid),
          loadDefaultSource(deviceUdid),
        ]);
        state.knownDevices = known;
        state.managed = managed;
        state.apps = apps;
        setTaskStatus("局域网加密同步完成", `${peerIp}:${peerPort}`, 100, true);
        showToast("已通过挑战验签与 AES-GCM 加密完成双向同步");
      } catch (e) {
        state.syncPhase = "error";
        setTaskStatus("局域网同步未完成", String(e).slice(0, 32), 100, false);
        showToast(`局域网同步未完成：${String(e)}`);
      } finally {
        state.busyBootstrap = false;
        if (state.syncPhase !== "done") state.syncPhase = "idle";
        requestRender();
      }
    };
  });
}
