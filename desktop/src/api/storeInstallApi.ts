import { callBackend, isTauriRuntime } from "./client";
import type {
  BatchRenewResult,
  CollisionCheckResult,
  HapInspectMeta,
  InstallPipelineResult,
  InstallProgressEvent,
  LocalSignHistoryView,
  ManagedAppRecord,
  RepoReadmeResult,
  RepoSubscription,
  SourceAppItem,
  SourceSyncResponse,
  SyncDebugAppsResult,
  TrackedUpdateItem,
  UpdateProbeResult,
} from "./types";

let fallbackRepos: RepoSubscription[] = [
  {
    name: "ArkDock 官方开源主源",
    url: "https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json",
    apps: 65,
    updated: "刚刚",
    builtin: true,
  },
];

let fallbackManaged: ManagedAppRecord[] = [
  {
    displayName: "ReadYou",
    bundleName: "me.ash.reader",
    versionName: "0.11.4",
    daysLeft: 3,
    status: "soon",
    sourceType: "商店源",
    autoRenew: true,
    cacheMb: 9.2,
  },
  {
    displayName: "LocalSend HM",
    bundleName: "org.localsend.hm",
    versionName: "1.16.0",
    daysLeft: 0,
    status: "expired",
    sourceType: "商店源",
    autoRenew: true,
    cacheMb: 14.8,
  },
  {
    displayName: "ClashH (共存版)",
    bundleName: "com.clashh.app.arkdock",
    versionName: "1.0.2",
    daysLeft: 358,
    status: "ok",
    sourceType: "本地自签",
    autoRenew: true,
    cacheMb: 18.4,
  },
  {
    displayName: "方舟坞 ArkDock",
    bundleName: "dev.arkdock.app",
    versionName: "2.0.0",
    daysLeft: 358,
    status: "self",
    sourceType: "本体",
    autoRenew: true,
    cacheMb: 26.1,
  },
];

export async function loadDefaultSource(deviceUdid?: string): Promise<SourceAppItem[]> {
  try {
    return await callBackend<SourceAppItem[]>("load_default_source", {
      deviceUdid: deviceUdid ?? null,
    });
  } catch {
    return [
      {
        id: "clashh",
        name: "ClashH",
        originalBundleName: "com.clashh.app",
        summary: "鸿蒙原生 mihomo 代理客户端，包含 libmihomo.so 与完整规则管理。",
        sourceRepo: "ohos-net/ClashH",
        license: "GPL-3.0",
        versionName: "1.0.2",
        versionCode: 1000002,
        minApiVersion: 23,
        signCompatibility: "full",
        hasNativeSo: true,
        aclNote: "仅需普通网络与 VPN 权限，个人调试证书可直接自签运行。",
        changelog: "• 适配 HarmonyOS API 26 后台保活\n• 升级 mihomo 内核",
        sha256: "9f4b8c1d…3a7e021b",
        sizeBytes: 19293798,
      },
      {
        id: "readyou",
        name: "ReadYou",
        originalBundleName: "me.ash.reader",
        summary: "开源 Material 风格 RSS 阅读器鸿蒙移植版，支持本地离线订阅。",
        sourceRepo: "Ashinch/ReadYou-OHOS",
        license: "GPL-3.0",
        versionName: "0.11.4",
        versionCode: 1104,
        minApiVersion: 20,
        signCompatibility: "full",
        hasNativeSo: false,
        aclNote: "纯 ArkTS 实现，无受限系统权限（ACL）。",
        changelog: "• 新增本地 OPML 一键导入导出",
        sha256: "4c21a9e0…71d8f5c4",
        sizeBytes: 9646899,
      },
    ];
  }
}

export async function listRepos(): Promise<RepoSubscription[]> {
  try {
    return await callBackend<RepoSubscription[]>("list_repos");
  } catch {
    return [...fallbackRepos];
  }
}

export async function addRepo(name: string, url: string): Promise<RepoSubscription[]> {
  try {
    return await callBackend<RepoSubscription[]>("add_repo", { name, url });
  } catch {
    fallbackRepos = [
      ...fallbackRepos,
      {
        name: name.trim() || "自定义社区软件源",
        url: url.trim(),
        apps: 0,
        updated: "刚刚",
        builtin: false,
      },
    ];
    return [...fallbackRepos];
  }
}

export async function removeRepo(url: string): Promise<RepoSubscription[]> {
  try {
    return await callBackend<RepoSubscription[]>("remove_repo", { url });
  } catch {
    fallbackRepos = fallbackRepos.filter((r) => r.builtin || r.url !== url);
    return [...fallbackRepos];
  }
}

export async function refreshStoreSources(deviceUdid?: string): Promise<SourceAppItem[]> {
  return await callBackend<SourceAppItem[]>("refresh_store_sources", {
    deviceUdid: deviceUdid ?? null,
  });
}

export async function syncStoreSources(
  repoUrl?: string,
  deviceUdid?: string
): Promise<SourceSyncResponse> {
  return await callBackend<SourceSyncResponse>("sync_store_sources", {
    repoUrl: repoUrl ?? null,
    deviceUdid: deviceUdid ?? null,
  });
}

export async function fetchRepoReadme(
  repoOrUrl: string,
  forceRefresh = false
): Promise<RepoReadmeResult> {
  return await callBackend<RepoReadmeResult>("fetch_repo_readme", { repoOrUrl, forceRefresh });
}

export async function openExternalUrl(url: string): Promise<void> {
  if (!isTauriRuntime()) {
    window.open(url, "_blank", "noopener,noreferrer");
    return;
  }
  await callBackend<void>("open_external_url", { url });
}

export async function listManagedApps(deviceUdid?: string): Promise<ManagedAppRecord[]> {
  try {
    return await callBackend<ManagedAppRecord[]>("list_managed_apps", { deviceUdid });
  } catch {
    return [...fallbackManaged];
  }
}

export async function syncDeviceDebugApps(deviceUdid?: string): Promise<SyncDebugAppsResult> {
  return callBackend<SyncDebugAppsResult>("sync_device_debug_apps", {
    deviceUdid: deviceUdid ?? null,
  });
}

export async function toggleAutoRenew(bundleName: string, deviceUdid?: string): Promise<ManagedAppRecord[]> {
  try {
    return await callBackend<ManagedAppRecord[]>("toggle_auto_renew", { bundleName, deviceUdid });
  } catch {
    fallbackManaged = fallbackManaged.map((m) =>
      m.bundleName === bundleName ? { ...m, autoRenew: !m.autoRenew } : m
    );
    return [...fallbackManaged];
  }
}

export async function batchRenewApps(realName: boolean, deviceUdid?: string): Promise<BatchRenewResult> {
  if (isTauriRuntime()) {
    return await callBackend<BatchRenewResult>("batch_renew_apps", {
      realName,
      deviceUdid: deviceUdid ?? null,
    });
  }
  const targetDays = realName ? 365 : 14;
  let renewedCount = 0;
  fallbackManaged = fallbackManaged.map((m) => {
    if (m.autoRenew && (m.status === "soon" || m.status === "expired" || m.daysLeft <= 7)) {
      renewedCount += 1;
      return { ...m, daysLeft: targetDays, status: m.status === "self" ? "self" : ("ok" as const) };
    }
    return m;
  });
  return {
    apps: [...fallbackManaged],
    renewedCount,
    targetDays,
    message: renewedCount > 0
      ? `已完成 ${renewedCount} 个应用的批量重签续期（有效期 ${targetDays} 天）`
      : "当前没有开启自动续签且临期（≤7 天）或已过期的应用，无需批量重签",
  };
}

export async function renewSingleApp(
  realName: boolean,
  bundleName: string,
  deviceUdid?: string
): Promise<ManagedAppRecord[]> {
  return callBackend<ManagedAppRecord[]>("renew_single_app", {
    realName,
    bundleName,
    deviceUdid: deviceUdid ?? null,
  });
}

export async function removeManagedApp(
  bundleName: string,
  deviceUdid?: string
): Promise<ManagedAppRecord[]> {
  return callBackend<ManagedAppRecord[]>("remove_managed_app", {
    bundleName,
    deviceUdid: deviceUdid ?? null,
  });
}

export async function inspectLocalHap(hapPath: string): Promise<HapInspectMeta> {
  return callBackend<HapInspectMeta>("inspect_local_hap", { hapPath });
}

export async function checkCollision(
  bundleName: string,
  certDerSha256: string,
  udid?: string,
  accountCertSha256s?: string[]
): Promise<CollisionCheckResult> {
  try {
    return await callBackend<CollisionCheckResult>("check_collision", {
      bundleName,
      certDerSha256,
      udid,
      accountCertSha256s,
    });
  } catch (err) {
    if (isTauriRuntime()) throw err;
    return {
      action: "direct_install",
      suggestedCoexistBundle: bundleName,
      sameAccountCert: false,
      reason: "预览模式跳过设备碰撞检查。",
    };
  }
}

export async function runAppInstallPipeline(params: {
  bundleName: string;
  displayName: string;
  sourceType: string;
  versionName?: string;
  sizeMb?: number;
  localHapPath?: string;
  remoteHapUrl?: string;
  udid?: string;
  keepOriginalBundle: boolean;
  useCache?: boolean;
  preferLanPush?: boolean;
}): Promise<InstallPipelineResult> {
  return await callBackend<InstallPipelineResult>("run_app_install_pipeline", {
    bundleName: params.bundleName,
    displayName: params.displayName,
    sourceType: params.sourceType,
    versionName: params.versionName ?? null,
    sizeMb: params.sizeMb ?? null,
    localHapPath: params.localHapPath ?? null,
    remoteHapUrl: params.remoteHapUrl ?? null,
    udid: params.udid ?? null,
    keepOriginalBundle: params.keepOriginalBundle,
    useCache: params.useCache ?? true,
    preferLanPush: params.preferLanPush ?? false,
  });
}

export async function launchInstalledApp(bundleName: string, udid?: string): Promise<string> {
  return await callBackend<string>("launch_installed_app", {
    bundleName,
    udid: udid ?? null,
  });
}

export async function onInstallProgress(
  handler: (ev: InstallProgressEvent) => void
): Promise<() => void> {
  if (!isTauriRuntime()) {
    return () => {};
  }
  try {
    const { listen } = await import("@tauri-apps/api/event");
    return await listen<InstallProgressEvent>("install-progress", (event) => {
      if (event.payload) handler(event.payload);
    });
  } catch (err) {
    console.warn("订阅 install-progress 事件失败:", err);
    return () => {};
  }
}

export async function probeUpdateSource(params: {
  url: string;
  installedVersion?: string;
  patternOverride?: string;
  prevEtag?: string;
  prevLastModified?: string;
  prevContentLength?: number;
}): Promise<UpdateProbeResult> {
  return await callBackend<UpdateProbeResult>("probe_update_source", {
    url: params.url,
    installedVersion: params.installedVersion ?? null,
    patternOverride: params.patternOverride ?? null,
    prevEtag: params.prevEtag ?? null,
    prevLastModified: params.prevLastModified ?? null,
    prevContentLength: params.prevContentLength ?? null,
  });
}

export async function listTrackedUpdates(): Promise<TrackedUpdateItem[]> {
  try {
    return await callBackend<TrackedUpdateItem[]>("list_tracked_updates");
  } catch {
    return [];
  }
}

export async function saveTrackedUpdate(item: TrackedUpdateItem): Promise<TrackedUpdateItem[]> {
  return await callBackend<TrackedUpdateItem[]>("save_tracked_update", { item });
}

export async function removeTrackedUpdate(id: string): Promise<TrackedUpdateItem[]> {
  return await callBackend<TrackedUpdateItem[]>("remove_tracked_update", { id });
}

export async function checkAllTrackedUpdates(): Promise<TrackedUpdateItem[]> {
  return await callBackend<TrackedUpdateItem[]>("check_all_tracked_updates");
}

export async function listLocalSignHistory(deviceUdid?: string): Promise<LocalSignHistoryView[]> {
  try {
    return await callBackend<LocalSignHistoryView[]>("list_local_sign_history", {
      deviceUdid: deviceUdid ?? null,
    });
  } catch {
    return [];
  }
}

export async function removeLocalSignHistory(
  signedBundleName: string,
  deviceUdid?: string
): Promise<LocalSignHistoryView[]> {
  return await callBackend<LocalSignHistoryView[]>("remove_local_sign_history", {
    signedBundleName,
    deviceUdid: deviceUdid ?? null,
  });
}

export async function takePendingOpenHap(): Promise<string | null> {
  if (!isTauriRuntime()) {
    return null;
  }
  try {
    return await callBackend<string | null>("take_pending_open_hap");
  } catch {
    return null;
  }
}

export async function onOpenHapFile(
  handler: (hapPath: string) => void
): Promise<() => void> {
  if (!isTauriRuntime()) {
    return () => {};
  }
  try {
    const { listen } = await import("@tauri-apps/api/event");
    return await listen<string>("open-hap-file", (event) => {
      if (typeof event.payload === "string" && event.payload.trim()) {
        handler(event.payload);
      }
    });
  } catch (err) {
    console.warn("订阅 open-hap-file 事件失败:", err);
    return () => {};
  }
}

export async function onFileDrop(
  handler: (ev: { type: "enter" | "over" | "drop" | "leave"; paths: string[] }) => void
): Promise<() => void> {
  if (!isTauriRuntime()) {
    return () => {};
  }
  try {
    const { getCurrentWebview } = await import("@tauri-apps/api/webview");
    return await getCurrentWebview().onDragDropEvent((event) => {
      const p = event.payload;
      if (p.type === "enter" || p.type === "over" || p.type === "drop") {
        handler({ type: p.type, paths: "paths" in p && Array.isArray(p.paths) ? p.paths : [] });
      } else {
        handler({ type: "leave", paths: [] });
      }
    });
  } catch (err) {
    console.warn("订阅窗口文件拖放事件失败:", err);
    return () => {};
  }
}
