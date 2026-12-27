import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fetchStableRelease, githubProject } from './StoreRelease';
import { fetchUpdateManifest, isUpdateManifestUrl } from './UpdateManifest';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { DbRepoRow, DbStoreAppRow } from '../storage/ArkDockDb';

export const LEGACY_BUILTIN_REPO_URL = 'local://repo/default-source.json';
export const OFFICIAL_REMOTE_REPO_URL =
  'https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json';

export function isOfficialBuiltinRepoUrl(url: string): boolean {
  const trimmed = (url || '').trim();
  return trimmed === OFFICIAL_REMOTE_REPO_URL || trimmed === LEGACY_BUILTIN_REPO_URL;
}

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
  iconUrl?: string;
  icon?: string;
  highlights?: Array<string>;
  screenshots?: Array<string>;
  downloadUrl?: string;
  download_url?: string;
  updateUrl?: string;
  updateJsonUrl?: string;
  updateManifestUrl?: string;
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
  updatedAt?: number;
  categories?: Array<string>;
  apps?: Array<RawSourceApp>;
}

export interface RepoFetchResult {
  ok: boolean;
  repoName: string;
  apps: Array<DbStoreAppRow>;
  error: string;
  catalogUpdatedAt?: number;
  fromRemote?: boolean;
}

export interface HapDownloadResult {
  ok: boolean;
  localPath: string;
  bytes: number;
  error: string;
}

export interface HapDownloadProgress {
  receivedBytes: number;
  totalBytes: number;
  percent: number;
  speedBytesPerSec: number;
}

export function formatDownloadSpeed(bytesPerSec: number): string {
  if (bytesPerSec <= 0) return '0 KB/s';
  if (bytesPerSec < 1024) return `${Math.round(bytesPerSec)} B/s`;
  if (bytesPerSec < 1024 * 1024) return `${Math.round(bytesPerSec / 1024)} KB/s`;
  return `${(bytesPerSec / (1024 * 1024)).toFixed(1)} MB/s`;
}

export function formatDownloadSize(receivedBytes: number, totalBytes: number): string {
  const recvMb = (receivedBytes / (1024 * 1024)).toFixed(1);
  if (totalBytes > 0) {
    return `${recvMb} / ${(totalBytes / (1024 * 1024)).toFixed(1)} MB`;
  }
  return `${recvMb} MB`;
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
  static async fetchBundledOfficialRepo(repo: DbRepoRow): Promise<RepoFetchResult> {
    try {
      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      if (!ctx) throw new Error('context');
      const data = await ctx.resourceManager.getRawFileContent('default-source.json');
      const res = SourceUpdater.parseArkDockJsonText(repo.id, util.TextDecoder.create('utf-8').decodeToString(data), repo.name);
      res.fromRemote = false;
      return res;
    } catch {
      return { ok: false, repoName: repo.name, apps: [], error: '无法读取内置软件源' };
    }
  }

  static async fetchRepo(repo: DbRepoRow, allowBundledFallback: boolean = false): Promise<RepoFetchResult> {
    const url = repo.url.trim();
    if (!url) {
      return { ok: false, repoName: repo.name, apps: [], error: '软件源 URL 为空' };
    }
    if (isOfficialBuiltinRepoUrl(url)) {
      if (url === OFFICIAL_REMOTE_REPO_URL) {
        const remote = await SourceUpdater.fetchArkDockJson(repo.id, url, repo.name);
        if (remote.ok && remote.apps.length > 0) {
          return remote;
        }
        if (!allowBundledFallback) {
          return {
            ok: false,
            repoName: repo.name,
            apps: [],
            error: remote.error || '官方软件源加载失败',
            fromRemote: true
          };
        }
      }
      return await SourceUpdater.fetchBundledOfficialRepo(repo);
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
      if (rawApps.length === 0) {
        throw new Error('软件源返回空应用列表');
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
        const resolvedDl = (item.updateJsonUrl || item.updateManifestUrl || item.updateUrl ||
          item.downloadUrl || item.download_url || item.hapUrl || item.sourceUrl || '').trim();
        const version = (item.versionName || item.version || 'latest').trim();
        const size = typeof item.size === 'number' ? formatSizeMb(item.size) : item.size;
        const computedSize = item.sizeLabel ?? size ?? (item.sizeBytes ? formatSizeMb(item.sizeBytes) : '--');
        if (typeof computedSize !== 'string' || typeof (item.summary ?? item.description ?? '') !== 'string' ||
          typeof (item.sourceType ?? '') !== 'string' || !version) throw new Error('软件源字段类型不正确');
        const inferredSourceType = isUpdateManifestUrl(resolvedDl)
          ? 'update_json'
          : (resolvedDl.includes('github.com') ? 'github_release' : 'arkdock');
        const rawIcon = (item.iconUrl ?? item.icon ?? '').trim();
        const iconUrl = /^https?:\/\//i.test(rawIcon) ? rawIcon : '';
        const highlights = Array.isArray(item.highlights)
          ? item.highlights.filter((s: string) => typeof s === 'string' && s.trim().length > 0).map((s: string) => s.trim()).slice(0, 6)
          : [];
        const screenshots = Array.isArray(item.screenshots)
          ? item.screenshots.filter((u: string) => typeof u === 'string' && /^https?:\/\//i.test(u.trim())).map((u: string) => u.trim()).slice(0, 4)
          : [];
        apps.push({
          id,
          repoId,
          name: item.name ?? bn,
          bundleName: bn.trim(),
          version,
          sizeLabel: computedSize,
          category: extractRawCategory(item),
          description: item.summary ?? item.description ?? '',
          iconUrl,
          highlightsJson: highlights.length > 0 ? JSON.stringify(highlights) : '',
          screenshotsJson: screenshots.length > 0 ? JSON.stringify(screenshots) : '',
          downloadUrl: resolvedDl,
          sourceType: item.sourceType ?? inferredSourceType,
          updatedAt: now - i
        });
      }
      const catalogUpdatedAt = typeof raw.updatedAt === 'number' && Number.isFinite(raw.updatedAt) && raw.updatedAt > 0
        ? Math.floor(raw.updatedAt)
        : 0;
      return {
        ok: true,
        repoName: raw.repoName ?? raw.name ?? fallbackName,
        apps,
        error: '',
        catalogUpdatedAt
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
      const parsed = SourceUpdater.parseArkDockJsonText(repoId, String(resp.result ?? '{}'), fallbackName);
      parsed.fromRemote = true;
      return parsed;
    } catch (e) {
      return { ok: false, repoName: fallbackName, apps: [], error: String(e) };
    } finally {
      client.destroy();
    }
  }

  static async resolveGitHubHapUrl(githubUrl: string, allowPrerelease: boolean = false): Promise<GitHubHapResolveResult> {
    if (isUpdateManifestUrl(githubUrl)) {
      const mRes = await fetchUpdateManifest(githubUrl, allowPrerelease);
      return { ok: mRes.ok, version: mRes.version, downloadUrl: mRes.downloadUrl, error: mRes.error };
    }
    const result = await fetchStableRelease(githubProject(githubUrl), allowPrerelease);
    return { ok: result.ok, version: result.version, downloadUrl: result.downloadUrl, error: result.error };
  }

  static async downloadHap(
    downloadUrl: string,
    destPath: string,
    onProgress?: (progress: HapDownloadProgress) => void
  ): Promise<HapDownloadResult> {
    if (!downloadUrl || (!downloadUrl.startsWith('http://') && !downloadUrl.startsWith('https://'))) {
      return { ok: false, localPath: '', bytes: 0, error: '无效的 HAP 下载链接' };
    }
    const client = http.createHttp();
    const tmpPath = `${destPath}.part`;
    let totalBytes = 0;
    let expectedTotalBytes = 0;
    let file: fs.File | null = null;
    const startedAt = Date.now();
    let lastEmitAt = startedAt;
    let lastEmitBytes = 0;
    let smoothedSpeed = 0;
    const emitProgress = (received: number, total: number, force: boolean): void => {
      if (!onProgress) return;
      const now = Date.now();
      const dtMs = now - lastEmitAt;
      if (!force && dtMs < 180) return;
      if (dtMs > 0 && received >= lastEmitBytes) {
        const instant = ((received - lastEmitBytes) * 1000) / dtMs;
        smoothedSpeed = smoothedSpeed > 0 ? (smoothedSpeed * 0.65 + instant * 0.35) : instant;
      } else if (force && now > startedAt && smoothedSpeed <= 0) {
        smoothedSpeed = (received * 1000) / (now - startedAt);
      }
      lastEmitAt = now;
      lastEmitBytes = received;
      const pct = total > 0 ? Math.max(0, Math.min(100, Math.round((received * 100) / total))) : -1;
      onProgress({
        receivedBytes: received,
        totalBytes: total,
        percent: pct,
        speedBytesPerSec: smoothedSpeed
      });
    };
    try {
      file = fs.openSync(tmpPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      client.on('dataReceiveProgress', (info: http.DataReceiveProgressInfo) => {
        if (info.totalSize > 0) {
          expectedTotalBytes = info.totalSize;
        }
        const recv = Math.max(totalBytes, info.receiveSize);
        emitProgress(recv, expectedTotalBytes, false);
      });
      client.on('dataReceive', (chunk: ArrayBuffer) => {
        if (file && chunk.byteLength > 0) {
          fs.writeSync(file.fd, chunk);
          totalBytes += chunk.byteLength;
          emitProgress(totalBytes, expectedTotalBytes, totalBytes === chunk.byteLength);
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
      emitProgress(totalBytes, expectedTotalBytes > 0 ? expectedTotalBytes : totalBytes, true);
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
      client.off('dataReceiveProgress');
      client.destroy();
    }
  }
}
