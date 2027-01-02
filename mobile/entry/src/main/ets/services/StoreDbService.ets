import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HuksVault } from '../security/HuksVault';
import { SyncPayload, SyncStoreAppItem } from '../sync/SyncClient';
import { ArkDockDb, DbLocalSignRecord, DbManagedAppRow, DbRepoRow, DbStoreAppRow } from '../storage/ArkDockDb';
import { isOfficialBuiltinRepoUrl, SourceUpdater } from '../store/SourceUpdater';
import { githubProject, isHapLink } from '../store/StoreRelease';
import { isUpdateManifestUrl } from '../store/UpdateManifest';
import { ManagedApp, RepoItem, StoreApp } from '../model/UiModels';
import { normalizeVersionStr } from '../utils/VersionUtil';

const LOG_DOMAIN = 0xD002;
const LOG_TAG = 'StoreDbService';

export interface StoreDbSnapshot {
  repos: Array<RepoItem> | null;
  apps: Array<StoreApp>;
  managedApps: Array<ManagedApp> | null;
  localSignHistory: Array<DbLocalSignRecord>;
  installedVersionMap: Map<string, string>;
}

export interface AddRepoResult {
  ok: boolean;
  appCount: number;
  error: string;
}

export { normalizeVersionStr, compareVersions, isNewerVersion } from '../utils/VersionUtil';

export async function loadAutoRenewMap(): Promise<Record<string, boolean>> {
  if (!ArkDockDb.isReady()) {
    return {};
  }
  try {
    const raw = await ArkDockDb.getSetting('auto_renew_map', '{}');
    return JSON.parse(raw || '{}') as Record<string, boolean>;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Failed to parse auto_renew_map: %{public}s', String(err));
    return {};
  }
}

export async function saveAutoRenewPref(bundleName: string, isOn: boolean): Promise<void> {
  if (!ArkDockDb.isReady()) {
    return;
  }
  const map = await loadAutoRenewMap();
  map[bundleName] = isOn;
  await ArkDockDb.setSetting('auto_renew_map', JSON.stringify(map));
}

export function applyInstalledVersionsToApps(
  apps: Array<StoreApp>,
  installedVersionMap: Map<string, string>
): Array<StoreApp> {
  if (apps.length === 0) {
    return apps;
  }
  return apps.map((a: StoreApp): StoreApp => {
    const instVer = installedVersionMap.get(a.bundleName) ?? '';
    return {
      id: a.id,
      name: a.name,
      category: a.category,
      iconUrl: a.iconUrl,
      highlights: a.highlights,
      screenshots: a.screenshots,
      bundleName: a.bundleName,
      version: a.version,
      compat: a.compat,
      hasNativeSo: a.hasNativeSo,
      aclNote: a.aclNote,
      summary: a.summary,
      changelog: a.changelog,
      sha256: a.sha256,
      sizeLabel: a.sizeLabel,
      downloadUrl: a.downloadUrl,
      sourceType: a.sourceType,
      repoId: a.repoId,
      repoName: a.repoName,
      installedVersion: instVer,
      hasUpdate: a.installedVersion === instVer && Boolean(a.hasUpdate && a.checkedUrl && a.checkedVersion),
      checkedVersion: a.installedVersion === instVer ? a.checkedVersion : undefined,
      checkedUrl: a.installedVersion === instVer ? a.checkedUrl : undefined,
      checkNote: a.installedVersion === instVer ? a.checkNote : undefined
    };
  });
}

function parseStringArrayJson(raw?: string): Array<string> {
  if (!raw || raw.trim().length < 2) return [];
  try {
    const parsed = JSON.parse(raw) as Array<string>;
    if (!Array.isArray(parsed)) return [];
    const out: Array<string> = [];
    for (let i = 0; i < parsed.length; i++) {
      const s = typeof parsed[i] === 'string' ? parsed[i].trim() : '';
      if (s.length > 0) out.push(s);
    }
    return out;
  } catch {
    return [];
  }
}

export function mapDbStoreApp(
  row: DbStoreAppRow,
  repoNameMap: Map<string, string>,
  installedVersionMap: Map<string, string>
): StoreApp {
  const instVer = installedVersionMap.get(row.bundleName) ?? '';
  const verStr = /^[vV]?\d/.test(row.version) ? `v${normalizeVersionStr(row.version)}` : row.version;
  const cat = (row.category || '未分类').trim() || '未分类';
  return {
    id: row.id,
    name: row.name,
    category: cat,
    iconUrl: (row.iconUrl || '').trim(),
    highlights: parseStringArrayJson(row.highlightsJson),
    screenshots: parseStringArrayJson(row.screenshotsJson),
    bundleName: row.bundleName,
    version: verStr,
    compat: 'full',
    hasNativeSo: false,
    aclNote: '',
    summary: row.description || row.bundleName,
    changelog: '',
    sha256: '',
    sizeLabel: row.sizeLabel || '--',
    downloadUrl: row.downloadUrl,
    sourceType: row.sourceType,
    repoId: row.repoId,
    repoName: repoNameMap.get(row.repoId) ?? '',
    installedVersion: instVer,
    hasUpdate: false
  };
}

export async function loadStoreAndManagedSnapshot(
  existingVersionMap: Map<string, string>, useManagedVersions: boolean = true
): Promise<StoreDbSnapshot | null> {
  if (!ArkDockDb.isReady()) {
    return null;
  }
  const versionMap = new Map<string, string>(existingVersionMap);
  const dbRepos = await ArkDockDb.listRepos();
  const repoNameMap = new Map<string, string>();
  let repos: Array<RepoItem> | null = null;
  if (dbRepos.length > 0) {
    const seenUrls = new Set<string>();
    const deduped: Array<RepoItem> = [];
    for (let i = 0; i < dbRepos.length; i++) {
      const r = dbRepos[i];
      repoNameMap.set(r.id, r.name);
      if (seenUrls.has(r.url)) {
        continue;
      }
      seenUrls.add(r.url);
      deduped.push({
        id: r.id,
        name: r.name,
        url: r.url,
        builtin: r.id === 'official-arkdock',
        appCount: r.appCount,
        lastSyncedAt: r.lastSyncedAt
      });
    }
    repos = deduped;
  }

  const dbApps = await ArkDockDb.listStoreApps();
  const merged: Array<StoreApp> = [];
  const seen = new Set<string>();
  for (let i = 0; i < dbApps.length; i++) {
    const row = dbApps[i];
    if (dbRepos.some((r: DbRepoRow) => r.id === row.repoId && !r.enabled)) continue;
    const mapped = mapDbStoreApp(row, repoNameMap, versionMap);
    if (!seen.has(mapped.bundleName)) {
      seen.add(mapped.bundleName);
      merged.push(mapped);
    }
  }

  const dbManaged = await ArkDockDb.listManagedApps();
  const autoRenewMap = await loadAutoRenewMap();
  let managedApps: Array<ManagedApp> | null = null;
  if (dbManaged.length > 0) {
    const now = Date.now();
    managedApps = dbManaged.map((m: DbManagedAppRow): ManagedApp => {
      if (useManagedVersions && !versionMap.has(m.bundleName)) {
        versionMap.set(m.bundleName, m.version);
      }
      const savedAuto = autoRenewMap[m.bundleName];
      return {
        name: m.appName,
        bundleName: m.bundleName,
        version: m.version,
        daysLeft: Math.max(0, Math.ceil((m.expireAt - now) / 86400000)),
        autoRenew: savedAuto !== undefined ? savedAuto : true,
        isSelf: m.bundleName === 'dev.arkdock.app'
      };
    });
  }

  const localSignHistory = await ArkDockDb.listLocalSignHistory(30);
  return {
    repos,
    apps: applyInstalledVersionsToApps(merged, versionMap),
    managedApps,
    localSignHistory,
    installedVersionMap: versionMap
  };
}

function writeBase64File(targetPath: string, b64: string): boolean {
  try {
    const helper = new util.Base64Helper();
    const bytes = helper.decodeSync(b64);
    const f = fs.openSync(targetPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, bytes.buffer);
    } finally {
      fs.closeSync(f);
    }
    return true;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'writeBase64File failed for %{public}s: %{public}s', targetPath, String(err));
    return false;
  }
}

async function sealSyncedCredentials(
  filesDir: string,
  accountName: string,
  payload: SyncPayload
): Promise<number> {
  const vaultDir = `${filesDir}/huks_vault`;
  const autosignDir = `${filesDir}/creds/deveco_autosign`;
  try {
    if (!fs.accessSync(autosignDir)) {
      fs.mkdirSync(autosignDir, true);
    }
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'mkdir autosignDir failed: %{public}s', String(err));
  }
  let sealedCount = 0;
  if (payload.p12Base64) {
    const wrote = writeBase64File(`${autosignDir}/arkdock_debug.p12`, payload.p12Base64);
    const sealed = await HuksVault.sealCredentialFile(accountName, vaultDir, 'debug_keystore_p12', payload.p12Base64);
    if (wrote || sealed) {
      sealedCount += 1;
    }
  }
  if (payload.cerBase64) {
    const wrote = writeBase64File(`${autosignDir}/arkdock_debug.cer`, payload.cerBase64);
    const sealed = await HuksVault.sealCredentialFile(accountName, vaultDir, 'debug_cert_cer', payload.cerBase64);
    if (wrote || sealed) {
      sealedCount += 1;
    }
  }
  if (payload.p7bBase64) {
    const wrote = writeBase64File(`${autosignDir}/arkdock_debug.p7b`, payload.p7bBase64);
    const sealed = await HuksVault.sealCredentialFile(accountName, vaultDir, 'debug_profile_p7b', payload.p7bBase64);
    if (wrote || sealed) {
      sealedCount += 1;
    }
  }
  if (payload.devecoSessionJson && payload.devecoSessionJson.trim().length > 0) {
    try {
      const credsDir = `${filesDir}/creds`;
      if (!fs.accessSync(credsDir)) {
        fs.mkdirSync(credsDir, true);
      }
      const sessFile = fs.openSync(`${credsDir}/deveco_session.json`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(sessFile.fd, payload.devecoSessionJson);
      } finally {
        fs.closeSync(sessFile);
      }
      sealedCount += 1;
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'write deveco_session.json failed: %{public}s', String(err));
    }
  }
  return sealedCount;
}

function isDynamicUpdateSourceUrl(url: string): boolean {
  const trimmed = (url || '').trim();
  return isUpdateManifestUrl(trimmed) || Boolean(githubProject(trimmed));
}

function extractGithubSlugFromReleaseUrl(url: string): string {
  const trimmed = (url || '').trim();
  const direct = githubProject(trimmed);
  if (direct) return direct.toLowerCase();
  const m = trimmed.match(/^https:\/\/github\.com\/([a-z0-9_-]+)\/([a-z0-9_.-]+)\/releases\/(?:latest\/download|download|tag)\//i);
  if (!m) return '';
  const repo = m[2].replace(/\.git$/i, '');
  return repo && repo !== '.' && repo !== '..' ? `${m[1]}/${repo}`.toLowerCase() : '';
}

function preserveDynamicSyncUrl(
  incomingUrl: string,
  incomingSourceType: string,
  existing: DbStoreAppRow | undefined,
  isOfficialRepo: boolean
): Array<string> {
  const nextUrl = (incomingUrl || '').trim();
  const nextType = incomingSourceType || 'arkdock';
  if (!existing) return [nextUrl, nextType];
  const prevUrl = (existing.downloadUrl || '').trim();
  if (!isDynamicUpdateSourceUrl(prevUrl) || isDynamicUpdateSourceUrl(nextUrl)) {
    return [nextUrl, nextType];
  }
  if (!nextUrl || isHapLink(nextUrl)) {
    const prevSlug = extractGithubSlugFromReleaseUrl(prevUrl);
    const nextSlug = extractGithubSlugFromReleaseUrl(nextUrl);
    if (isOfficialRepo || !nextUrl || (prevSlug.length > 0 && prevSlug === nextSlug)) {
      return [prevUrl, existing.sourceType || nextType];
    }
  }
  return [nextUrl, nextType];
}

export async function persistSyncedPayloadToStorage(
  payload: SyncPayload | null,
  filesDir: string,
  accountName: string,
  certSha256: string,
  realName: boolean,
  shouldSyncCreds: boolean = false
): Promise<number> {
  let sealedCount = 0;
  if (shouldSyncCreds) {
    await HuksVault.ensureUserKey(accountName);
    if (filesDir && payload) {
      sealedCount = await sealSyncedCredentials(filesDir, accountName, payload);
    }
  }
  if (!ArkDockDb.isReady()) {
    return sealedCount;
  }
  if (shouldSyncCreds) {
    await ArkDockDb.setSetting('accountName', accountName || '');
    await ArkDockDb.setSetting('certSha256', certSha256 || '');
    await ArkDockDb.setSetting('realName', realName ? 'true' : 'false');
    if (payload?.keystorePwd) {
      await ArkDockDb.setSetting('syncedKeystorePwd', String(payload.keystorePwd));
    }
    if (payload?.keyAlias) {
      await ArkDockDb.setSetting('syncedKeyAlias', String(payload.keyAlias));
    }
  }
  if (payload?.deviceUdid) {
    await ArkDockDb.setSetting('boundDeviceUdid', String(payload.deviceUdid));
  }
  if (payload?.lanPairKey && payload.lanPairKey.length === 64) {
    await ArkDockDb.setSetting('lanPairKey', payload.lanPairKey);
    AppStorage.setOrCreate('lanPairKey', payload.lanPairKey);
  }
  const canonicalIds = new Map<string, string>();
  if (payload?.repos && payload.repos.length > 0) {
    const now = Date.now();
    const existingRepos = await ArkDockDb.listRepos();
    for (let i = 0; i < payload.repos.length; i++) {
      const sr = payload.repos[i];
      if (!sr || !sr.url) continue;
      const dupByUrl = existingRepos.find((r: DbRepoRow) => r.url === sr.url);
      const rid = dupByUrl ? dupByUrl.id : (sr.id || `sync-${i}`);
      canonicalIds.set(sr.id, rid);
      const count = payload.storeApps?.filter((app: SyncStoreAppItem) => app.repoId === sr.id).length ?? 0;
      await ArkDockDb.upsertRepo({
        id: rid,
        name: sr.name || sr.id || `软件源 ${i + 1}`,
        url: sr.url,
        repoType: sr.repoType || 'arkdock',
        appCount: count || dupByUrl?.appCount || 0,
        enabled: true,
        lastSyncedAt: now
      });
    }
  }
  if (payload?.storeApps && payload.storeApps.length > 0) {
    const now = Date.now();
    const existingRepos = await ArkDockDb.listRepos();
    const officialRepoIds = new Set<string>(
      existingRepos.filter((r: DbRepoRow) => isOfficialBuiltinRepoUrl(r.url)).map((r: DbRepoRow) => r.id)
    );
    const existingApps = await ArkDockDb.listStoreApps();
    const grouped = new Map<string, Array<DbStoreAppRow>>();
    for (let i = 0; i < payload.storeApps.length; i++) {
      const sa = payload.storeApps[i];
      if (!sa) {
        continue;
      }
      const rid = canonicalIds.get(sa.repoId || '') || sa.repoId || 'pc-sync-repo';
      const safeBundle = sa.bundleName || sa.id || `sync.app.${i}`;
      const rowId = sa.id || safeBundle;
      const prev = existingApps.find((a: DbStoreAppRow) =>
        a.repoId === rid && (a.id === rowId || a.bundleName === safeBundle)
      );
      const preserved = preserveDynamicSyncUrl(
        sa.downloadUrl || '',
        sa.sourceType || 'arkdock',
        prev,
        officialRepoIds.has(rid)
      );
      const row: DbStoreAppRow = {
        id: rowId,
        repoId: rid,
        name: sa.name || safeBundle,
        bundleName: safeBundle,
        version: sa.version || 'latest',
        sizeLabel: sa.sizeLabel || '--',
        category: sa.category || '开源',
        description: sa.description || '',
        iconUrl: sa.iconUrl || '',
        highlightsJson: sa.highlights && sa.highlights.length > 0 ? JSON.stringify(sa.highlights) : '',
        screenshotsJson: sa.screenshots && sa.screenshots.length > 0 ? JSON.stringify(sa.screenshots) : '',
        downloadUrl: preserved[0],
        sourceType: preserved[1],
        updatedAt: now
      };
      const list = grouped.get(rid) ?? [];
      list.push(row);
      grouped.set(rid, list);
    }
    const repoIds = Array.from(grouped.keys());
    for (let i = 0; i < repoIds.length; i++) {
      const rid = repoIds[i];
      const rows = grouped.get(rid) ?? [];
      if (rows.length > 0) {
        await ArkDockDb.replaceRepoApps(rid, rows);
      }
    }
  }
  if (payload?.managedApps && payload.managedApps.length > 0) {
    const now = Date.now();
    for (let i = 0; i < payload.managedApps.length; i++) {
      const ma = payload.managedApps[i];
      if (!ma || !ma.bundleName) {
        continue;
      }
      const expireAt = ma.expireAt !== undefined && ma.expireAt > 0
        ? ma.expireAt
        : (ma.daysLeft !== undefined ? now + Math.max(0, Number(ma.daysLeft)) * 86400 * 1000 : now + 365 * 86400 * 1000);
      await ArkDockDb.upsertManagedApp({
        bundleName: ma.bundleName,
        appName: ma.appName || ma.displayName || ma.bundleName,
        version: ma.version || ma.versionName || '未知',
        originalBundleName: ma.originalBundleName || ma.bundleName,
        coexist: Boolean(ma.coexist),
        installedAt: now,
        expireAt,
        renewTrack: ma.renewTrack || 'long_365',
        sourceRepo: '电脑端同步',
        lastStatus: '已同步'
      });
    }
  }
  return sealedCount;
}

export async function addCustomRepoAndFetch(name: string, url: string): Promise<AddRepoResult> {
  const existing = (await ArkDockDb.listRepos()).find((r: DbRepoRow) => r.url === url);
  if (existing) return { ok: false, appCount: existing.appCount, error: '该软件源已添加' };
  const repoId = `custom-${Date.now()}`;
  const repoRow: DbRepoRow = {
    id: repoId,
    name: name.trim() || '自定义源',
    url,
    repoType: url.includes('github.com') ? 'github' : 'arkdock',
    appCount: 0,
    enabled: true,
    lastSyncedAt: Date.now()
  };
  const fetched = await SourceUpdater.fetchRepo(repoRow, false);
  repoRow.name = fetched.repoName || repoRow.name;
  repoRow.appCount = fetched.apps.length;
  await ArkDockDb.upsertRepo(repoRow);
  if (fetched.ok && fetched.apps.length > 0 && !await ArkDockDb.replaceRepoApps(repoId, fetched.apps, repoRow)) {
    return { ok: false, appCount: 0, error: '目录未能保存，请刷新重试' };
  }
  return {
    ok: fetched.ok,
    appCount: fetched.apps.length,
    error: fetched.error || ''
  };
}
