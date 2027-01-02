import { http } from '@kit.NetworkKit';
import { isPrereleaseVersion, normalizeVersionStr } from '../utils/VersionUtil';
import {
  fetchReleaseByTag,
  fetchStableRelease,
  isHapLink,
  isVersion,
  StoreRelease,
  trustedStoreUrl,
  unavailable
} from './StoreRelease';

interface ManifestGithubRef {
  project: string;
  tag: string;
  isLatestFeed: boolean;
}

interface ManifestAssetPick {
  url: string;
  name: string;
  sizeBytes: number;
  score: number;
}

export interface UpdateManifestParseResult {
  release: StoreRelease | null;
  fallbackProject: string;
  fallbackTag: string;
  isLatestFeed: boolean;
  versionHint: string;
  error: string;
}

export function isUpdateManifestUrl(url: string): boolean {
  const trimmed = (url || '').trim();
  if (!trustedStoreUrl(trimmed)) return false;
  const clean = trimmed.split(/[?#]/)[0].toLowerCase();
  return clean.endsWith('.json');
}

function parseGithubRefFromManifestUrl(url: string): ManifestGithubRef | null {
  const trimmed = (url || '').trim();
  const clean = trimmed.split(/[?#]/)[0];
  const dlMatch = clean.match(/^https:\/\/github\.com\/([a-z0-9_-]+)\/([a-z0-9_.-]+)\/releases\/(latest\/download|download\/([^/]+)|tag\/([^/]+))/i);
  if (!dlMatch) return null;
  const repo = dlMatch[2].replace(/\.git$/i, '');
  if (!repo || repo === '.' || repo === '..') return null;
  const project = `${dlMatch[1]}/${repo}`;
  const kind = (dlMatch[3] || '').toLowerCase();
  const isLatestFeed = kind === 'latest/download';
  let tag = dlMatch[4] || dlMatch[5] || '';
  if (tag) {
    try { tag = decodeURIComponent(tag); } catch {}
  }
  return { project, tag, isLatestFeed };
}

function manifestBaseDir(sourceUrl: string, pageUrl: string, tag: string): string {
  const pageRef = pageUrl ? parseGithubRefFromManifestUrl(pageUrl) : null;
  if (pageRef && (pageRef.tag || tag)) {
    const t = pageRef.tag || tag;
    return `https://github.com/${pageRef.project}/releases/download/${encodeURIComponent(t)}/`;
  }
  const srcRef = parseGithubRefFromManifestUrl(sourceUrl);
  if (srcRef && (tag || srcRef.tag)) {
    const t = tag || srcRef.tag;
    return `https://github.com/${srcRef.project}/releases/download/${encodeURIComponent(t)}/`;
  }
  const clean = sourceUrl.split(/[?#]/)[0];
  const idx = clean.lastIndexOf('/');
  return idx >= 0 ? clean.substring(0, idx + 1) : `${clean}/`;
}

function resolveManifestAssetEntry(
  keyHint: string,
  rawUrl: string,
  rawName: string,
  sizeBytes: number,
  baseDir: string
): ManifestAssetPick | null {
  const trimmedUrl = rawUrl.trim();
  const trimmedName = rawName.trim();
  let dl = '';
  let name = trimmedName;
  if (trimmedUrl && trustedStoreUrl(trimmedUrl)) {
    dl = trimmedUrl;
    if (!name) {
      const clean = trimmedUrl.split(/[?#]/)[0];
      const segs = clean.split('/');
      name = segs[segs.length - 1] || '';
    }
  } else if (trimmedName) {
    if (trustedStoreUrl(trimmedName)) {
      dl = trimmedName;
      const segs = trimmedName.split(/[?#]/)[0].split('/');
      name = segs[segs.length - 1] || trimmedName;
    } else {
      dl = `${baseDir}${trimmedName.replace(/^\/+/, '')}`;
    }
  }
  if (!dl || !isHapLink(dl) || !trustedStoreUrl(dl)) return null;
  const lower = name.toLowerCase();
  if (/(?:x86|armeabi|arm32|simulator|emulator)/.test(lower)) return null;
  const kl = keyHint.toLowerCase();
  let score = 10;
  if (kl.includes('ohos') || kl.includes('harmony') || kl === 'mobile') score += 50;
  if (lower.includes('ohos') || lower.includes('harmony')) score += 40;
  if (lower.includes('unsigned')) score += 20;
  if (lower.includes('arm64') || lower.includes('aarch64')) score += 10;
  if (!lower.includes('debug')) score += 4;
  return { url: dl, name, sizeBytes, score };
}

function readStrField(obj: Record<string, Object>, key: string): string {
  const v = obj[key];
  return typeof v === 'string' ? v.trim() : '';
}

function readNumField(obj: Record<string, Object>, key: string): number {
  const v = obj[key];
  return typeof v === 'number' && v > 0 ? v : 0;
}

function pickBestManifestAsset(app: Record<string, Object>, baseDir: string): ManifestAssetPick | null {
  let best: ManifestAssetPick | null = null;
  const consider = (cand: ManifestAssetPick | null): void => {
    if (!cand) return;
    if (!best || cand.score > best.score) {
      best = cand;
    }
  };

  const directSize = readNumField(app, 'sizeBytes') || readNumField(app, 'size');
  const directFields: Array<string> = ['hapUrl', 'downloadUrl', 'download_url', 'url'];
  for (let i = 0; i < directFields.length; i++) {
    const f = directFields[i];
    const u = readStrField(app, f);
    if (u) consider(resolveManifestAssetEntry(f, u, '', directSize, baseDir));
  }

  const mobileRaw = app['mobile'];
  if (mobileRaw && typeof mobileRaw === 'object' && !Array.isArray(mobileRaw)) {
    const m = mobileRaw as Record<string, Object>;
    const mu = readStrField(m, 'download_url') || readStrField(m, 'downloadUrl') || readStrField(m, 'url');
    const mn = readStrField(m, 'name');
    const ms = readNumField(m, 'size') || readNumField(m, 'sizeBytes');
    consider(resolveManifestAssetEntry('mobile', mu, mn, ms, baseDir));
  }

  const containers: Array<string> = ['assets', 'platforms'];
  for (let c = 0; c < containers.length; c++) {
    const raw = app[containers[c]];
    if (!raw || typeof raw !== 'object') continue;
    if (Array.isArray(raw)) {
      const arr = raw as Array<Object>;
      for (let i = 0; i < arr.length; i++) {
        const item = arr[i];
        if (!item || typeof item !== 'object') continue;
        const rec = item as Record<string, Object>;
        const u = readStrField(rec, 'browser_download_url') || readStrField(rec, 'downloadUrl') ||
          readStrField(rec, 'download_url') || readStrField(rec, 'url');
        const n = readStrField(rec, 'name');
        const sz = readNumField(rec, 'size') || readNumField(rec, 'sizeBytes');
        consider(resolveManifestAssetEntry('', u, n, sz, baseDir));
      }
    } else {
      const entries = Object.entries(raw as Record<string, Object>);
      for (let i = 0; i < entries.length; i++) {
        const key = entries[i][0];
        const val = entries[i][1];
        if (!val || typeof val !== 'object') continue;
        const rec = val as Record<string, Object>;
        const u = readStrField(rec, 'browser_download_url') || readStrField(rec, 'downloadUrl') ||
          readStrField(rec, 'download_url') || readStrField(rec, 'url');
        const n = readStrField(rec, 'name');
        const sz = readNumField(rec, 'size') || readNumField(rec, 'sizeBytes');
        consider(resolveManifestAssetEntry(key, u, n, sz, baseDir));
      }
    }
  }
  return best;
}

export function parseUpdateManifest(sourceUrl: string, body: string): UpdateManifestParseResult {
  try {
    const parsed = JSON.parse(body || '{}') as Record<string, Object>;
    let app = parsed;
    const appsRaw = parsed['apps'];
    if (Array.isArray(appsRaw) && appsRaw.length > 0 && appsRaw[0] && typeof appsRaw[0] === 'object') {
      app = appsRaw[0] as Record<string, Object>;
    }
    const tag = readStrField(app, 'tag') || readStrField(app, 'tag_name');
    const topVer = readStrField(app, 'versionName') || readStrField(app, 'version');
    let mobileVer = '';
    const mobileRaw = app['mobile'];
    if (mobileRaw && typeof mobileRaw === 'object' && !Array.isArray(mobileRaw)) {
      const m = mobileRaw as Record<string, Object>;
      mobileVer = readStrField(m, 'latest_version') || readStrField(m, 'version');
    }
    let version = '';
    if (topVer && mobileVer) {
      version = (isPrereleaseVersion(topVer) && !isPrereleaseVersion(mobileVer)) ? topVer : mobileVer;
    } else {
      version = topVer || mobileVer || tag;
    }
    const normVer = normalizeVersionStr(version);
    const pageUrl = readStrField(app, 'page') || readStrField(app, 'html_url') || readStrField(app, 'releaseUrl');
    const baseDir = manifestBaseDir(sourceUrl, pageUrl, tag);
    const best = pickBestManifestAsset(app, baseDir);

    if (best) {
      if (!isVersion(normVer, false)) {
        return { release: null, fallbackProject: '', fallbackTag: '', isLatestFeed: false, versionHint: '', error: 'update.json 缺少有效版本号' };
      }
      const sizeLabel = best.sizeBytes > 0 ? `${(best.sizeBytes / 1048576).toFixed(1)} MB` : '--';
      return {
        release: { ok: true, version: normVer, downloadUrl: best.url, sizeLabel, error: '' },
        fallbackProject: '',
        fallbackTag: '',
        isLatestFeed: false,
        versionHint: normVer,
        error: ''
      };
    }

    const pageRef = pageUrl ? parseGithubRefFromManifestUrl(pageUrl) : null;
    const srcRef = parseGithubRefFromManifestUrl(sourceUrl);
    const ghRef = pageRef || srcRef;
    if (ghRef) {
      return {
        release: null,
        fallbackProject: ghRef.project,
        fallbackTag: tag || ghRef.tag,
        isLatestFeed: Boolean(srcRef?.isLatestFeed),
        versionHint: isVersion(normVer, false) ? normVer : '',
        error: ''
      };
    }
    return {
      release: null,
      fallbackProject: '',
      fallbackTag: '',
      isLatestFeed: false,
      versionHint: '',
      error: 'update.json 中未包含 .hap 鸿蒙安装包'
    };
  } catch {
    return {
      release: null,
      fallbackProject: '',
      fallbackTag: '',
      isLatestFeed: false,
      versionHint: '',
      error: 'update.json 解析失败'
    };
  }
}

export async function fetchUpdateManifest(
  manifestUrl: string,
  allowPrerelease: boolean = false
): Promise<StoreRelease> {
  if (!isUpdateManifestUrl(manifestUrl)) return unavailable('update.json 地址不受支持');
  const client = http.createHttp();
  let body = '';
  try {
    const resp = await client.request(manifestUrl, {
      method: http.RequestMethod.GET, connectTimeout: 12000, readTimeout: 15000, usingCache: false,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': 'application/json', 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode === 403 || resp.responseCode === 429) return unavailable('更新清单访问受限，稍后重试');
    if (resp.responseCode !== 200) return unavailable(`更新清单 HTTP ${resp.responseCode}`);
    body = String(resp.result ?? '');
  } catch {
    return unavailable('无法获取 update.json，请检查网络');
  } finally {
    client.destroy();
  }

  const parsed = parseUpdateManifest(manifestUrl, body);
  if (parsed.release) return parsed.release;
  if (parsed.fallbackProject) {
    if (parsed.fallbackTag) {
      const tagged = await fetchReleaseByTag(parsed.fallbackProject, parsed.fallbackTag, true);
      if (tagged.ok) {
        if (parsed.versionHint && isVersion(parsed.versionHint, false)) {
          const cleanHint = parsed.versionHint.split('+')[0].trim();
          const finalVer = isVersion(cleanHint, false) ? cleanHint : parsed.versionHint;
          return { ok: true, version: finalVer, downloadUrl: tagged.downloadUrl, sizeLabel: tagged.sizeLabel, error: '' };
        }
        return tagged;
      }
    }
    if (parsed.isLatestFeed) {
      const hint = parsed.versionHint || parsed.fallbackTag;
      return await fetchStableRelease(parsed.fallbackProject, allowPrerelease, hint);
    }
    return unavailable('update.json 与对应 Release 中未包含 .hap 鸿蒙安装包');
  }
  return unavailable(parsed.error || 'update.json 中未找到 .hap');
}
