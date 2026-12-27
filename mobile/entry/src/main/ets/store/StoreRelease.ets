import { http } from '@kit.NetworkKit';
import { CoreBridge, ReleaseAssetEvalInput, ReleaseCandidateEvalInput } from '../native/CoreBridge';
import { isPrereleaseVersion, normalizeVersionStr } from '../utils/VersionUtil';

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
  upstreamVersionNoHap?: string;
  error: string;
}

export function unavailable(reason: string, upstreamVersionNoHap: string = ''): StoreRelease {
  return { ok: false, version: '', downloadUrl: '', sizeLabel: '', upstreamVersionNoHap, error: reason };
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
  return /^\d{1,10}(?:\.\d{1,10}){0,4}(?:-?[a-z0-9][a-z0-9.-]*)?(?:\+[a-z0-9.-]+)?$/i.test(ver);
}

function selectBestReleaseAsset(
  project: string,
  tagName: string,
  assets: Array<ReleaseAsset>,
  allowPrerelease: boolean = false
): StoreRelease {
  if (!tagName || !isVersion(tagName, !allowPrerelease)) {
    return unavailable(allowPrerelease ? '没有可比较的版本号' : '没有可比较的稳定版本');
  }
  if (!Array.isArray(assets) || assets.length === 0) return unavailable('缺少发布附件');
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
    if (path.length !== 2 || decodeURIComponent(path[0]) !== tagName ||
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
  if (!best) return unavailable('稳定版未提供适用的 HAP', normalizeVersionStr(tagName));
  return {
    ok: true,
    version: normalizeVersionStr(tagName),
    downloadUrl: best.browser_download_url,
    sizeLabel: best.size && best.size > 0 ? `${(best.size / 1048576).toFixed(1)} MB` : '--',
    error: ''
  };
}

export function parseStableRelease(
  project: string,
  body: string,
  allowPrerelease: boolean = false
): StoreRelease {
  const release = JSON.parse(body) as ReleaseData;
  if (!release || release.draft || (!allowPrerelease && release.prerelease) ||
    typeof release.tag_name !== 'string' || !isVersion(release.tag_name, !allowPrerelease)) {
    return unavailable(allowPrerelease ? '没有可比较的版本号' : '没有可比较的稳定版本');
  }
  if (!Array.isArray(release.assets)) return unavailable('缺少发布附件');
  return selectBestReleaseAsset(project, release.tag_name, release.assets, allowPrerelease);
}

export function parseWebReleaseAssets(
  project: string,
  tagName: string,
  html: string,
  allowPrerelease: boolean = false
): StoreRelease {
  if (!tagName || !isVersion(tagName, !allowPrerelease)) {
    return unavailable(allowPrerelease ? '没有可比较的版本号' : '没有可比较的稳定版本');
  }
  const dlPrefix = `/${project}/releases/download/`.toLowerCase();
  const fullPrefix = `https://github.com/${project}/releases/download/`.toLowerCase();
  const seen = new Set<string>();
  const assets: Array<ReleaseAsset> = [];
  const regex = /href\s*=\s*["']([^"']+)["']/gi;
  let match: RegExpExecArray | null = regex.exec(html);
  while (match !== null) {
    const rawHref = (match[1] || '').trim();
    const lower = rawHref.toLowerCase();
    let fullUrl = '';
    if (lower.startsWith(dlPrefix)) {
      fullUrl = `https://github.com${rawHref}`;
    } else if (lower.startsWith(fullPrefix)) {
      fullUrl = rawHref;
    }
    if (fullUrl && !seen.has(fullUrl)) {
      seen.add(fullUrl);
      const cleanUrl = fullUrl.split(/[?#]/)[0];
      const segs = cleanUrl.split('/');
      const rawName = segs[segs.length - 1] || '';
      if (rawName) {
        let decodedName = rawName;
        try { decodedName = decodeURIComponent(rawName); } catch {}
        assets.push({ name: decodedName, browser_download_url: cleanUrl });
      }
    }
    match = regex.exec(html);
  }
  return selectBestReleaseAsset(project, tagName, assets, allowPrerelease);
}

function readHeaderValue(header: Object | undefined, key: string): string {
  if (!header || typeof header !== 'object') return '';
  const target = key.toLowerCase();
  const entries = Object.entries(header as Record<string, Object>);
  for (let i = 0; i < entries.length; i++) {
    if (entries[i][0].toLowerCase() === target) {
      return String(entries[i][1] ?? '').trim();
    }
  }
  return '';
}

function extractTagFromUrlPath(text: string): string {
  const m = text.match(/\/releases\/(?:tag|expanded_assets)\/([^"'?#/\s<>]+)/i);
  if (!m || !m[1]) return '';
  try { return decodeURIComponent(m[1]).trim(); } catch { return m[1].trim(); }
}

export async function fetchReleaseByTag(
  project: string,
  tagName: string,
  allowPrerelease: boolean = false
): Promise<StoreRelease> {
  if (!project || !tagName) return unavailable('缺少仓库或标签信息');
  const assetsClient = http.createHttp();
  try {
    const assetsResp = await assetsClient.request(
      `https://github.com/${project}/releases/expanded_assets/${encodeURIComponent(tagName)}`,
      {
        method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
        header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'text/html', 'Cache-Control': 'no-cache' },
        expectDataType: http.HttpDataType.STRING
      }
    );
    if (assetsResp.responseCode === 200) {
      const parsed = parseWebReleaseAssets(project, tagName, String(assetsResp.result ?? ''), allowPrerelease);
      if (parsed.ok || parsed.error === '存在多个安装包，请在电脑端选择') return parsed;
    }
  } catch {
    // fallback to API
  } finally {
    assetsClient.destroy();
  }
  const apiClient = http.createHttp();
  try {
    const resp = await apiClient.request(
      `https://api.github.com/repos/${project}/releases/tags/${encodeURIComponent(tagName)}`,
      {
        method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
        header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'application/vnd.github+json', 'Cache-Control': 'no-cache' },
        expectDataType: http.HttpDataType.STRING
      }
    );
    if (resp.responseCode === 403 || resp.responseCode === 429) return unavailable('GitHub 访问受限，稍后重试');
    if (resp.responseCode !== 200) return unavailable(`GitHub HTTP ${resp.responseCode}`);
    return parseStableRelease(project, String(resp.result), allowPrerelease);
  } catch {
    return unavailable('请求失败，请检查网络或稍后重试');
  } finally {
    apiClient.destroy();
  }
}

function evalCandidatesViaCore(
  releases: Array<ReleaseCandidateEvalInput>,
  allowPrerelease: boolean,
  fallbackToPrerelease: boolean,
  upstreamHint: string
): StoreRelease {
  const filtered: Array<ReleaseCandidateEvalInput> = [];
  for (let i = 0; i < releases.length; i++) {
    const r = releases[i];
    if (!r || r.draft) continue;
    const isPre = Boolean(r.prerelease) || CoreBridge.isPrereleaseVersion(r.tag || '');
    if (!allowPrerelease && !fallbackToPrerelease && isPre) continue;
    filtered.push(r);
  }
  const dec = CoreBridge.evaluateRelease({
    allowPrerelease,
    upstreamLatestHint: upstreamHint,
    rejectAmbiguousTie: true,
    releases: filtered
  });
  if (!dec.ok) {
    return unavailable(dec.error || '最近发布中未提供适用的 HAP', dec.upstreamVersionNoHap || '');
  }
  return {
    ok: true,
    version: dec.latestVersion,
    downloadUrl: dec.downloadUrl,
    sizeLabel: dec.sizeBytes > 0 ? `${(dec.sizeBytes / 1048576).toFixed(1)} MB` : '--',
    upstreamVersionNoHap: dec.upstreamVersionNoHap || '',
    error: ''
  };
}

async function fetchRecentReleasesViaWeb(
  project: string,
  allowPrerelease: boolean,
  fallbackToPrerelease: boolean,
  upstreamHint: string = ''
): Promise<StoreRelease> {
  const client = http.createHttp();
  let html = '';
  try {
    const resp = await client.request(`https://github.com/${project}/releases`, {
      method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'text/html', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode !== 200) return unavailable(`GitHub HTTP ${resp.responseCode}`);
    html = String(resp.result ?? '');
  } catch {
    return unavailable('无法连接 GitHub，请检查网络或稍后重试');
  } finally {
    client.destroy();
  }
  const tagPrefix = `/${project}/releases/tag/`.toLowerCase();
  const seen = new Set<string>();
  const tags: Array<string> = [];
  const regex = /href\s*=\s*["']([^"']+)["']/gi;
  let m: RegExpExecArray | null = regex.exec(html);
  while (m !== null && tags.length < 8) {
    const raw = (m[1] || '').trim();
    if (raw.toLowerCase().startsWith(tagPrefix)) {
      const rest = raw.substring(tagPrefix.length).split(/[?#]/)[0];
      if (rest && !rest.includes('/')) {
        let decoded = rest;
        try { decoded = decodeURIComponent(rest); } catch {}
        if (decoded && !seen.has(decoded)) {
          seen.add(decoded);
          tags.push(decoded);
        }
      }
    }
    m = regex.exec(html);
  }
  const candidates: Array<ReleaseCandidateEvalInput> = [];
  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const isPre = CoreBridge.isPrereleaseVersion(tag);
    if (!allowPrerelease && !fallbackToPrerelease && isPre) continue;
    const rel = await fetchReleaseByTag(project, tag, allowPrerelease || fallbackToPrerelease);
    const assets: Array<ReleaseAssetEvalInput> = [];
    if (rel.ok && rel.downloadUrl) {
      const segs = rel.downloadUrl.split(/[?#]/)[0].split('/');
      assets.push({ name: segs[segs.length - 1] || 'app.hap', url: rel.downloadUrl, sizeBytes: 0 });
    }
    candidates.push({ tag, prerelease: isPre, draft: false, assets });
    if (!allowPrerelease && !isPre && rel.ok) break;
  }
  return evalCandidatesViaCore(candidates, allowPrerelease, fallbackToPrerelease, upstreamHint);
}

async function fetchRecentReleasesViaApi(
  project: string,
  allowPrerelease: boolean,
  fallbackToPrerelease: boolean,
  upstreamHint: string = ''
): Promise<StoreRelease> {
  const client = http.createHttp();
  try {
    const resp = await client.request(`https://api.github.com/repos/${project}/releases?per_page=10`, {
      method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'application/vnd.github+json', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode === 403 || resp.responseCode === 429) return unavailable('GitHub 访问受限，稍后重试');
    if (resp.responseCode !== 200) return unavailable(`GitHub HTTP ${resp.responseCode}`);
    const list = JSON.parse(String(resp.result ?? '[]')) as Array<ReleaseData>;
    if (!Array.isArray(list)) return unavailable('发布列表格式异常');
    const prefix = `https://github.com/${project}/releases/download/`.toLowerCase();
    const candidates: Array<ReleaseCandidateEvalInput> = [];
    for (let i = 0; i < list.length; i++) {
      const rel = list[i];
      if (!rel || rel.draft || typeof rel.tag_name !== 'string') continue;
      const assets: Array<ReleaseAssetEvalInput> = [];
      const rawAssets = Array.isArray(rel.assets) ? rel.assets : [];
      for (let j = 0; j < rawAssets.length; j++) {
        const a = rawAssets[j];
        if (!a || !a.name || !a.browser_download_url) continue;
        if (!a.browser_download_url.toLowerCase().startsWith(prefix)) continue;
        assets.push({ name: a.name, url: a.browser_download_url, sizeBytes: a.size || 0 });
      }
      candidates.push({
        tag: rel.tag_name,
        prerelease: Boolean(rel.prerelease) || CoreBridge.isPrereleaseVersion(rel.tag_name),
        draft: false,
        assets
      });
    }
    return evalCandidatesViaCore(candidates, allowPrerelease, fallbackToPrerelease, upstreamHint);
  } catch {
    return unavailable('请求失败，请检查网络或稍后重试');
  } finally {
    client.destroy();
  }
}

async function fetchReleaseViaWeb(project: string): Promise<StoreRelease> {
  const latestClient = http.createHttp();
  let tagName = '';
  try {
    const resp = await latestClient.request(`https://github.com/${project}/releases/latest`, {
      method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'application/json', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode === 404) return unavailable('未找到公开稳定版');
    if (resp.responseCode >= 300 && resp.responseCode < 400) {
      tagName = extractTagFromUrlPath(readHeaderValue(resp.header, 'location'));
    } else if (resp.responseCode === 200) {
      const text = String(resp.result ?? '').trim();
      if (text.startsWith('{')) {
        try {
          const parsed = JSON.parse(text) as Record<string, Object>;
          if (typeof parsed['tag_name'] === 'string') tagName = parsed['tag_name'].trim();
        } catch {}
      }
      if (!tagName) tagName = extractTagFromUrlPath(text);
    } else {
      return unavailable(`GitHub HTTP ${resp.responseCode}`);
    }
  } catch {
    return unavailable('无法连接 GitHub，请检查网络或稍后重试');
  } finally {
    latestClient.destroy();
  }
  if (!tagName) return unavailable('未识别到公开发布版本');
  if (!isVersion(tagName, true)) return unavailable('没有可比较的稳定版本');

  const assetsClient = http.createHttp();
  try {
    const assetsResp = await assetsClient.request(
      `https://github.com/${project}/releases/expanded_assets/${encodeURIComponent(tagName)}`,
      {
        method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
        header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'text/html', 'Cache-Control': 'no-cache' },
        expectDataType: http.HttpDataType.STRING
      }
    );
    if (assetsResp.responseCode !== 200) return unavailable(`GitHub HTTP ${assetsResp.responseCode}`);
    return parseWebReleaseAssets(project, tagName, String(assetsResp.result ?? ''), false);
  } catch {
    return unavailable('无法连接 GitHub，请检查网络或稍后重试');
  } finally {
    assetsClient.destroy();
  }
}

async function fetchReleaseViaApi(project: string): Promise<StoreRelease> {
  const client = http.createHttp();
  try {
    const response = await client.request(`https://api.github.com/repos/${project}/releases/latest`, {
      method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'application/vnd.github+json', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    if (response.responseCode === 404) return unavailable('未找到公开稳定版');
    if (response.responseCode === 403 || response.responseCode === 429) return unavailable('GitHub 访问受限，稍后重试');
    if (response.responseCode !== 200) return unavailable(`GitHub HTTP ${response.responseCode}`);
    return parseStableRelease(project, String(response.result), false);
  } catch {
    return unavailable('请求失败，请检查网络或稍后重试');
  } finally {
    client.destroy();
  }
}

export async function fetchStableRelease(
  project: string,
  allowPrerelease: boolean = false,
  upstreamHint: string = ''
): Promise<StoreRelease> {
  if (!project || githubProject(`https://github.com/${project}`) !== project) return unavailable('项目地址不受支持');
  if (allowPrerelease) {
    const webRecent = await fetchRecentReleasesViaWeb(project, true, true, upstreamHint);
    if (webRecent.ok) return webRecent;
    const apiRecent = await fetchRecentReleasesViaApi(project, true, true, upstreamHint);
    if (apiRecent.ok) return apiRecent;
    const webLatest = await fetchReleaseViaWeb(project);
    if (webLatest.ok) return webLatest;
    const apiLatest = await fetchReleaseViaApi(project);
    if (apiLatest.ok) return apiLatest;
    return apiRecent.error.startsWith('请求失败') ? webRecent : apiRecent;
  }
  const webRes = await fetchReleaseViaWeb(project);
  if (webRes.ok) return webRes;
  if (webRes.error === '存在多个安装包，请在电脑端选择' || webRes.error === '没有可比较的稳定版本') {
    return webRes;
  }
  if (webRes.error === '稳定版未提供适用的 HAP') {
    const hint = webRes.upstreamVersionNoHap || upstreamHint;
    const recentStable = await fetchRecentReleasesViaWeb(project, false, false, hint);
    if (recentStable.ok) return recentStable;
    const apiRecentStable = await fetchRecentReleasesViaApi(project, false, false, hint);
    if (apiRecentStable.ok) return apiRecentStable;
    return webRes;
  }
  const apiRes = await fetchReleaseViaApi(project);
  if (apiRes.ok) return apiRes;
  if (apiRes.error === '稳定版未提供适用的 HAP') {
    const hint = apiRes.upstreamVersionNoHap || upstreamHint;
    const apiRecentStable = await fetchRecentReleasesViaApi(project, false, false, hint);
    if (apiRecentStable.ok) return apiRecentStable;
  }
  if (apiRes.error === '未找到公开稳定版') {
    const webPre = await fetchRecentReleasesViaWeb(project, false, true, upstreamHint);
    if (webPre.ok) return webPre;
    const apiPre = await fetchRecentReleasesViaApi(project, false, true, upstreamHint);
    if (apiPre.ok) return apiPre;
  }
  return apiRes.error.startsWith('请求失败') ? webRes : apiRes;
}
