import { StoreApp } from '../model/UiModels';
import { CoreBridge } from '../native/CoreBridge';
import { ArkDockDb, DbRepoRow, DbStoreAppRow } from '../storage/ArkDockDb';
import { compareVersions, normalizeVersionStr } from '../utils/VersionUtil';
import { isOfficialBuiltinRepoUrl, RepoFetchResult, SourceUpdater } from './SourceUpdater';
import { fetchStableRelease, githubProject, isHapLink, isVersion, StoreRelease, trustedStoreUrl,
  unavailable } from './StoreRelease';
import { fetchUpdateManifest, isUpdateManifestUrl } from './UpdateManifest';

const SETTING_OFFICIAL_CATALOG_UPDATED_AT = 'official_source_updated_at';

export interface CheckSummary {
  apps: Array<StoreApp>;
  message: string;
}

export interface RepoCatalogRefreshResult {
  ok: boolean;
  updatedCount: number;
  totalCount: number;
  failedCount: number;
  message: string;
}

export type StoreProgress = (message: string) => void;

export class StoreFetchSession {
  private feeds: Map<string, Promise<RepoFetchResult>> = new Map<string, Promise<RepoFetchResult>>();
  private releases: Map<string, Promise<StoreRelease>> = new Map<string, Promise<StoreRelease>>();

  fetchFeed(repo: DbRepoRow, allowBundledFallback: boolean = false): Promise<RepoFetchResult> {
    const key = `${repo.id}#${allowBundledFallback ? 'fb' : 'strict'}`;
    const previous = this.feeds.get(key);
    if (previous) return previous;
    const request = SourceUpdater.fetchRepo(repo, allowBundledFallback);
    this.feeds.set(key, request);
    return request;
  }

  fetchRelease(project: string, allowPrerelease: boolean = false): Promise<StoreRelease> {
    const key = `gh:${project}#${allowPrerelease ? 'pre' : 'stable'}`;
    const previous = this.releases.get(key);
    if (previous) return previous;
    const request = fetchStableRelease(project, allowPrerelease);
    this.releases.set(key, request);
    return request;
  }

  fetchManifest(url: string, allowPrerelease: boolean = false): Promise<StoreRelease> {
    const key = `manifest:${url}#${allowPrerelease ? 'pre' : 'stable'}`;
    const previous = this.releases.get(key);
    if (previous) return previous;
    const request = fetchUpdateManifest(url, allowPrerelease);
    this.releases.set(key, request);
    return request;
  }

  // 检查应用更新仅依据本地已落盘的软件源条目核对上游版本，不再顺带拉取远程软件源 JSON
  async resolve(app: StoreApp, repo?: DbRepoRow): Promise<StoreRelease> {
    if (!isVersion(app.installedVersion || '', false)) return unavailable('已装版本未知，请重新扫描');
    if (!repo || !repo.enabled) return unavailable('请先在软件源配置中启用或更新软件源');
    if (!isOfficialBuiltinRepoUrl(repo.url) && repo.repoType !== 'local_json' && !trustedStoreUrl(repo.url)) {
      return unavailable('请使用 HTTPS 软件源');
    }
    const dlUrl = (app.downloadUrl || '').trim();
    const catalogVer = normalizeVersionStr(app.version || '');
    const allowPre = CoreBridge.isPrereleaseVersion(app.installedVersion || '') ||
      CoreBridge.isPrereleaseVersion(catalogVer);
    if (isUpdateManifestUrl(dlUrl)) {
      return this.fetchManifest(dlUrl, allowPre);
    }
    const project = githubProject(dlUrl);
    if (project) {
      return this.fetchRelease(project, allowPre);
    }
    if (repo.repoType === 'local_json' || (isOfficialBuiltinRepoUrl(repo.url) && !repo.url.startsWith('https://'))) {
      return unavailable('固定版本，请重新导入软件源');
    }
    if (dlUrl.startsWith('file://')) return unavailable('仅电脑端分发');
    if (!isHapLink(dlUrl) || !trustedStoreUrl(dlUrl)) return unavailable('无可核对的 HAP');
    if (!isVersion(catalogVer, !allowPre)) return unavailable('未提供稳定版本号');
    return { ok: true, version: catalogVer, downloadUrl: dlUrl, sizeLabel: app.sizeLabel, error: '' };
  }
}

// Keep the latest successful per-app metadata when a provider is temporarily unavailable.
function preserveMetadata(row: DbStoreAppRow, old: DbStoreAppRow): void {
  row.version = old.version;
  row.sizeLabel = old.sizeLabel;
}

// The desktop used to omit the local:// repo row but send pc-repo-N applications.
// Only identify an orphan as an official entry if package, id AND project agree.
function matchesBuiltin(row: DbStoreAppRow, old: DbStoreAppRow): boolean {
  if (row.bundleName !== old.bundleName || row.id !== old.id) return false;
  const project = githubProject(row.downloadUrl);
  if (!project) return false;
  const prefix = `https://github.com/${project}/releases/download/`;
  return githubProject(old.downloadUrl) === project ||
    (old.sourceType === 'GitHub Release' && old.downloadUrl.startsWith(prefix));
}

function isDynamicSourceUrl(url: string): boolean {
  const trimmed = (url || '').trim();
  return isUpdateManifestUrl(trimmed) || Boolean(githubProject(trimmed));
}

export async function seedStoreCatalog(): Promise<void> {
  const repos = await ArkDockDb.listRepos();
  const local = repos.find((r: DbRepoRow) => isOfficialBuiltinRepoUrl(r.url) && r.enabled);
  if (!local) return;
  const apps = await ArkDockDb.listStoreApps();
  const existingBuiltin = apps.filter((a: DbStoreAppRow) => a.repoId === local.id);
  const bundled = await SourceUpdater.fetchBundledOfficialRepo(local);
  if (!bundled.ok) return;
  const bundledUpdatedAt = bundled.catalogUpdatedAt ?? 0;
  const syncedUpdatedAt = Number(await ArkDockDb.getSetting(SETTING_OFFICIAL_CATALOG_UPDATED_AT, '0')) || 0;
  if (existingBuiltin.length > 0 && syncedUpdatedAt > 0 && syncedUpdatedAt >= bundledUpdatedAt) {
    // 若旧版桌面同步曾把官方源条目的动态更新源覆盖成固定版本 .hap 直链，仅原地修复这些 URL，不回退较新目录
    let repairedCount = 0;
    const repairedRows: Array<DbStoreAppRow> = existingBuiltin.map((cur: DbStoreAppRow): DbStoreAppRow => {
      if (isDynamicSourceUrl(cur.downloadUrl)) {
        return cur;
      }
      const ref = bundled.apps.find((b: DbStoreAppRow) => b.id === cur.id && b.bundleName === cur.bundleName);
      if (ref && isDynamicSourceUrl(ref.downloadUrl)) {
        repairedCount++;
        return {
          id: cur.id,
          repoId: cur.repoId,
          name: cur.name,
          bundleName: cur.bundleName,
          version: cur.version,
          sizeLabel: cur.sizeLabel,
          category: cur.category,
          description: cur.description,
          iconUrl: cur.iconUrl,
          highlightsJson: cur.highlightsJson,
          screenshotsJson: cur.screenshotsJson,
          downloadUrl: ref.downloadUrl,
          sourceType: ref.sourceType,
          updatedAt: cur.updatedAt
        };
      }
      return cur;
    });
    if (repairedCount > 0) {
      await ArkDockDb.replaceRepoApps(local.id, repairedRows, local);
    }
    return;
  }
  const sameCatalog = existingBuiltin.length === bundled.apps.length &&
    bundled.apps.every((row: DbStoreAppRow, idx: number) =>
      existingBuiltin[idx] && existingBuiltin[idx].id === row.id &&
      existingBuiltin[idx].bundleName === row.bundleName &&
      (existingBuiltin[idx].downloadUrl || '') === (row.downloadUrl || '') &&
      (existingBuiltin[idx].iconUrl || '') === (row.iconUrl || '') &&
      (existingBuiltin[idx].highlightsJson || '') === (row.highlightsJson || '') &&
      (existingBuiltin[idx].screenshotsJson || '') === (row.screenshotsJson || ''));
  if (sameCatalog) {
    if (bundledUpdatedAt > 0 && syncedUpdatedAt === 0) {
      await ArkDockDb.setSetting(SETTING_OFFICIAL_CATALOG_UPDATED_AT, String(bundledUpdatedAt));
    }
    return;
  }
  const migrated: Array<DbStoreAppRow> = [];
  for (let i = 0; i < bundled.apps.length; i++) {
    const row = bundled.apps[i];
    const cachedSelf = existingBuiltin.find((a: DbStoreAppRow) => a.id === row.id && a.bundleName === row.bundleName);
    if (cachedSelf) {
      if (compareVersions(cachedSelf.version, row.version) > 0) {
        preserveMetadata(row, cachedSelf);
      }
      continue;
    }
    const old = apps.find((a: DbStoreAppRow) => !repos.some((r: DbRepoRow) => r.id === a.repoId) &&
      matchesBuiltin(row, a));
    if (old) {
      if (compareVersions(old.version, row.version) > 0) {
        preserveMetadata(row, old);
      }
      migrated.push(old);
    }
  }
  if (await ArkDockDb.replaceRepoApps(local.id, bundled.apps, local, bundled.repoName, migrated) && bundledUpdatedAt > 0) {
    await ArkDockDb.setSetting(SETTING_OFFICIAL_CATALOG_UPDATED_AT, String(bundledUpdatedAt));
  }
}

function mergeCachedBuiltinVersions(rows: Array<DbStoreAppRow>, cache: Array<DbStoreAppRow>): void {
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    const old = cache.find((a: DbStoreAppRow) => row.bundleName === a.bundleName && a.repoId === row.repoId);
    if (old && compareVersions(old.version, row.version) > 0) {
      preserveMetadata(row, old);
    }
  }
}

export async function refreshStoreCatalogDetailed(
  progress: StoreProgress,
  session?: StoreFetchSession,
  targetRepoId?: string
): Promise<RepoCatalogRefreshResult> {
  const activeSession = session ?? new StoreFetchSession();
  const targetId = (targetRepoId || '').trim();
  const allEnabled = (await ArkDockDb.listRepos()).filter((r: DbRepoRow) => r.enabled);
  const repos = targetId.length > 0
    ? allEnabled.filter((r: DbRepoRow) => r.id === targetId)
    : allEnabled;
  const cached = await ArkDockDb.listStoreApps();
  if (!repos.length) {
    return {
      ok: false,
      updatedCount: 0,
      totalCount: 0,
      failedCount: 0,
      message: targetId.length > 0 ? '未找到指定的软件源' : '没有启用的软件源'
    };
  }
  const syncedOfficialTs = Number(await ArkDockDb.getSetting(SETTING_OFFICIAL_CATALOG_UPDATED_AT, '0')) || 0;
  let success = 0;
  let keptNewer = 0;
  let failedCount = 0;
  let failedName = '';
  let failedReason = '';
  for (let i = 0; i < repos.length; i++) {
    const repo = repos[i];
    progress(repos.length > 1 ? `更新软件源 · ${i + 1}/${repos.length}` : `正在更新 ${repo.name}…`);
    const existingForRepo = cached.filter((a: DbStoreAppRow) => a.repoId === repo.id);
    try {
      const fetched = await activeSession.fetchFeed(repo, false);
      if (!fetched.ok || fetched.apps.length === 0) {
        if (isOfficialBuiltinRepoUrl(repo.url) && existingForRepo.length === 0) {
          const bundled = await SourceUpdater.fetchBundledOfficialRepo(repo);
          if (bundled.ok && bundled.apps.length > 0) {
            await ArkDockDb.replaceRepoApps(repo.id, bundled.apps, repo, bundled.repoName);
          }
        }
        failedCount++;
        if (!failedName) {
          failedName = repo.name;
          failedReason = fetched.error || '返回空应用列表';
        }
        continue;
      }
      if (isOfficialBuiltinRepoUrl(repo.url)) {
        const remoteTs = fetched.catalogUpdatedAt ?? 0;
        if (existingForRepo.length > 0 && remoteTs > 0 && syncedOfficialTs > remoteTs) {
          keptNewer++;
          success++;
          continue;
        }
        mergeCachedBuiltinVersions(fetched.apps, cached);
      }
      if (await ArkDockDb.replaceRepoApps(repo.id, fetched.apps, repo, fetched.repoName)) {
        if (isOfficialBuiltinRepoUrl(repo.url)) {
          const stamp = (fetched.catalogUpdatedAt ?? 0) > 0
            ? (fetched.catalogUpdatedAt ?? 0)
            : (fetched.fromRemote ? Math.floor(Date.now() / 1000) : 0);
          if (stamp > 0) {
            await ArkDockDb.setSetting(SETTING_OFFICIAL_CATALOG_UPDATED_AT, String(stamp));
          }
        }
        success++;
      } else {
        failedCount++;
        if (!failedName) {
          failedName = repo.name;
          failedReason = '写入本地目录失败';
        }
      }
    } catch (e) {
      failedCount++;
      if (!failedName) {
        failedName = repo.name;
        failedReason = String(e);
      }
    }
  }
  let message = '';
  if (success === 0) {
    message = `更新失败，已保留历史内容 · ${failedName}${failedReason ? `（${failedReason}）` : ''}`;
  } else if (failedCount > 0) {
    message = `已更新 ${success}/${repos.length} 个源 · ${failedName} 更新失败，已保留历史内容`;
  } else if (keptNewer > 0 && keptNewer === success) {
    message = repos.length === 1 ? `${repos[0].name} 本地目录已是最新` : '当前本地软件源目录已是最新';
  } else {
    message = repos.length === 1 ? `已更新 ${repos[0].name}` : `已更新 ${success} 个软件源`;
  }
  return {
    ok: failedCount === 0 && success > 0,
    updatedCount: success,
    totalCount: repos.length,
    failedCount,
    message
  };
}

export async function refreshStoreCatalog(
  progress: StoreProgress,
  session?: StoreFetchSession,
  targetRepoId?: string
): Promise<string> {
  const res = await refreshStoreCatalogDetailed(progress, session, targetRepoId);
  return res.message;
}

export async function checkStoreUpdates(apps: Array<StoreApp>, progress: StoreProgress,
  session?: StoreFetchSession): Promise<CheckSummary> {
  const installed = apps.filter((a: StoreApp) => Boolean(a.installedVersion));
  if (!installed.length) return { apps, message: '没有已匹配的安装记录，请先扫描本机应用' };
  const repos = await ArkDockDb.listRepos();
  const feeds = session ?? new StoreFetchSession();
  const results = new Map<StoreApp, StoreRelease>();
  let done = 0;
  let updates = 0;
  let unavailableCount = 0;
  progress(`检查更新 · 0/${installed.length}`);
  for (let i = 0; i < installed.length; i += 3) {
    await Promise.all(installed.slice(i, i + 3).map(async (app: StoreApp): Promise<void> => {
      try {
        const result = await feeds.resolve(app, repos.find((r: DbRepoRow) => r.id === app.repoId));
        results.set(app, result);
      } catch {
        results.set(app, unavailable('检查失败，请稍后重试'));
      }
      done++;
      progress(`检查更新 · ${done}/${installed.length}`);
    }));
  }
  // Caller passes a private snapshot. Publish it once, never partially mutate the UI.
  for (let i = 0; i < installed.length; i++) {
    const app = installed[i];
    const rel = results.get(app);
    app.hasUpdate = false;
    app.checkedUrl = '';
    app.checkedVersion = '';
    if (!rel || !rel.ok) {
      unavailableCount++;
      app.checkNote = rel?.error || '检查失败';
      continue;
    }
    const order = CoreBridge.compareVersions(rel.version, app.installedVersion || '');
    if (order > 0) {
      app.checkNote = `可更新至 v${rel.version}`;
      updates++;
      app.hasUpdate = true;
      app.checkedVersion = rel.version;
      app.checkedUrl = rel.downloadUrl;
    } else if (rel.upstreamVersionNoHap &&
      CoreBridge.compareVersions(rel.upstreamVersionNoHap, app.installedVersion || '') > 0) {
      app.checkNote = `已是最新鸿蒙包 · 上游已发 v${rel.upstreamVersionNoHap}（暂无 .hap）`;
    } else {
      app.checkNote = order === 0 ? '已是最新' : '本机版本较新';
    }
  }
  const compared = installed.length - unavailableCount;
  let message = compared > 0 ? `${updates > 0 ? `${updates} 个可更新` : '未发现更新'}（已查 ${compared} 个）` : '';
  if (unavailableCount > 0) message += `${message ? ' · ' : ''}${unavailableCount} 个未核对`;
  return { apps, message };
}
