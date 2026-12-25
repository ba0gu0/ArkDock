import { copyDiagnosticForAi, exportDiagnosticMarkdown } from "./diagnosticReport";
import {
  checkCollision,
  getCacheStats,
  inspectLocalHap,
  launchInstalledApp,
  listAgcCerts,
  listAgcDevices,
  listLocalSignHistory,
  listManagedApps,
  loadDefaultSource,
  runAppInstallPipeline,
  syncDeviceDebugApps,
  type InstallPipelineResult,
} from "../api";
import { getActiveDevice, requestRender, state, type PendingInstallSpec } from "../state";
import { setTaskStatus, showToast } from "../ui/widgets";
import { escapeHtml, suggestCoexistBundleName } from "../utils/format";

export const INSTALL_STAGE_NAMES = [
  "下载并保存到本地",
  "获取证书并签名",
  "校验目标设备",
  "推送并安装到手机",
  "安装完成",
];

const LAN_PUSH_STAGE_NAMES = [
  "下载并准备安装包",
  "准备局域网推送包",
  "锁定局域网在线手机",
  "推送至手机自签列表",
  "已推送至手机端",
];

export function getOnlinePairedLanPeer(preferredUdid?: string) {
  const peers = state.lanStatus?.peers || [];
  if (preferredUdid) {
    const exact = peers.find((p) => p.deviceUdid.toUpperCase() === preferredUdid.toUpperCase() && p.hasLanPairKey);
    if (exact) return exact;
  }
  return peers.find((p) => p.hasLanPairKey) || null;
}

export async function loadAgcCloudData(silent = true): Promise<void> {
  if (!state.loggedIn || state.busyCerts) return;
  state.busyCerts = true;
  if (!silent) requestRender();
  try {
    const [certRes, devRes] = await Promise.allSettled([listAgcCerts(), listAgcDevices()]);
    if (certRes.status === "fulfilled") {
      state.certs = certRes.value.certs;
      state.debugCertCount = certRes.value.debugCertCount;
      state.maxDebugCerts = certRes.value.maxDebugCerts || 3;
      if (!silent) {
        showToast(
          certRes.value.refreshedToken
            ? `Token 已自动刷新，加载 ${state.certs.length} 张云端证书`
            : `已同步 ${state.certs.length} 张云端证书（调试槽位 ${state.debugCertCount}/${state.maxDebugCerts}）`
        );
      }
    } else if (!silent) {
      showToast(`拉取 AGC 云端证书失败：${String(certRes.reason)}`);
    }
    if (devRes.status === "fulfilled") {
      state.agcDevices = devRes.value;
    }
  } finally {
    state.busyCerts = false;
    requestRender();
  }
}

const AUTO_SYNC_COOLDOWN_MS = 6000;
const lastDeviceAppSyncAt = new Map<string, number>();
const inFlightDeviceAppSync = new Map<string, Promise<void>>();

export async function syncCurrentDeviceAppsAndRefresh(
  udid?: string,
  opts?: { force?: boolean }
): Promise<void> {
  const targetUdid = (udid ?? state.selectedUdid ?? "").trim();
  const key = targetUdid || "__default__";
  const existing = inFlightDeviceAppSync.get(key);
  if (existing) {
    return existing;
  }
  const seq = state.deviceSelectSeq;
  const onlineDev = targetUdid
    ? state.devices.find((d) => d.udid === targetUdid && d.connected)
    : undefined;
  const now = Date.now();
  const lastAt = lastDeviceAppSyncAt.get(key) ?? 0;
  const shouldProbeDevice = Boolean(onlineDev) && (Boolean(opts?.force) || now - lastAt >= AUTO_SYNC_COOLDOWN_MS);

  const job = (async () => {
    try {
      if (shouldProbeDevice && targetUdid) {
        try {
          await syncDeviceDebugApps(targetUdid);
          lastDeviceAppSyncAt.set(key, Date.now());
        } catch {
          // 实时探测失败时继续读取本地对照缓存，避免阻塞页面渲染
        }
      }
      const [managed, apps, localHist] = await Promise.all([
        listManagedApps(targetUdid || undefined),
        loadDefaultSource(targetUdid || undefined),
        listLocalSignHistory(targetUdid || undefined),
      ]);
      if (seq !== state.deviceSelectSeq) return;
      state.managed = managed;
      state.apps = apps;
      state.localSignHistory = localHist;
      requestRender();
    } finally {
      inFlightDeviceAppSync.delete(key);
    }
  })();

  inFlightDeviceAppSync.set(key, job);
  return job;
}

export async function selectTargetUdid(udid: string): Promise<void> {
  state.deviceSelectSeq += 1;
  state.selectedUdid = udid;
  requestRender();
  await syncCurrentDeviceAppsAndRefresh(udid, { force: true });
  const active = getActiveDevice();
  showToast(`已切换目标设备：${active ? `${active.model} (${active.shortUdid})` : state.selectedUdid}`);
}

export async function runInspectLocalHap(
  hapPath: string,
  opts?: { preserveCustomBundle?: boolean }
): Promise<void> {
  const trimmed = hapPath.trim();
  if (!trimmed || state.busyInspect) return;
  state.localHapPath = trimmed;
  state.localInspected = null;
  if (!opts?.preserveCustomBundle) state.localCustomBundle = "";
  state.busyInspect = true;
  setTaskStatus("正在解析本地 HAP…", trimmed.split(/[\\/]/).pop() || trimmed, 45, false);
  requestRender();
  try {
    const meta = await inspectLocalHap(trimmed);
    if (state.localHapPath !== trimmed) return;
    state.localInspected = meta;
    if (!opts?.preserveCustomBundle || !state.localCustomBundle.trim()) {
      state.localCustomBundle = suggestCoexistBundleName(meta.bundleName);
    }
    const aclCount = (meta.autoAclList?.length || 0) + (meta.manualAclList?.length || 0);
    setTaskStatus("HAP 解析成功", `${meta.bundleName} v${meta.versionName}`, 100, true);
    showToast(
      aclCount > 0
        ? `已解析 ${meta.bundleName} v${meta.versionName}（含 ${aclCount} 项受限 ACL 权限）`
        : `已解析 ${meta.bundleName} v${meta.versionName}`
    );
  } catch (e) {
    state.localInspected = null;
    setTaskStatus("HAP 解析失败", String(e), 100, false);
    showToast(String(e));
  } finally {
    state.busyInspect = false;
    requestRender();
  }
}

export function renderInstallSheetHtml(): string {
  const task = state.installTask;
  if (!task) return "";
  const isDone = task.status === "done";
  const isError = task.status === "error";
  const isLanPush = task.connectKey.startsWith("LAN ");
  const stageNames = isLanPush ? LAN_PUSH_STAGE_NAMES : INSTALL_STAGE_NAMES;
  const statusBadge = isDone
    ? `<span class="pill pill-green">${isLanPush ? "已推送到手机" : "安装成功"}</span>`
    : isError
      ? `<span class="pill pill-red">${isLanPush ? "推送中断" : "安装中断"}</span>`
      : `<span class="pill pill-blue">${task.pct}%</span>`;

  const stepsHtml = stageNames.map((label, idx) => {
    const stepNo = idx + 1;
    let cls = "";
    let dot = String(stepNo);
    if (isDone || stepNo < task.stageIndex) {
      cls = "done";
      dot = "✓";
    } else if (stepNo === task.stageIndex) {
      cls = isError ? "error" : "active";
      dot = isError ? "!" : "•";
    }
    return `
      <div class="install-step ${cls}">
        <span class="install-step-dot">${dot}</span>
        <span>${stepNo}. ${label}</span>
      </div>
    `;
  }).join("");

  return `
    <section class="install-sheet" id="installSheet" aria-live="polite" aria-label="应用安装进度">
      <div class="install-sheet-head">
        <div style="min-width:0;">
          <div style="font-size:14px;font-weight:700;color:var(--text-1);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${escapeHtml(task.displayName)}</div>
          <div class="mono" style="font-size:11.5px;color:var(--text-3);margin-top:2px;">${escapeHtml(task.bundleName)}</div>
        </div>
        ${statusBadge}
      </div>

      <div class="progress-track">
        <div class="progress-fill ${isDone ? "done" : ""}" style="width:${Math.max(4, Math.min(100, task.pct))}%;${isError ? "background:var(--red);" : ""}"></div>
      </div>

      ${!isDone && !isError && (task.transferPct !== undefined || task.transferSpeed || task.transferSize) ? `
        <div class="mono" style="font-size:12px;color:var(--brand);font-weight:600;line-height:1.45;">
          ${task.stageIndex === 1 ? "下载进度" : "传输进度"}：${[
            task.transferPct !== undefined ? `${task.transferPct}%` : "",
            task.transferSpeed || "",
            task.transferSize || "",
          ].filter(Boolean).map(escapeHtml).join(" · ")}
        </div>
      ` : ""}

      <div class="install-steps">${stepsHtml}</div>

      <div style="font-size:12px;color:${isError ? "var(--red)" : "var(--text-2)"};line-height:1.45;word-break:break-word;">
        ${escapeHtml(task.detail)}
      </div>

      <div class="install-sheet-foot">
        <span class="mono" style="font-size:11px;color:var(--text-3);">
          ${task.connectKey ? `设备 ${escapeHtml(task.connectKey)}` : "未绑定目标设备"}
        </span>
        <div style="display:flex;align-items:center;gap:8px;">
          ${isError ? `<button class="btn btn-primary btn-sm" id="btnInstallErrAi">复制 AI 诊断包</button><button class="btn btn-secondary btn-sm" id="btnInstallErrExport">导出报告</button>` : ""}
          ${isDone && !isLanPush ? `<button class="btn btn-primary btn-sm" id="btnLaunchInstalledApp" ${state.busyLaunch ? "disabled" : ""}>${state.busyLaunch ? "启动中…" : "立即打开"}</button>` : ""}
          <button class="btn btn-secondary btn-sm" id="btnCloseInstallSheet" ${!isDone && !isError ? "disabled" : ""}>关闭</button>
        </div>
      </div>
    </section>
  `;
}

export async function executeInstallPipeline(spec: PendingInstallSpec): Promise<InstallPipelineResult | null> {
  if (state.busyInstall) return null;
  state.busyInstall = true;
  const active = getActiveDevice();
  const useLan = Boolean(spec.preferLanPush || !active?.connected);
  const lanPeer = useLan ? getOnlinePairedLanPeer(spec.targetUdid) : null;
  const resolvedUdid = spec.targetUdid || (useLan ? lanPeer?.deviceUdid : active?.udid) || active?.udid || "";
  const initConnKey = useLan && lanPeer ? `LAN ${lanPeer.ip}` : (active?.connectKey || "");
  state.installTask = {
    bundleName: spec.bundleName,
    displayName: spec.displayName,
    stageIndex: 1,
    totalStages: 5,
    stageLabel: useLan && lanPeer ? LAN_PUSH_STAGE_NAMES[0] : INSTALL_STAGE_NAMES[0],
    detail: spec.remoteHapUrl ? "正在连接远端下载最新安装包…" : "正在准备安装包并校验本地缓存…",
    pct: 10,
    status: "running",
    deviceUdid: resolvedUdid,
    connectKey: initConnKey,
  };
  setTaskStatus(useLan && lanPeer ? "推送到手机中…" : "安装中…", `${spec.displayName} (1/5)`, 15, false);
  requestRender();

  try {
    const res = await runAppInstallPipeline({
      bundleName: spec.bundleName,
      displayName: spec.displayName,
      sourceType: spec.sourceType,
      versionName: spec.versionName,
      sizeMb: spec.sizeMb,
      localHapPath: spec.localHapPath,
      remoteHapUrl: spec.remoteHapUrl,
      udid: resolvedUdid || undefined,
      keepOriginalBundle: spec.keepOriginalBundle,
      useCache: spec.forceFreshDownload ? false : state.useInstallCache,
      preferLanPush: spec.preferLanPush,
    });
    const pushed = Boolean(res.pushedToPhone || !res.installedOnDevice);
    state.installTask = {
      bundleName: res.bundleName,
      displayName: res.displayName,
      stageIndex: 5,
      totalStages: 5,
      stageLabel: pushed ? LAN_PUSH_STAGE_NAMES[4] : INSTALL_STAGE_NAMES[4],
      detail: res.summary,
      pct: 100,
      status: "done",
      deviceUdid: res.deviceUdid,
      connectKey: res.connectKey,
    };
    setTaskStatus(pushed ? "已推送至手机" : "安装完成", `${res.displayName} → ${res.connectKey}`, 100, true);
    showToast(
      pushed
        ? `${res.displayName} 已推送至手机端「本地自签」列表，请在手机弹窗中点击安装`
        : `${res.displayName} 已安装到设备，可点击「立即打开」启动`
    );
    const [managed, apps, cacheStats, localHist] = await Promise.all([
      listManagedApps(state.selectedUdid || undefined),
      loadDefaultSource(state.selectedUdid || undefined),
      getCacheStats(),
      listLocalSignHistory(state.selectedUdid || undefined),
    ]);
    state.managed = managed;
    state.apps = apps;
    state.cacheStats = cacheStats;
    state.localSignHistory = localHist;
    return res;
  } catch (e) {
    const msg = String(e);
    const cur = state.installTask;
    state.installTask = {
      bundleName: spec.bundleName,
      displayName: spec.displayName,
      stageIndex: cur?.stageIndex || 1,
      totalStages: 5,
      stageLabel: cur?.stageLabel || INSTALL_STAGE_NAMES[0],
      detail: msg,
      pct: cur?.pct || 20,
      status: "error",
      deviceUdid: active?.udid || "",
      connectKey: active?.connectKey || "",
    };
    setTaskStatus("安装失败", spec.displayName, 100, false);
    showToast(`安装未完成：${msg}`);
    return null;
  } finally {
    state.busyInstall = false;
    requestRender();
  }
}

export async function triggerInstallCheck(pkg: string, opts?: Partial<PendingInstallSpec>): Promise<void> {
  if (state.busyInstall) return;
  const storeApp = state.apps.find((a) => a.originalBundleName === pkg);
  const spec: PendingInstallSpec = {
    bundleName: pkg,
    displayName: opts?.displayName || storeApp?.name || pkg,
    sourceType:
      opts?.sourceType ||
      (storeApp ? `${storeApp.repoName || "商店源"} (${storeApp.sourceKind || "JSON"})` : "本地自签"),
    versionName: opts?.versionName || storeApp?.latestVersion || storeApp?.versionName,
    sizeMb:
      opts?.sizeMb ??
      (storeApp && storeApp.sizeBytes > 0 ? Number((storeApp.sizeBytes / (1024 * 1024)).toFixed(1)) : undefined),
    localHapPath: opts?.localHapPath,
    remoteHapUrl: opts?.remoteHapUrl || storeApp?.resolvedDownloadUrl || storeApp?.updateUrl,
    keepOriginalBundle: opts?.keepOriginalBundle ?? true,
    targetUdid: opts?.targetUdid,
    preferLanPush: opts?.preferLanPush,
    forceFreshDownload: opts?.forceFreshDownload ?? Boolean(storeApp?.hasUpdate),
  };

  const activeDev = getActiveDevice();
  const lanFallback = !activeDev?.connected ? getOnlinePairedLanPeer(opts?.targetUdid) : null;
  if (!activeDev?.connected && lanFallback) {
    await executeInstallPipeline({
      ...spec,
      targetUdid: opts?.targetUdid || lanFallback.deviceUdid,
      preferLanPush: true,
    });
    return;
  }

  state.busyInstall = true;
  const target = activeDev?.udid;
  setTaskStatus("碰撞检查中…", pkg, 25, false);
  requestRender();
  try {
    const accountPool = state.certs.map((c) => c.sha256).filter(Boolean);
    const res = await checkCollision(pkg, state.certSha256, target, accountPool);
    if (res.action === "conflict_require_gate") {
      setTaskStatus("等待冲突决策", pkg, 50, false);
      state.conflictBundle = pkg;
      state.conflictReason = res.reason;
      state.conflictProvisionType = res.existingProvisionType || "";
      state.conflictDistributionType = res.existingDistributionType || "";
      state.conflictSameAccount = Boolean(res.sameAccountCert);
      state.pendingInstall = spec;
      state.activeModal = "conflict";
      state.busyInstall = false;
      requestRender();
      return;
    }
  } catch (e) {
    setTaskStatus("碰撞检查失败", String(e), 100, false);
    showToast(`检查失败：${String(e)}`);
    state.busyInstall = false;
    requestRender();
    return;
  }
  state.busyInstall = false;
  await executeInstallPipeline(spec);
}

export function bindInstallSheetEvents(): void {
  document.getElementById("btnLaunchInstalledApp")?.addEventListener("click", async () => {
    const task = state.installTask;
    if (!task || state.busyLaunch) return;
    state.busyLaunch = true;
    requestRender();
    try {
      const msg = await launchInstalledApp(task.bundleName, task.deviceUdid || undefined);
      showToast(msg);
    } catch (e) {
      showToast(`启动失败：${String(e)}`);
    } finally {
      state.busyLaunch = false;
      requestRender();
    }
  });

  document.getElementById("btnInstallErrAi")?.addEventListener("click", () => {
    const detail = state.installTask?.detail || "";
    void copyDiagnosticForAi(detail);
  });
  document.getElementById("btnInstallErrExport")?.addEventListener("click", () => {
    const detail = state.installTask?.detail || "";
    void exportDiagnosticMarkdown(detail);
  });

  document.getElementById("btnCloseInstallSheet")?.addEventListener("click", () => {
    state.installTask = null;
    requestRender();
  });
}
