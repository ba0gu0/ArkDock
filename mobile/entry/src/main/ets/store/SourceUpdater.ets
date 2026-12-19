import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fetchStableRelease, githubProject } from './StoreRelease';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { DbRepoRow, DbStoreAppRow } from '../storage/ArkDockDb';

interface RawSourceApp {
  id?: string;
  name?: string;
  bundleName?: string;
  bundle_name?: string;
  originalBundleName?: string;
  version?: string;
  versionName?: string;
  size?: string | number;
  sizeLabel?: string;
  sizeBytes?: number;
  category?: string;
  categories?: Array<string>;
  tags?: Array<string>;
  group?: string;
  type?: string;
  description?: string;
  summary?: string;
  downloadUrl?: string;
  download_url?: string;
  sourceUrl?: string;
  hapUrl?: string;
  sourceType?: string;
  githubRepo?: string;
  hapAssetPattern?: string;
}

interface RawSourceJson {
  schemaVersion?: number;
  name?: string;
  repoName?: string;
  categories?: Array<string>;
  apps?: Array<RawSourceApp>;
}

export interface RepoFetchResult {
  ok: boolean;
  repoName: string;
  apps: Array<DbStoreAppRow>;
  error: string;
}

export interface HapDownloadResult {
  ok: boolean;
  localPath: string;
  bytes: number;
  error: string;
}

export interface GitHubHapResolveResult {
  ok: boolean;
  downloadUrl: string;
  version: string;
  error: string;
}

function formatSizeMb(bytes: number): string {
  if (bytes <= 0) {
    return '--';
  }
  const mb = bytes / (1024 * 1024);
  return `${mb.toFixed(1)} MB`;
}

function extractRawCategory(item: RawSourceApp): string {
  const direct = (item.category ?? item.group ?? item.type ?? '').trim();
  if (direct.length > 0) {
    return direct;
  }
  if (item.categories && item.categories.length > 0) {
    for (let i = 0; i < item.categories.length; i++) {
      const c = (item.categories[i] ?? '').trim();
      if (c.length > 0) {
        return c;
      }
    }
  }
  if (item.tags && item.tags.length > 0) {
    for (let i = 0; i < item.tags.length; i++) {
      const tag = (item.tags[i] ?? '').trim();
      if (tag.length > 0) {
        return tag;
      }
    }
  }
  return '未分类';
}

/**
 * L1–L4 手机端软件源更新器：
 * - L1: ArkDock JSON 商店源（直连解析）
 * - L2: GitHub Release API（自动筛选 .hap 资产）
 * - L3: 直链 .hap URL
 */
export class SourceUpdater {
  static async fetchRepo(repo: DbRepoRow): Promise<RepoFetchResult> {
    const url = repo.url.trim();
    if (!url) {
      return { ok: false, repoName: repo.name, apps: [], error: '软件源 URL 为空' };
    }
    if (url === 'local://repo/default-source.json') {
      try {
        const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
        if (!ctx) throw new Error('context');
        const data = await ctx.resourceManager.getRawFileContent('default-source.json');
        return SourceUpdater.parseArkDockJsonText(repo.id, util.TextDecoder.create('utf-8').decodeToString(data), repo.name);
      } catch {
        return { ok: false, repoName: repo.name, apps: [], error: '无法读取内置软件源' };
      }
    }
    if (url.startsWith('file://') && repo.repoType === 'local_json') {
      return SourceUpdater.parseLocalJsonFile(repo.id, url.slice('file://'.length), repo.name);
    }
    const project = githubProject(url);
    if (project) {
      const release = await fetchStableRelease(project);
      if (!release.ok) return { ok: false, repoName: repo.name, apps: [], error: release.error };
      const name = project.split('/')[1];
      const row: DbStoreAppRow = {
        id: `${repo.id}-${name}`, repoId: repo.id, name, bundleName: `github.${project.replace('/', '.').toLowerCase()}`,
        version: release.version, sizeLabel: release.sizeLabel, category: 'GitHub', description: project,
        downloadUrl: release.downloadUrl, sourceType: 'github_release', updatedAt: Date.now()
      };
      return { ok: true, repoName: repo.name || name, apps: [row], error: '' };
    }
    if (!/^https?:\/\//i.test(url)) {
      return { ok: false, repoName: repo.name, apps: [], error: '软件源地址不受支持' };
    }
    return await SourceUpdater.fetchArkDockJson(repo.id, url, repo.name);
  }

  static parseLocalJsonFile(repoId: string, filePath: string, fallbackName: string): RepoFetchResult {
    try {
      if (!filePath || !fs.accessSync(filePath)) {
        return { ok: false, repoName: fallbackName, apps: [], error: '本地 JSON 软件源文件不存在' };
      }
      const text = fs.readTextSync(filePath);
      return SourceUpdater.parseArkDockJsonText(repoId, text, fallbackName);
    } catch (e) {
      return { ok: false, repoName: fallbackName, apps: [], error: String(e) };
    }
  }

  private static parseArkDockJsonText(repoId: string, text: string, fallbackName: string): RepoFetchResult {
    try {
      const raw = JSON.parse(text || '{}') as RawSourceJson;
      const now = Date.now();
      if (!raw || !Array.isArray(raw.apps) || (raw.schemaVersion !== undefined &&
        raw.schemaVersion !== 1 && raw.schemaVersion !== 2)) throw new Error('软件源格式不正确');
      const rawApps = raw.apps;
      if (rawApps.length === 0 && (!raw.schemaVersion || !(raw.repoName || raw.name))) {
        throw new Error('空目录缺少软件源标识');
      }
      const seen = new Set<string>();
      const apps: Array<DbStoreAppRow> = [];
      for (let i = 0; i < rawApps.length; i++) {
        const item = rawApps[i];
        const bn = item.originalBundleName ?? item.bundleName ?? item.bundle_name ?? '';
        if (typeof bn !== 'string' || !bn.trim() || (item.name !== undefined && typeof item.name !== 'string')) {
          throw new Error('无法识别应用包名或名称');
        }
        const id = (item.id || bn).trim();
        if (!id || seen.has(id)) throw new Error('应用标识为空或重复');
        seen.add(id);
        const resolvedDl = (item.downloadUrl || item.download_url || item.hapUrl || item.sourceUrl || '').trim();
        const version = (item.versionName || item.version || 'latest').trim();
        const size = typeof item.size === 'number' ? formatSizeMb(item.size) : item.size;
        const computedSize = item.sizeLabel ?? size ?? (item.sizeBytes ? formatSizeMb(item.sizeBytes) : '--');
        if (typeof computedSize !== 'string' || typeof (item.summary ?? item.description ?? '') !== 'string' ||
          typeof (item.sourceType ?? '') !== 'string' || !version) throw new Error('软件源字段类型不正确');
        apps.push({
          id,
          repoId,
          name: item.name ?? bn,
          bundleName: bn.trim(),
          version,
          sizeLabel: computedSize,
          category: extractRawCategory(item),
          description: item.summary ?? item.description ?? '',
          downloadUrl: resolvedDl,
          sourceType: item.sourceType ?? (resolvedDl.includes('github.com') ? 'github_release' : 'arkdock'),
          updatedAt: now
        });
      }
      return {
        ok: true,
        repoName: raw.repoName ?? raw.name ?? fallbackName,
        apps,
        error: ''
      };
    } catch (e) {
      return { ok: false, repoName: fallbackName, apps: [], error: String(e) };
    }
  }

  private static async fetchArkDockJson(repoId: string, url: string, fallbackName: string): Promise<RepoFetchResult> {
    const client = http.createHttp();
    try {
      const resp = await client.request(url, {
        method: http.RequestMethod.GET,
        usingCache: false,
        header: { 'Cache-Control': 'no-cache', 'Accept': 'application/json' },
        connectTimeout: 8000,
        readTimeout: 10000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        return { ok: false, repoName: fallbackName, apps: [], error: `HTTP ${resp.responseCode}` };
      }
      return SourceUpdater.parseArkDockJsonText(repoId, String(resp.result ?? '{}'), fallbackName);
    } catch (e) {
      return { ok: false, repoName: fallbackName, apps: [], error: String(e) };
    } finally {
      client.destroy();
    }
  }

  static async resolveGitHubHapUrl(githubUrl: string): Promise<GitHubHapResolveResult> {
    const result = await fetchStableRelease(githubProject(githubUrl));
    return { ok: result.ok, version: result.version, downloadUrl: result.downloadUrl, error: result.error };
  }

  static async downloadHap(downloadUrl: string, destPath: string): Promise<HapDownloadResult> {
    if (!downloadUrl || (!downloadUrl.startsWith('http://') && !downloadUrl.startsWith('https://'))) {
      return { ok: false, localPath: '', bytes: 0, error: '无效的 HAP 下载链接' };
    }
    const client = http.createHttp();
    const tmpPath = `${destPath}.part`;
    let totalBytes = 0;
    let file: fs.File | null = null;
    try {
      file = fs.openSync(tmpPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      client.on('dataReceive', (chunk: ArrayBuffer) => {
        if (file && chunk.byteLength > 0) {
          fs.writeSync(file.fd, chunk);
          totalBytes += chunk.byteLength;
        }
      });
      const responseCode = await client.requestInStream(downloadUrl, {
        method: http.RequestMethod.GET,
        connectTimeout: 20000,
        readTimeout: 300000,
        header: {
          'User-Agent': 'ArkDock-Mobile/2.0'
        }
      });
      fs.closeSync(file);
      file = null;
      if (responseCode < 200 || responseCode >= 300 || totalBytes < 4) {
        try { fs.unlinkSync(tmpPath); } catch {}
        return { ok: false, localPath: '', bytes: 0, error: `下载失败 HTTP ${responseCode} (${totalBytes} B)` };
      }
      const checkFile = fs.openSync(tmpPath, fs.OpenMode.READ_ONLY);
      const magic = new ArrayBuffer(4);
      try {
        fs.readSync(checkFile.fd, magic, { offset: 0, length: 4 });
      } finally {
        fs.closeSync(checkFile);
      }
      const head = new Uint8Array(magic);
      if (head[0] !== 0x50 || head[1] !== 0x4B || head[2] !== 0x03 || head[3] !== 0x04) {
        try { fs.unlinkSync(tmpPath); } catch {}
        return { ok: false, localPath: '', bytes: 0, error: '下载内容非有效 .hap 安装包（可能命中了网页或直链已失效）' };
      }
      try {
        if (fs.accessSync(destPath)) {
          fs.unlinkSync(destPath);
        }
      } catch {}
      fs.renameSync(tmpPath, destPath);
      return { ok: true, localPath: destPath, bytes: totalBytes, error: '' };
    } catch (e) {
      if (file) {
        try { fs.closeSync(file); } catch {}
      }
      try { fs.unlinkSync(tmpPath); } catch {}
      return { ok: false, localPath: '', bytes: 0, error: String(e) };
    } finally {
      client.off('dataReceive');
      client.destroy();
    }
  }
}
