import { version } from "../../package.json";
import { resolveLocale, t } from "../i18n";
import { relaunch } from "@tauri-apps/plugin-process";
import {
  checkDesktopUpdate,
  getBundledMobileInfo,
  installDesktopUpdate,
  onDesktopUpdateProgress,
  syncLatestMobileHap,
} from "../api";
import { requestRender, state } from "../state";
import { showToast } from "../ui/widgets";

export type AppUpdateStatus =
  | "idle"
  | "checking"
  | "up_to_date"
  | "available"
  | "downloading"
  | "installing"
  | "error";

export interface AppUpdaterState {
  currentVersion: string;
  status: AppUpdateStatus;
  availableVersion: string;
  releaseNotes: string;
  downloadPct: number;
  message: string;
}

export const appUpdaterState: AppUpdaterState = {
  currentVersion: version,
  status: "idle",
  availableVersion: "",
  releaseNotes: "",
  downloadPct: 0,
  message: "",
};

let hasPendingUpdate = false;

async function checkMobile(): Promise<string> {
  const loc = resolveLocale(state.localePref);
  try {
    const res = await syncLatestMobileHap(undefined, false);
    if (res.status === "updated" || res.status === "up_to_date") {
      state.bundledMobile = await getBundledMobileInfo();
      const key = res.status === "updated" ? "update.cached" : "update.mobile";
      return t(loc, key, { version: res.localVersion });
    }
    return t(loc, "update.mobileError");
  } catch (error) {
    console.warn("Unable to check the mobile release", error);
    return t(loc, "update.mobileError");
  }
}

export async function checkForDesktopUpdate(silent = false): Promise<void> {
  const info = appUpdaterState;
  if (["checking", "downloading", "installing"].includes(info.status)) return;
  const loc = resolveLocale(state.localePref);
  info.status = "checking";
  info.message = t(loc, "update.checking");
  info.availableVersion = "";
  info.releaseNotes = "";
  hasPendingUpdate = false;
  if (!silent) requestRender();

  const [desktop, mobile] = await Promise.all([
    checkDesktopUpdate().then(
      (res) => ({ ok: true, res }),
      (error: unknown) => {
        console.warn("Unable to check the desktop release", error);
        return { ok: false, res: null };
      }
    ),
    checkMobile(),
  ]);
  if (desktop.res?.available) {
    hasPendingUpdate = true;
    info.status = "available";
    info.availableVersion = desktop.res.version;
    info.releaseNotes = desktop.res.body || "";
    info.message = t(loc, "update.available", { version: desktop.res.version });
  } else {
    info.status = desktop.ok ? "up_to_date" : "error";
    info.message = t(loc, desktop.ok ? "update.current" : "update.error", { version });
  }
  info.message = t(loc, "update.summary", { desktop: info.message, mobile });
  requestRender();
  if (!silent || desktop.res?.available) showToast(info.message);
}

export async function downloadAndInstallDesktopUpdate(): Promise<void> {
  if (!hasPendingUpdate || appUpdaterState.status === "downloading") {
    return;
  }
  appUpdaterState.status = "downloading";
  appUpdaterState.downloadPct = 0;
  appUpdaterState.message = `正在下载 v${appUpdaterState.availableVersion}…`;
  requestRender();

  const unlisten = await onDesktopUpdateProgress((ev) => {
    if (ev.event === "Started") {
      appUpdaterState.downloadPct = Math.max(2, ev.pct || 2);
      requestRender();
    } else if (ev.event === "Progress") {
      appUpdaterState.downloadPct = Math.min(99, Math.max(2, ev.pct || 2));
      appUpdaterState.message = `正在下载 v${appUpdaterState.availableVersion} (${appUpdaterState.downloadPct}%)…`;
      requestRender();
    } else if (ev.event === "Finished") {
      appUpdaterState.status = "installing";
      appUpdaterState.downloadPct = 100;
      appUpdaterState.message = "更新包校验通过，即将重启应用…";
      requestRender();
    }
  });

  try {
    await installDesktopUpdate();
    hasPendingUpdate = false;
    showToast("更新安装完成，正在重启 ArkDock…");
    await relaunch();
  } catch (err) {
    appUpdaterState.status = "error";
    appUpdaterState.message = `下载或安装更新失败：${String(err)}`;
    requestRender();
    showToast(appUpdaterState.message);
  } finally {
    unlisten();
  }
}
