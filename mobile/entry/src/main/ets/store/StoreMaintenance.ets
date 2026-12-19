import { StoreApp } from '../model/UiModels';
import { ArkDockDb, DbRepoRow, DbStoreAppRow } from '../storage/ArkDockDb';
import { compareVersions, normalizeVersionStr } from '../utils/VersionUtil';
import { RepoFetchResult, SourceUpdater } from './SourceUpdater';
import { fetchStableRelease, githubProject, isHapLink, isVersion, StoreRelease, trustedStoreUrl,
  unavailable } from './StoreRelease';

const BUILTIN = 'local://repo/default-source.json';

export interface CheckSummary {
  apps: Array<StoreApp>;
  message: string;
}

export type StoreProgress = (message: string) => void;

// Keep the latest successful per-app metadata when a provider is temporarily unavailable.
function preserveMetadata(row: DbStoreAppRow, old: DbStoreAppRow): void {
  row.version = old.version;
  row.sizeLabel = old.sizeLabel;
  row.updatedAt = old.updatedAt;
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

export async function seedStoreCatalog(): Promise<void> {
  const repos = await ArkDockDb.listRepos();
  const local = repos.find((r: DbRepoRow) => r.url === BUILTIN && r.enabled);
  if (!local) return;
  const apps = await ArkDockDb.listStoreApps();
  if (apps.some((a: DbStoreAppRow) => a.repoId === local.id)) return;
  const bundled = await SourceUpdater.fetchRepo(local);
  if (!bundled.ok) return;
  const migrated: Array<DbStoreAppRow> = [];
  for (let i = 0; i < bundled.apps.length; i++) {
    const row = bundled.apps[i];
    const old = apps.find((a: DbStoreAppRow) => !repos.some((r: DbRepoRow) => r.id === a.repoId) &&
      matchesBuiltin(row, a));
    if (old) {
      preserveMetadata(row, old);
      migrated.push(old);
    }
  }
  await ArkDockDb.replaceRepoApps(local.id, bundled.apps, local, bundled.repoName, migrated);
}

async function refreshBuiltin(rows: Array<DbStoreAppRow>, cache: Array<DbStoreAppRow>,
  progress: StoreProgress): Promise<number> {
  let misses = 0;
  let done = 0;
  for (let offset = 0; offset < rows.length; offset += 3) {
    const batch = rows.slice(offset, offset + 3);
    await Promise.all(batch.map(async (row: DbStoreAppRow): Promise<void> => {
      const old = cache.find((a: DbStoreAppRow) => row.bundleName === a.bundleName && a.repoId === row.repoId);
      const rel = await fetchStableRelease(githubProject(row.downloadUrl));
      if (rel.ok) {
        row.version = rel.version;
        row.sizeLabel = rel.sizeLabel;
      } else {
        if (old) preserveMetadata(row, old);
        misses++;
      }
      done++;
      progress(`刷新内置源 · ${done}/${rows.length}`);
    }));
  }
  return misses;
}

export async function refreshStoreCatalog(progress: StoreProgress): Promise<string> {
  const repos = (await ArkDockDb.listRepos()).filter((r: DbRepoRow) => r.enabled);
  const cached = await ArkDockDb.listStoreApps();
  if (!repos.length) return '没有启用的软件源';
  let success = 0;
  let partial = 0;
  let failed = '';
  for (let i = 0; i < repos.length; i++) {
    const repo = repos[i];
    progress(`刷新软件源 · ${i + 1}/${repos.length}`);
    try {
      const fetched = await SourceUpdater.fetchRepo(repo);
      if (!fetched.ok) {
        if (!failed) failed = repo.name;
        continue;
      }
      if (repo.url === BUILTIN) {
        const missing = await refreshBuiltin(fetched.apps, cached, progress);
        if (missing === fetched.apps.length) {
          if (!failed) failed = '内置源';
          continue;
        }
        partial += missing;
      }
      if (await ArkDockDb.replaceRepoApps(repo.id, fetched.apps, repo, fetched.repoName)) {
        success++;
      } else if (!failed) failed = repo.name;
    } catch {
      if (!failed) failed = repo.name;
    }
  }
  const issues = partial ? ` · ${partial} 个版本未获取` : '';
  if (!success) return `刷新失败，已保留原目录 · ${failed}`;
  if (failed) return `已刷新 ${success}/${repos.length} 个源 · ${failed} 刷新失败，保留原目录${issues}`;
  return `已刷新 ${success} 个软件源${issues}`;
}

class CheckFeeds {
  private feeds: Map<string, Promise<RepoFetchResult>> = new Map<string, Promise<RepoFetchResult>>();
  private releases: Map<string, Promise<StoreRelease>> = new Map<string, Promise<StoreRelease>>();

  private fetchOnce(repo: DbRepoRow): Promise<RepoFetchResult> {
    const previous = this.feeds.get(repo.id);
    if (previous) return previous;
    const request = SourceUpdater.fetchRepo(repo);
    this.feeds.set(repo.id, request);
    return request;
  }

  async resolve(app: StoreApp, repo?: DbRepoRow): Promise<StoreRelease> {
    if (!isVersion(app.installedVersion || '', false)) return unavailable('已装版本未知，请重新扫描');
    if (!repo || !repo.enabled) return unavailable('请从电脑重新同步软件源');
    if (repo.url !== BUILTIN && repo.repoType !== 'local_json' && !trustedStoreUrl(repo.url)) {
      return unavailable('请使用 HTTPS 软件源');
    }
    const feed = await this.fetchOnce(repo);
    if (!feed.ok) return unavailable('软件源读取失败');
    const matches = feed.apps.filter((a: DbStoreAppRow) => a.bundleName === app.bundleName);
    if (matches.length !== 1) return unavailable('源内条目已变更，请刷新');
    const row = matches[0];
    const project = githubProject(row.downloadUrl);
    if (project) {
      const previous = this.releases.get(project);
      if (previous) return previous;
      const request = fetchStableRelease(project);
      this.releases.set(project, request);
      return request;
    }
    if (repo.repoType === 'local_json' || repo.url === BUILTIN) return unavailable('固定版本，请重新导入软件源');
    if (row.downloadUrl.startsWith('file://')) return unavailable('仅电脑端分发');
    if (!isHapLink(row.downloadUrl) || !trustedStoreUrl(row.downloadUrl)) return unavailable('无可核对的 HAP');
    if (!isVersion(row.version, true)) return unavailable('未提供稳定版本号');
    // Compare exactly the version and URL from this fresh feed. Never unpin its release link.
    return { ok: true, version: normalizeVersionStr(row.version), downloadUrl: row.downloadUrl,
      sizeLabel: row.sizeLabel, error: '' };
  }
}

export async function checkStoreUpdates(apps: Array<StoreApp>, progress: StoreProgress): Promise<CheckSummary> {
  const installed = apps.filter((a: StoreApp) => Boolean(a.installedVersion));
  if (!installed.length) return { apps, message: '没有已匹配的安装记录，请先扫描本机应用' };
  const repos = await ArkDockDb.listRepos();
  const feeds = new CheckFeeds();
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
    const order = compareVersions(rel.version, app.installedVersion || '');
    app.checkNote = order > 0 ? `可更新至 v${rel.version}` : (order === 0 ? '已是最新' : '本机版本较新');
    if (order > 0) {
      updates++;
      app.hasUpdate = true;
      app.checkedVersion = rel.version;
      app.checkedUrl = rel.downloadUrl;
    }
  }
  const compared = installed.length - unavailableCount;
  let message = compared > 0 ? `${updates > 0 ? `${updates} 个可更新` : '未发现更新'}（已查 ${compared} 个）` : '';
  if (unavailableCount > 0) message += `${message ? ' · ' : ''}${unavailableCount} 个未核对`;
  return { apps, message };
}
