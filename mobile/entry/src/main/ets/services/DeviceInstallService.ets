import { storeDownloadUrl } from '../store/StoreDownload';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CoreBridge, HapMetaResult } from '../native/CoreBridge';
import { ArkDockDb } from '../storage/ArkDockDb';
import { githubProject, isVersion } from '../store/StoreRelease';
import { isUpdateManifestUrl } from '../store/UpdateManifest';
import { isNewerVersion, isPrereleaseVersion } from '../utils/VersionUtil';
import { HapDownloadProgress, SourceUpdater } from '../store/SourceUpdater';
import { HdcClient } from '../hdc/HdcClient';
import { DevEcoOAuthService, extractUdidFromBmOutput } from '../provision/DevEcoOAuthService';
import { ManagedApp, StoreApp } from '../model/UiModels';
import { isAuthExpiredError } from './CloudAccountService';

const LOG_DOMAIN = 0xD002;
const LOG_TAG = 'DeviceInstallService';

export interface CollisionCheckResult {
  conflict: boolean;
  provisionType: string;
  version: string;
}

export interface UdidProbeResult {
  online: boolean;
  udid: string;
  shortUdid: string;
  hint: string;
}

export interface ScanDebugAppsResult {
  ok: boolean;
  error: string;
  scanned: Array<ManagedApp>;
  versionMap: Map<string, string>;
}

export interface SignInstallParams {
  hdc: HdcClient;
  oauth: DevEcoOAuthService;
  filesDir: string;
  portNum: number;
  inputHapPath: string;
  targetBundleName: string;
  displayName?: string;
  detachedSelf: boolean;
  fullDeviceUdid: string;
  realName: boolean;
  ensureUdid: () => Promise<string>;
  onStage: (text: string) => void;
}

export interface SignInstallOutcome {
  ok: boolean;
  signedOutPath: string;
  desiredBundleName: string;
  installedVersion: string;
  rateKBps: number;
  toastMessage: string;
  refreshHistoryOnly: boolean;
  signatureConflict?: boolean;
}

export interface StoreDownloadOutcome {
  meta?: HapMetaResult;
  ok: boolean;
  localPath: string;
  downloadedBytes: number;
  bundleName: string;
  error: string;
}

export async function probeAndReadUdid(
  hdc: HdcClient,
  portNum: number,
  onHint: (hint: string) => void
): Promise<UdidProbeResult> {
  if (portNum <= 0 || portNum > 65535) {
    return { online: false, udid: '', shortUdid: '', hint: '' };
  }
  const execRes = await hdc.connectAndExecute(portNum, 'bm get -u', (log: string) => {
    const lines = log.split('\n');
    const last = lines[lines.length - 1];
    if (last) {
      onHint(last);
    }
  });
  if (!execRes.ok) {
    return {
      online: false,
      udid: '',
      shortUdid: '',
      hint: `HDC 握手失败: ${execRes.error}`
    };
  }
  const udid = extractUdidFromBmOutput(execRes.output);
  if (udid) {
    const shortUdid = `${udid.slice(0, 8)}…${udid.slice(-4)}`;
    AppStorage.setOrCreate('boundDeviceUdid', udid);
    if (ArkDockDb.isReady()) {
      await ArkDockDb.setSetting('boundDeviceUdid', udid);
      await ArkDockDb.setSetting('hdcdPort', String(portNum));
    }
    return {
      online: true,
      udid,
      shortUdid,
      hint: `RSA 握手成功 · 已获取本机 UDID ${shortUdid}`
    };
  }
  return {
    online: true,
    udid: '',
    shortUdid: '',
    hint: `RSA 握手成功 (127.0.0.1:${portNum})，未解析到 UDID`
  };
}

export async function scanDebugAppsOnDevice(
  hdc: HdcClient,
  portNum: number,
  realName: boolean,
  storeApps: Array<StoreApp>,
  autoRenewMap: Record<string, boolean>
): Promise<ScanDebugAppsResult> {
  // 单次 HDC 会话内 8 路并发批扫所有非系统包（实测 62 个包约 3s，避免逐包 62 次 RSA 握手耗时 25s+）
  const batchCmd =
    'n=0; for b in $(bm dump -a); do ' +
    'case "$b" in ID:*|*:*|com.huawei.*|com.ohos.*|ohos.*|com.atomicservice.*|com.harmonyos.*) continue;; esac; ' +
    '(o=$(bm dump -n "$b" 2>/dev/null); ' +
    'v=$(echo "$o"|grep \'"versionName"\'|grep -v \'""\'|tail -n1); ' +
    'p=$(echo "$o"|grep -m1 \'"appProvisionType"\'); ' +
    'u=$(echo "$o"|grep -m1 \'"updateTime"\'); ' +
    'i=$(echo "$o"|grep -m1 \'"installTime"\'); ' +
    'printf "PKG|%s|%s|%s|%s|%s\\n" "$b" "$v" "$p" "$u" "$i") & ' +
    'n=$((n+1)); [ $((n%8)) -eq 0 ] && wait; done; wait';
  const batchRes = await hdc.connectAndExecute(portNum, batchCmd);
  if (!batchRes.ok || !batchRes.output) {
    return { ok: false, error: batchRes.error || '无返回', scanned: [], versionMap: new Map<string, string>() };
  }
  const now = Date.now();
  const validDays = realName ? 365 : 14;
  const scanned: Array<ManagedApp> = [];
  const freshVerMap = new Map<string, string>();
  const rawLines = batchRes.output.split(/\r?\n/);
  for (let idx = 0; idx < rawLines.length; idx++) {
    const line = rawLines[idx].trim();
    if (!line.startsWith('PKG|')) continue;
    const cols = line.split('|');
    if (cols.length < 6) continue;
    const bn = cols[1].trim();
    if (!bn) continue;
    const verMatch = cols[2].match(/"versionName"\s*:\s*"([^"]+)"/);
    const ver = verMatch ? verMatch[1] : '未知';
    freshVerMap.set(bn, ver);
    const provMatch = cols[3].match(/"appProvisionType"\s*:\s*"([^"]+)"/);
    if ((provMatch ? provMatch[1].toLowerCase() : '') !== 'debug') continue;
    const updMatch = cols[4].match(/"updateTime"\s*:\s*(\d+)/);
    const instMatch = cols[5].match(/"installTime"\s*:\s*(\d+)/);
    const updTs = updMatch ? Number(updMatch[1]) : 0;
    const instTs = instMatch ? Number(instMatch[1]) : 0;
    const effectiveTs = Math.max(updTs, instTs) || now;
    const expireAt = effectiveTs + validDays * 86400 * 1000;
    const daysLeft = Math.max(0, Math.ceil((expireAt - now) / 86400000));
    const storeMatch = storeApps.find((a: StoreApp) => a.bundleName === bn);
    const appName = storeMatch ? storeMatch.name : (bn === 'dev.arkdock.app' ? '方舟坞 ArkDock' : bn);
    const savedAuto = autoRenewMap[bn];
    scanned.push({
      name: appName,
      bundleName: bn,
      version: ver,
      daysLeft,
      autoRenew: savedAuto !== undefined ? savedAuto : true,
      isSelf: bn === 'dev.arkdock.app'
    });
    if (ArkDockDb.isReady()) {
      await ArkDockDb.upsertManagedApp({
        bundleName: bn,
        appName,
        version: ver,
        originalBundleName: bn,
        coexist: false,
        installedAt: effectiveTs,
        expireAt,
        renewTrack: realName ? 'long_365' : 'short_14',
        sourceRepo: '本机扫描',
        lastStatus: '已扫描'
      });
    }
  }
  return { ok: true, error: '', scanned, versionMap: freshVerMap };
}

export async function checkBundleSignatureCollision(
  hdc: HdcClient,
  portNum: number,
  bundleName: string,
  certSha256: string
): Promise<CollisionCheckResult> {
  if (portNum <= 0) {
    return { conflict: false, provisionType: '', version: '' };
  }
  const res = await hdc.connectAndExecute(portNum, `bm dump -n ${bundleName}`);
  if (!res.ok || !res.output || res.output.includes('not found') || res.output.includes('error:')) {
    return { conflict: false, provisionType: '', version: '' };
  }
  const provMatch = res.output.match(/"appProvisionType"\s*:\s*"([^"]+)"/);
  const provType = provMatch ? provMatch[1].toLowerCase() : 'debug';
  const verMatches = res.output.match(/"versionName"\s*:\s*"([^"]+)"/g);
  const lastVerRaw = verMatches && verMatches.length > 0 ? verMatches[verMatches.length - 1] : '';
  const verMatch = lastVerRaw.match(/"versionName"\s*:\s*"([^"]+)"/);
  const existingVer = verMatch ? verMatch[1] : '';
  // 鸿蒙 API 26 同账号不同调试证书按 appIdentifier 可直接覆盖安装并保留数据；
  // 仅对应用市场正式版 (release) 提前拦截，跨账号调试包冲突由安装阶段系统错误回退弹窗处理。
  if (provType === 'release') {
    return { conflict: true, provisionType: provType, version: existingVer };
  }
  return { conflict: false, provisionType: provType, version: existingVer };
}

export async function launchBundleViaHdc(
  hdc: HdcClient,
  portNum: number,
  bundleName: string
): Promise<string> {
  const dumpRes = await hdc.connectAndExecute(portNum, `bm dump -n ${bundleName}`);
  let abilityName = 'EntryAbility';
  if (dumpRes.ok && dumpRes.output) {
    const m = dumpRes.output.match(/"mainElementName"\s*:\s*"([^"]+)"/);
    if (m && m[1]) {
      abilityName = m[1];
    }
  }
  const res = await hdc.connectAndExecute(portNum, `aa start -a ${abilityName} -b ${bundleName}`);
  return res.ok ? `已启动 ${bundleName}` : `启动失败: ${res.error || '请检查无线调试状态'}`;
}

export async function executeSignAndInstallHap(params: SignInstallParams): Promise<SignInstallOutcome> {
  let workHap = params.inputHapPath.trim();
  const meta = CoreBridge.inspectHap(workHap);
  if (!meta.ok) {
    return {
      ok: false,
      signedOutPath: '',
      desiredBundleName: '',
      installedVersion: '',
      rateKBps: 0,
      toastMessage: `HAP 解析失败: ${meta.error}`,
      refreshHistoryOnly: false
    };
  }
  let abcHits = 0;
  const desiredBn = params.targetBundleName.trim() || meta.bundleName;
  if (desiredBn !== meta.bundleName) {
    params.onStage(`1/4 同长改包并修补 .abc (${desiredBn})…`);
    const rewrittenPath = `${params.filesDir}/rewritten_${desiredBn}.hap`;
    const rw = CoreBridge.rewriteHapBundle(workHap, rewrittenPath, desiredBn);
    if (!rw.ok) {
      return {
        ok: false,
        signedOutPath: '',
        desiredBundleName: desiredBn,
        installedVersion: '',
        rateKBps: 0,
        toastMessage: `改包失败: ${rw.error}`,
        refreshHistoryOnly: false
      };
    }
    workHap = rewrittenPath;
    abcHits = rw.abcPatchedHits;
  }

  let udid = params.fullDeviceUdid;
  if (!udid) {
    params.onStage(`2/4 连接 127.0.0.1:${params.portNum} 获取本机 UDID…`);
    udid = await params.ensureUdid();
    if (!udid) {
      return {
        ok: false,
        signedOutPath: '',
        desiredBundleName: desiredBn,
        installedVersion: '',
        rateKBps: 0,
        toastMessage: '未能通过回环 HDC 获取本机 UDID，请检查无线调试状态',
        refreshHistoryOnly: false
      };
    }
  }

  const aclList: string[] = meta.autoAclPermissions || [];
  params.onStage(aclList.length > 0
    ? `3/4 端侧 AGC 自动签发（透传 ${aclList.length} 项 ACL）…`
    : '3/4 端侧 AGC 自动签发与重签名…');
  const syncedPwd = ArkDockDb.isReady() ? await ArkDockDb.getSetting('syncedKeystorePwd', '') : '';
  const syncedAlias = ArkDockDb.isReady() ? await ArkDockDb.getSetting('syncedKeyAlias', '') : '';
  const signedOut = `${params.filesDir}/signed_${desiredBn}.hap`;
  let signRes = await params.oauth.autoSignApp({
    deviceUdid: udid,
    inputHapPath: workHap,
    outputHapPath: signedOut,
    aclPermissions: aclList,
    keystorePwd: syncedPwd.length > 0 ? syncedPwd : undefined,
    keyAlias: syncedAlias.length > 0 ? syncedAlias : undefined
  });
  if (!signRes.ok && isAuthExpiredError(signRes.error || '')) {
    params.onStage('3/4 Token 过期，静默刷新后重试自动签名…');
    const ref = await params.oauth.refreshSession();
    if (ref.ok) {
      signRes = await params.oauth.autoSignApp({
        deviceUdid: udid,
        inputHapPath: workHap,
        outputHapPath: signedOut,
        aclPermissions: aclList,
        keystorePwd: syncedPwd.length > 0 ? syncedPwd : undefined,
        keyAlias: syncedAlias.length > 0 ? syncedAlias : undefined
      });
    }
  }
  if (!signRes.ok) {
    const rawErr = signRes.error || '请先在账号页完成华为 OAuth 登录';
    const friendlyErr = rawErr.includes('quota (3/3) reached')
      ? '云端 3 张调试证书已满且与本机 .p12 未配对：请先在「我的 → 电脑端同步」同步私钥，或在「云端调试证书」删除 1 张旧证书'
      : `端侧自动签名失败: ${rawErr}`;
    return {
      ok: false,
      signedOutPath: '',
      desiredBundleName: desiredBn,
      installedVersion: '',
      rateKBps: 0,
      toastMessage: friendlyErr,
      refreshHistoryOnly: false
    };
  }

  params.onStage(`4/4 回环 HDC 流式推送并安装至本机 (${params.portNum})…`);
  const remotePath = `/data/local/tmp/arkdock_${Date.now()}.hap`;
  const inst = await params.hdc.pushAndInstallHap(params.portNum, signedOut, remotePath, params.detachedSelf, (log: string) => {
    const lines = log.split('\n');
    const last = lines[lines.length - 1];
    if (last) {
      params.onStage(last);
    }
  });
  const now = Date.now();
  if (!inst.ok) {
    await ArkDockDb.addLocalSignHistory({
      id: 0,
      hapPath: signedOut,
      appName: desiredBn,
      originalBundleName: meta.bundleName,
      signedBundleName: desiredBn,
      version: meta.versionName,
      aclRiskLevel: meta.aclRiskLevel,
      autoAclJson: JSON.stringify(meta.autoAclPermissions),
      abcPatchedHits: abcHits,
      signedAt: now,
      status: '已签待装'
    });
    const errLower = (inst.error || '').toLowerCase();
    const isSigConflict = errLower.includes('signature') || errLower.includes('9568289') || errLower.includes('verify_signature');
    return {
      ok: false,
      signedOutPath: signedOut,
      desiredBundleName: desiredBn,
      installedVersion: meta.versionName || '',
      rateKBps: 0,
      toastMessage: isSigConflict
        ? '系统拒绝覆盖：已装包与当前账号签名不同，已为你打开改包共存选项'
        : `端侧签名已完成（已存沙箱），但无线调试安装失败: ${inst.error}`,
      refreshHistoryOnly: true,
      signatureConflict: isSigConflict
    };
  }

  const friendlyName = (params.displayName || '').trim() || desiredBn;
  const installedVer = meta.versionName || '1.0.0';
  const targetDays = params.realName ? 365 : 14;
  await ArkDockDb.addLocalSignHistory({
    id: 0,
    hapPath: signedOut,
    appName: friendlyName,
    originalBundleName: meta.bundleName,
    signedBundleName: desiredBn,
    version: installedVer,
    aclRiskLevel: meta.aclRiskLevel,
    autoAclJson: JSON.stringify(meta.autoAclPermissions),
    abcPatchedHits: abcHits,
    signedAt: now,
    status: '免电脑已装'
  });
  await ArkDockDb.upsertManagedApp({
    bundleName: desiredBn,
    appName: friendlyName,
    version: installedVer,
    originalBundleName: meta.bundleName,
    coexist: desiredBn !== meta.bundleName,
    installedAt: now,
    expireAt: now + targetDays * 86400 * 1000,
    renewTrack: params.realName ? 'long_365' : 'short_14',
    sourceRepo: '本机端侧自签',
    lastStatus: '已安装'
  });
  return {
    ok: true,
    signedOutPath: signedOut,
    desiredBundleName: desiredBn,
    installedVersion: installedVer,
    rateKBps: inst.rateKBps,
    toastMessage: `端侧签名并免电脑安装成功：${friendlyName} v${installedVer} (${inst.rateKBps} KB/s)`,
    refreshHistoryOnly: false
  };
}

export async function prepareStoreHapForInstall(
  app: StoreApp,
  filesDir: string,
  onStage: (text: string) => void,
  useInstallCache: boolean = true,
  onProgress?: (progress: HapDownloadProgress) => void
): Promise<StoreDownloadOutcome> {
  let url = storeDownloadUrl(app);
  let expectedVersion = app.version;
  if (githubProject(url) || isUpdateManifestUrl(url)) {
    onStage(`正在解析 ${app.name} 最新 Release…`);
    const resolved = await SourceUpdater.resolveGitHubHapUrl(url, isPrereleaseVersion(app.version || ''));
    if (!resolved.ok) {
      return {
        ok: false,
        localPath: '',
        downloadedBytes: 0,
        bundleName: '',
        error: `解析 GitHub Release 失败: ${resolved.error}`
      };
    }
    url = resolved.downloadUrl;
    expectedVersion = resolved.version;
  }
  if (!url || (!url.startsWith('http://') && !url.startsWith('https://'))) {
    return {
      ok: false,
      localPath: '',
      downloadedBytes: 0,
      bundleName: '',
      error: '该应用暂无手机直链下载，请在「自签」页导入本地 .hap'
    };
  }
  const destPath = `${filesDir}/store_${app.id.replace(/[^a-zA-Z0-9._-]/g, '_')}.hap`;
  let needDownload = true;
  if (useInstallCache && !app.hasUpdate) {
    try {
      if (fs.accessSync(destPath)) {
        const cachedMeta = CoreBridge.inspectHap(destPath);
        // 缓存包的包名、版本必须与本次目标一致；用户确认的更新总是重新下载校验
        if (cachedMeta.ok && cachedMeta.bundleName === app.bundleName &&
          isVersion(expectedVersion, false) && isVersion(cachedMeta.versionName, false) &&
          CoreBridge.matchesExpectedHapVersion(cachedMeta.versionName, expectedVersion)) {
          needDownload = false;
        }
      }
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Check cached HAP failed: %{public}s', String(err));
    }
  }
  let downloadedBytes = 0;
  if (needDownload) {
    onStage(`正在下载 ${app.name}…`);
    const dl = await SourceUpdater.downloadHap(url, destPath, onProgress);
    if (!dl.ok) {
      return { ok: false, localPath: '', downloadedBytes: 0, bundleName: '',
        error: `下载失败: ${dl.error}` };
    }
    downloadedBytes = dl.bytes;
  }
  const meta = CoreBridge.inspectHap(destPath);
  if (!meta.ok) {
    return {
      ok: false,
      localPath: destPath,
      downloadedBytes,
      bundleName: '',
      error: `安装包解析失败: ${meta.error}`
    };
  }
  if (app.hasUpdate && (meta.bundleName !== app.bundleName || !app.checkedVersion || !isVersion(meta.versionName, false) ||
    !isNewerVersion(meta.versionName, app.installedVersion || '') ||
    !CoreBridge.matchesExpectedHapVersion(meta.versionName, app.checkedVersion))) {
    return { ok: false, localPath: '', downloadedBytes, bundleName: '',
      error: `下载包的包名或版本与检查结果不符（包内 ${meta.bundleName} v${meta.versionName}，预期 ${app.bundleName} v${app.checkedVersion}），已停止更新。` };
  }
  return {
    ok: true,
    localPath: destPath,
    downloadedBytes,
    meta,
    bundleName: meta.bundleName || app.bundleName,
    error: ''
  };
}
