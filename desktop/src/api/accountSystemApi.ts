import { callBackend, isTauriRuntime } from "./client";
import type {
  AgcCertListResult,
  AgcDeviceItem,
  AgcPairP12Result,
  AppPreferences,
  CacheStats,
  DatabaseInfo,
  DevecoImportCertResult,
  DevecoImportOAuthResult,
  DevecoScanResult,
  HdcToolchainInfo,
  LocalSessionSummary,
} from "./types";

function normalizeCacheStats(raw: Partial<CacheStats> | null | undefined): CacheStats {
  const totalBytes = Number(raw?.totalBytes ?? 0) || 0;
  const computedMb = Math.round((totalBytes / (1024 * 1024)) * 10) / 10;
  const totalMb =
    typeof raw?.totalMb === "number" && Number.isFinite(raw.totalMb)
      ? raw.totalMb
      : computedMb;
  return {
    cacheDir: raw?.cacheDir || "~/.arkdock/cache",
    fileCount: Number(raw?.fileCount ?? 0) || 0,
    totalBytes,
    totalMb,
  };
}

export async function getLocalSession(): Promise<LocalSessionSummary> {
  try {
    return await callBackend<LocalSessionSummary>("get_local_session");
  } catch {
    return {
      loggedIn: false,
      userId: "",
      teamId: "",
      userName: "未登录",
      avatarUrl: "",
      realName: false,
      countryCode: "CN",
      certSha256: "",
      certValidDays: 0,
      hasP12: false,
    };
  }
}

export async function refreshAccountProfile(force: boolean = false): Promise<LocalSessionSummary> {
  return await callBackend<LocalSessionSummary>("refresh_account_profile", { force });
}

export async function oauthLogin(countryCode: string = "CN"): Promise<LocalSessionSummary> {
  return await callBackend<LocalSessionSummary>("oauth_login", { countryCode });
}

export async function oauthRefresh(): Promise<LocalSessionSummary> {
  return await callBackend<LocalSessionSummary>("oauth_refresh");
}

export async function signOutAccount(wipeKeys: boolean): Promise<LocalSessionSummary> {
  return await callBackend<LocalSessionSummary>("sign_out_account", { wipeKeys });
}

export async function listAgcCerts(): Promise<AgcCertListResult> {
  return await callBackend<AgcCertListResult>("list_agc_certs");
}

export async function deleteAgcCert(certId: string): Promise<AgcCertListResult> {
  return await callBackend<AgcCertListResult>("delete_agc_cert", { certId });
}

export async function pairP12WithAgc(
  srcPath: string,
  keystorePwd: string,
  keyAlias?: string
): Promise<AgcPairP12Result> {
  return await callBackend<AgcPairP12Result>("pair_p12_with_agc", {
    srcPath,
    keystorePwd,
    keyAlias: keyAlias ?? null,
  });
}

export async function listAgcDevices(): Promise<AgcDeviceItem[]> {
  return await callBackend<AgcDeviceItem[]>("list_agc_devices");
}

export async function getP12Path(): Promise<string> {
  return await callBackend<string>("get_p12_path");
}

export async function importP12File(srcPath: string): Promise<LocalSessionSummary> {
  return await callBackend<LocalSessionSummary>("import_p12_file", { srcPath });
}

export async function scanDevecoStudio(): Promise<DevecoScanResult> {
  return await callBackend<DevecoScanResult>("scan_deveco_studio");
}

export async function importDevecoOAuth(): Promise<DevecoImportOAuthResult> {
  return await callBackend<DevecoImportOAuthResult>("import_deveco_oauth");
}

export async function importDevecoCert(
  projectDir: string,
  configName: string
): Promise<DevecoImportCertResult> {
  return await callBackend<DevecoImportCertResult>("import_deveco_cert", {
    projectDir,
    configName,
  });
}

export async function getCacheStats(): Promise<CacheStats> {
  try {
    const raw = await callBackend<Partial<CacheStats>>("get_cache_stats");
    return normalizeCacheStats(raw);
  } catch {
    return { cacheDir: "~/.arkdock/cache", fileCount: 0, totalBytes: 0, totalMb: 0 };
  }
}

export async function clearInstallCache(): Promise<CacheStats> {
  const raw = await callBackend<Partial<CacheStats>>("clear_install_cache");
  return normalizeCacheStats(raw);
}

export async function pickLocalFile(
  title?: string,
  extensions?: string[]
): Promise<string | null> {
  try {
    return await callBackend<string | null>("pick_local_file", {
      title: title ?? null,
      extensions: extensions ?? null,
    });
  } catch {
    return null;
  }
}

export async function revealInFinder(path: string): Promise<void> {
  await callBackend<void>("reveal_in_finder", { path });
}

export async function openDataDir(): Promise<string> {
  return await callBackend<string>("open_data_dir");
}

export async function getHdcToolchainInfo(): Promise<HdcToolchainInfo> {
  try {
    return await callBackend<HdcToolchainInfo>("get_hdc_toolchain_info");
  } catch {
    // Match the browser preview's simulated device. Native detection errors remain visible.
    if (!isTauriRuntime()) return { available: true, bundled: true, path: "bundled-hdc" };
    return { available: false, bundled: false, path: "" };
  }
}

export async function getAppPreferences(): Promise<AppPreferences | null> {
  try {
    return await callBackend<AppPreferences>("get_app_preferences");
  } catch {
    return null;
  }
}

export async function saveAppPreferences(prefs: AppPreferences): Promise<AppPreferences> {
  return await callBackend<AppPreferences>("save_app_preferences", { prefs });
}

export async function getDatabaseInfo(): Promise<DatabaseInfo | null> {
  try {
    return await callBackend<DatabaseInfo>("get_database_info");
  } catch {
    return null;
  }
}

export async function exportDiagnosticReport(content: string): Promise<string> {
  return await callBackend<string>("export_diagnostic_report", { content });
}

export interface DesktopUpdateCheckResult {
  available: boolean;
  version: string;
  body: string;
}

export interface DesktopUpdateProgressEvent {
  event: "Started" | "Progress" | "Finished";
  downloaded: number;
  contentLength?: number | null;
  pct: number;
}

export async function checkDesktopUpdate(): Promise<DesktopUpdateCheckResult> {
  return await callBackend<DesktopUpdateCheckResult>("check_desktop_update");
}

export async function installDesktopUpdate(): Promise<void> {
  await callBackend<void>("install_desktop_update");
}

export async function onDesktopUpdateProgress(
  handler: (ev: DesktopUpdateProgressEvent) => void
): Promise<() => void> {
  if (!isTauriRuntime()) return () => {};
  try {
    const { listen } = await import("@tauri-apps/api/event");
    return await listen<DesktopUpdateProgressEvent>("desktop-update-progress", (event) => {
      if (event.payload) handler(event.payload);
    });
  } catch (err) {
    console.warn("订阅 desktop-update-progress 事件失败:", err);
    return () => {};
  }
}
