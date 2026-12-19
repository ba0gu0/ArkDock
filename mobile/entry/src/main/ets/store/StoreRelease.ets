import { http } from '@kit.NetworkKit';
import { normalizeVersionStr } from '../utils/VersionUtil';

export interface ReleaseAsset {
  name: string;
  browser_download_url: string;
  size?: number;
}

interface ReleaseData {
  tag_name: string;
  prerelease?: boolean;
  draft?: boolean;
  assets: Array<ReleaseAsset>;
}

export interface StoreRelease {
  ok: boolean;
  version: string;
  downloadUrl: string;
  sizeLabel: string;
  error: string;
}

export function unavailable(reason: string): StoreRelease {
  return { ok: false, version: '', downloadUrl: '', sizeLabel: '', error: reason };
}

// Only an explicit project / latest feed opts in. A tag or /download/vN/ link is pinned.
export function githubProject(url: string): string {
  const match = url.trim().match(/^https:\/\/github\.com\/([a-z0-9_-]+)\/([a-z0-9_.-]+)(?:\/releases(?:\/latest)?)?\/?(?:[?#].*)?$/i);
  if (!match) return '';
  const repo = match[2].replace(/\.git$/i, '');
  return repo && repo !== '..' && repo !== '.' ? `${match[1]}/${repo}` : '';
}

export function isHapLink(url: string): boolean {
  return /^https?:\/\/[^/?#\s]+\/[^?#\s]+\.hap(?:[?#].*)?$/i.test(url);
}

export function trustedStoreUrl(url: string): boolean {
  return /^https:\/\/[^/\s]+\/|^http:\/\/(?:127\.0\.0\.1|localhost)(?::\d+)?\//i.test(url);
}

export function isVersion(value: string, stable: boolean): boolean {
  const ver = normalizeVersionStr(value);
  if (stable) return /^\d{1,10}(?:\.\d{1,10}){0,4}(?:\+[a-z0-9.-]+)?$/i.test(ver);
  return /^\d{1,10}(?:\.\d{1,10}){0,4}(?:-?[a-z][a-z0-9.-]*)?(?:\+[a-z0-9.-]+)?$/i.test(ver);
}

export function parseStableRelease(project: string, body: string): StoreRelease {
  const release = JSON.parse(body) as ReleaseData;
  if (!release || release.draft || release.prerelease || typeof release.tag_name !== 'string' ||
    !isVersion(release.tag_name, true)) return unavailable('没有可比较的稳定版本');
  const assets = release.assets;
  if (!Array.isArray(assets)) return unavailable('缺少发布附件');
  const prefix = `https://github.com/${project}/releases/download/`.toLowerCase();
  let best: ReleaseAsset | null = null;
  let score = -1;
  let tied = false;
  for (let i = 0; i < assets.length; i++) {
    const a = assets[i];
    if (!a || !a.name || !a.browser_download_url) continue;
    const name = a.name.toLowerCase();
    const url = a.browser_download_url;
    if (!name.endsWith('.hap') || /(?:x86|armeabi|arm32|simulator|emulator)/.test(name) ||
      !url.toLowerCase().startsWith(prefix) || !isHapLink(url)) continue;
    const path = url.substring(prefix.length).split('/');
    if (path.length !== 2 || decodeURIComponent(path[0]) !== release.tag_name ||
      decodeURIComponent(path[1]) !== a.name) continue;
    const rank = Number(name.includes('unsigned')) * 4 + Number(name.includes('arm64')) * 2 +
      Number(!name.includes('debug'));
    if (rank > score) {
      best = a;
      score = rank;
      tied = false;
    } else if (rank === score) {
      tied = true;
    }
  }
  if (tied) return unavailable('存在多个安装包，请在电脑端选择');
  if (!best) return unavailable('稳定版未提供适用的 HAP');
  return {
    ok: true,
    version: normalizeVersionStr(release.tag_name),
    downloadUrl: best.browser_download_url,
    sizeLabel: best.size && best.size > 0 ? `${(best.size / 1048576).toFixed(1)} MB` : '--',
    error: ''
  };
}

export async function fetchStableRelease(project: string): Promise<StoreRelease> {
  if (!project || githubProject(`https://github.com/${project}`) !== project) return unavailable('项目地址不受支持');
  const client = http.createHttp();
  try {
    const response = await client.request(`https://api.github.com/repos/${project}/releases/latest`, {
      method: http.RequestMethod.GET, connectTimeout: 7000, readTimeout: 10000, usingCache: false,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'application/vnd.github+json', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    if (response.responseCode === 404) return unavailable('未找到公开稳定版');
    if (response.responseCode === 403 || response.responseCode === 429) return unavailable('GitHub 访问受限，稍后重试');
    if (response.responseCode !== 200) return unavailable(`GitHub HTTP ${response.responseCode}`);
    return parseStableRelease(project, String(response.result));
  } catch {
    return unavailable('请求失败，请检查网络或稍后重试');
  } finally {
    client.destroy();
  }
}
