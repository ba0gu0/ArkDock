import { version } from "../../package.json";
import { resolveLocale, t } from "../i18n";
import { relaunch } from "@tauri-apps/plugin-process";
import { check, type Update } from "@tauri-apps/plugin-updater";
import { getBundledMobileInfo, syncLatestMobileHap } from "../api";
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

let pendingUpdate: Update | null = null;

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
  const old = pendingUpdate;
  pendingUpdate = null;
  if (old) void old.close().catch(error => console.warn("Update cleanup failed", error));
  if (!silent) requestRender();

  const [desktop, mobile] = await Promise.all([check().then(
    update => ({ ok: true, update }),
    (error: unknown) => {
      console.warn("Unable to check the desktop release", error);
      return { ok: false, update: null };
    }
  ), checkMobile()]);
  pendingUpdate = desktop.update;
  if (desktop.update) {
    info.status = "available";
    info.availableVersion = desktop.update.version;
    info.releaseNotes = desktop.update.body || "";
    info.message = t(loc, "update.available", { version: desktop.update.version });
  } else {
    info.status = desktop.ok ? "up_to_date" : "error";
    info.message = t(loc, desktop.ok ? "update.current" : "update.error", { version });
  }
  info.message = t(loc, "update.summary", { desktop: info.message, mobile });
  requestRender();
  if (!silent || desktop.update) showToast(info.message);
}

export async function downloadAndInstallDesktopUpdate(): Promise<void> {
  if (!pendingUpdate || appUpdaterState.status === "downloading") {
    return;
  }
  appUpdaterState.status = "downloading";
  appUpdaterState.downloadPct = 0;
  appUpdaterState.message = `正在下载 v${pendingUpdate.version}…`;
  requestRender();

  let downloaded = 0;
  let contentLength = 0;
  try {
    await pendingUpdate.downloadAndInstall((event) => {
      if (event.event === "Started") {
        contentLength = event.data.contentLength || 0;
        appUpdaterState.downloadPct = 2;
        requestRender();
      } else if (event.event === "Progress") {
        downloaded += event.data.chunkLength;
        if (contentLength > 0) {
          appUpdaterState.downloadPct = Math.min(99, Math.round((downloaded / contentLength) * 100));
        }
        appUpdaterState.message = `正在下载 v${pendingUpdate?.version ?? ""} (${appUpdaterState.downloadPct}%)…`;
        requestRender();
      } else if (event.event === "Finished") {
        appUpdaterState.status = "installing";
        appUpdaterState.downloadPct = 100;
        appUpdaterState.message = "更新包校验通过，即将重启应用…";
        requestRender();
      }
    });
    showToast("更新安装完成，正在重启 ArkDock…");
    await relaunch();
  } catch (err) {
    appUpdaterState.status = "error";
    appUpdaterState.message = `下载或安装更新失败：${String(err)}`;
    requestRender();
    showToast(appUpdaterState.message);
  }
}
