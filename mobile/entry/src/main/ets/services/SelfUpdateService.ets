import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { CoreBridge } from '../native/CoreBridge';
import { ArkDockDb } from '../storage/ArkDockDb';
import { HapDownloadProgress, SourceUpdater } from '../store/SourceUpdater';
import { LanPairCrypto } from '../sync/LanPairCrypto';
import { compareVersions, isPrereleaseVersion, normalizeVersionStr } from '../utils/VersionUtil';
import { computeFileSha256Hex, IncomingHapGuide } from './LanHapPullService';

const ARKDOCK_REPO = 'ba0gu0/ArkDock';
const ARKDOCK_HAP_NAME = 'arkdock-mobile-unsigned.hap';
const ARKDOCK_LATEST_MANIFEST_URL = 'https://github.com/ba0gu0/ArkDock/releases/latest/download/latest.json';

export interface SelfUpdateCandidate {
  version: string;
  versionCode: number;
  releaseTag: string;
  downloadUrl: string;
  sha256: string;
  sizeLabel: string;
}

export interface SelfUpdateCheckResult {
  status: 'available' | 'up_to_date' | 'error';
  currentVersion: string;
  latestVersion: string;
  releaseTag: string;
  downloadUrl: string;
  sha256: string;
  sizeLabel: string;
  message: string;
}

export interface SelfUpdateDownloadResult {
  ok: boolean;
  guide: IncomingHapGuide | null;
  error: string;
}

interface GitHubAssetLite {
  name?: string;
  browser_download_url?: string;
  size?: number;
}

interface GitHubReleaseLite {
  tag_name?: string;
  draft?: boolean;
  prerelease?: boolean;
  assets?: Array<GitHubAssetLite>;
}

function isTrustedArkDockHapUrl(url: string): boolean {
  const lower = url.trim().toLowerCase();
  return lower.startsWith(`https://github.com/${ARKDOCK_REPO.toLowerCase()}/releases/download/`) &&
    lower.endsWith(`/${ARKDOCK_HAP_NAME}`);
}

function parseSha256Text(raw: string): string {
  const lines = raw.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const tok = lines[i].trim().split(/\s+/)[0] ?? '';
    if (/^[0-9a-f]{64}$/i.test(tok)) {
      return tok.toLowerCase();
    }
  }
  return '';
}

function extractVersionFromTag(tag: string): string {
  const clean = normalizeVersionStr(tag).split('+')[0].trim();
  return /^\d+(?:\.\d+){1,3}(?:-[a-z0-9][a-z0-9.-]*)?$/i.test(clean) ? clean : '';
}

export function parseArkDockPreviewManifest(body: string): SelfUpdateCandidate | null {
  try {
    const data = JSON.parse(body || '{}') as Record<string, Object>;
    const topRaw = data['version'] ? normalizeVersionStr(String(data['version'])) : '';
    const releaseTag = topRaw ? `v${topRaw}` : '';
    const mobileObj = data['mobile'] as Record<string, Object> | undefined;
    if (!mobileObj || typeof mobileObj !== 'object') return null;
    const mobileVer = normalizeVersionStr(mobileObj['latest_version'] ? String(mobileObj['latest_version']) : '');
    const versionCode = Number(mobileObj['version_code'] ?? 0) || 0;
    const dlUrl = mobileObj['download_url'] ? String(mobileObj['download_url']).trim() : '';
    const sha256 = mobileObj['sha256'] ? String(mobileObj['sha256']).trim().toLowerCase() : '';
    const topVer = extractVersionFromTag(topRaw);
    const latestVer = (topVer && isPrereleaseVersion(topVer) && (!mobileVer || !isPrereleaseVersion(mobileVer)))
      ? topVer
      : (mobileVer || topVer);
    if (!latestVer || !isTrustedArkDockHapUrl(dlUrl) || !/^[0-9a-f]{64}$/.test(sha256)) {
      return null;
    }
    return {
      version: latestVer,
      versionCode: versionCode > 0 ? versionCode : 0,
      releaseTag: releaseTag || `v${latestVer}`,
      downloadUrl: dlUrl,
      sha256,
      sizeLabel: '--'
    };
  } catch {
    return null;
  }
}

export function parseArkDockGitHubReleases(body: string, manifestHint?: SelfUpdateCandidate | null): SelfUpdateCandidate | null {
  try {
    const parsed = JSON.parse(body || '[]') as Object;
    const list: Array<GitHubReleaseLite> = Array.isArray(parsed)
      ? (parsed as Array<GitHubReleaseLite>)
      : [parsed as GitHubReleaseLite];
    let best: SelfUpdateCandidate | null = null;
    for (let i = 0; i < list.length; i++) {
      const rel = list[i];
      if (!rel || rel.draft || !rel.tag_name || !Array.isArray(rel.assets)) continue;
      const hap = rel.assets.find((a: GitHubAssetLite) =>
        (a.name || '').trim().toLowerCase() === ARKDOCK_HAP_NAME &&
        isTrustedArkDockHapUrl(a.browser_download_url || ''));
      if (!hap || !hap.browser_download_url) continue;
      const dlUrl = hap.browser_download_url.trim();
      const tagName = rel.tag_name.trim();
      const tagVer = extractVersionFromTag(tagName);
      if (!tagVer) continue;
      const version = manifestHint && manifestHint.downloadUrl === dlUrl && manifestHint.version &&
        (!isPrereleaseVersion(tagVer) || isPrereleaseVersion(manifestHint.version))
        ? manifestHint.version
        : tagVer;
      const versionCode = manifestHint && manifestHint.downloadUrl === dlUrl ? manifestHint.versionCode : 0;
      const sha256 = manifestHint && manifestHint.downloadUrl === dlUrl ? manifestHint.sha256 : '';
      const sizeLabel = hap.size && hap.size > 0 ? `${(hap.size / 1048576).toFixed(1)} MB` : '--';
      const cand: SelfUpdateCandidate = { version, versionCode, releaseTag: tagName, downloadUrl: dlUrl, sha256, sizeLabel };
      if (!best || isCandidateNewer(cand, best)) {
        best = cand;
      }
    }
    return best;
  } catch {
    return null;
  }
}

interface HttpGetResult {
  code: number;
  body: string;
}

async function httpGetString(url: string, accept: string): Promise<HttpGetResult> {
  const client = http.createHttp();
  try {
    const resp = await client.request(url, {
      method: http.RequestMethod.GET,
      usingCache: false,
      connectTimeout: 10000,
      readTimeout: 14000,
      header: { 'User-Agent': 'ArkDock-Mobile/2.0', 'Accept': accept, 'Cache-Control': 'no-cache' },
      expectDataType: http.HttpDataType.STRING
    });
    const out: HttpGetResult = { code: resp.responseCode, body: String(resp.result ?? '') };
    return out;
  } catch {
    const errOut: HttpGetResult = { code: 0, body: '' };
    return errOut;
  } finally {
    client.destroy();
  }
}

async function fetchReleaseFromGitHubWeb(manifestHint: SelfUpdateCandidate | null): Promise<SelfUpdateCandidate | null> {
  const listPage = await httpGetString(`https://github.com/${ARKDOCK_REPO}/releases`, 'text/html');
  if (listPage.code !== 200 || !listPage.body) return null;
  const tagRegex = /\/releases\/tag\/([^"'?#/\s<>]+)/gi;
  const seen = new Set<string>();
  const tags: Array<string> = [];
  let m: RegExpExecArray | null = tagRegex.exec(listPage.body);
  while (m !== null && tags.length < 5) {
    let tag = (m[1] || '').trim();
    try { tag = decodeURIComponent(tag); } catch {}
    if (tag && !seen.has(tag)) {
      seen.add(tag);
      tags.push(tag);
    }
    m = tagRegex.exec(listPage.body);
  }
  let best: SelfUpdateCandidate | null = null;
  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const exp = await httpGetString(
      `https://github.com/${ARKDOCK_REPO}/releases/expanded_assets/${encodeURIComponent(tag)}`,
      'text/html'
    );
    if (exp.code !== 200 || !exp.body) continue;
    const expectedPath = `/${ARKDOCK_REPO}/releases/download/${encodeURIComponent(tag)}/${ARKDOCK_HAP_NAME}`;
    if (!exp.body.toLowerCase().includes(ARKDOCK_HAP_NAME)) continue;
    const dlUrl = `https://github.com${expectedPath}`;
    const tagVer = extractVersionFromTag(tag);
    if (!tagVer) continue;
    let sha256 = manifestHint && manifestHint.downloadUrl === dlUrl ? manifestHint.sha256 : '';
    if (!sha256 && exp.body.toLowerCase().includes(`${ARKDOCK_HAP_NAME}.sha256`)) {
      const shaResp = await httpGetString(`${dlUrl}.sha256`, 'text/plain');
      if (shaResp.code === 200) sha256 = parseSha256Text(shaResp.body);
    }
    const versionCode = manifestHint && manifestHint.downloadUrl === dlUrl ? manifestHint.versionCode : 0;
    const version = manifestHint && manifestHint.downloadUrl === dlUrl && manifestHint.version &&
      (!isPrereleaseVersion(tagVer) || isPrereleaseVersion(manifestHint.version))
      ? manifestHint.version
      : tagVer;
    const cand: SelfUpdateCandidate = { version, versionCode, releaseTag: tag, downloadUrl: dlUrl, sha256, sizeLabel: '--' };
    if (!best || isCandidateNewer(cand, best)) {
      best = cand;
    }
  }
  return best;
}

function isCandidateNewer(a: SelfUpdateCandidate, b: SelfUpdateCandidate): boolean {
  if (a.versionCode > 0 && b.versionCode > 0 && a.versionCode !== b.versionCode) {
    return a.versionCode > b.versionCode;
  }
  return compareVersions(a.version, b.version) > 0;
}

function inferInstalledEffectiveVersion(curName: string, curCode: number): string {
  const clean = normalizeVersionStr(curName || '2.0.0');
  if (curCode <= 0 || isPrereleaseVersion(clean)) {
    return clean;
  }
  const m = /^(\d+)\.(\d+)\.(\d+)$/.exec(clean);
  if (!m) {
    return clean;
  }
  const base = Number(m[1]) * 1000000 + Number(m[2]) * 10000 + Number(m[3]) * 100;
  const delta = curCode - base;
  // HarmonyOS app.json5 不支持在 versionName 中写 -rc.N，以 major*1e6+minor*1e4+patch*100+N 编码 rc.N
  if (delta >= 1 && delta < 99) {
    return `${clean}-rc.${delta}`;
  }
  return clean;
}

export function isSelfUpdateNewer(best: SelfUpdateCandidate, currentVersion: string, currentVersionCode: number = 0): boolean {
  if (best.versionCode > 0 && currentVersionCode > 0) {
    return best.versionCode > currentVersionCode;
  }
  const effectiveCur = inferInstalledEffectiveVersion(currentVersion, currentVersionCode);
  return compareVersions(best.version, effectiveCur) > 0;
}

async function fetchReleaseManifestByTag(tag: string): Promise<SelfUpdateCandidate | null> {
  const clean = tag.trim();
  if (!clean || clean.includes('/') || clean.includes('..') || clean.includes('?') || clean.includes('#')) {
    return null;
  }
  const url = `https://github.com/${ARKDOCK_REPO}/releases/download/${encodeURIComponent(clean)}/latest.json`;
  const resp = await httpGetString(url, 'application/json');
  return resp.code === 200 ? parseArkDockPreviewManifest(resp.body) : null;
}

export async function checkArkDockSelfUpdate(
  currentVersion: string,
  currentVersionCode: number = 0
): Promise<SelfUpdateCheckResult> {
  const cur = normalizeVersionStr(currentVersion || '2.0.0');
  const displayCur = inferInstalledEffectiveVersion(cur, currentVersionCode);
  const responses: Array<HttpGetResult> = await Promise.all([
    httpGetString(ARKDOCK_LATEST_MANIFEST_URL, 'application/json'),
    httpGetString(`https://api.github.com/repos/${ARKDOCK_REPO}/releases?per_page=8`, 'application/vnd.github+json')
  ]);
  const manifestResp = responses[0];
  const apiResp = responses[1];
  const manifestCand = manifestResp.code === 200 ? parseArkDockPreviewManifest(manifestResp.body) : null;
  let ghCand = apiResp.code === 200 ? parseArkDockGitHubReleases(apiResp.body, manifestCand) : null;
  if (!ghCand) {
    ghCand = await fetchReleaseFromGitHubWeb(manifestCand);
  }
  if (ghCand && (ghCand.versionCode <= 0 || ghCand.sha256.length !== 64) && ghCand.releaseTag) {
    const tagManifest = await fetchReleaseManifestByTag(ghCand.releaseTag);
    if (tagManifest && tagManifest.downloadUrl === ghCand.downloadUrl) {
      ghCand = {
        version: tagManifest.version || ghCand.version,
        versionCode: tagManifest.versionCode > 0 ? tagManifest.versionCode : ghCand.versionCode,
        releaseTag: ghCand.releaseTag,
        downloadUrl: ghCand.downloadUrl,
        sha256: tagManifest.sha256 || ghCand.sha256,
        sizeLabel: ghCand.sizeLabel !== '--' ? ghCand.sizeLabel : tagManifest.sizeLabel
      };
    }
  }
  let best: SelfUpdateCandidate | null = ghCand;
  if (manifestCand && (!best || isCandidateNewer(manifestCand, best))) {
    best = manifestCand;
  }
  if (!best) {
    return {
      status: 'error',
      currentVersion: displayCur,
      latestVersion: '',
      releaseTag: '',
      downloadUrl: '',
      sha256: '',
      sizeLabel: '',
      message: '无法连接 GitHub 获取 ArkDock 发布信息，请检查网络或稍后重试'
    };
  }
  if (isSelfUpdateNewer(best, cur, currentVersionCode)) {
    return {
      status: 'available',
      currentVersion: displayCur,
      latestVersion: best.version,
      releaseTag: best.releaseTag,
      downloadUrl: best.downloadUrl,
      sha256: best.sha256,
      sizeLabel: best.sizeLabel,
      message: `发现 ArkDock 新版本 v${best.version}（${best.releaseTag}）`
    };
  }
  return {
    status: 'up_to_date',
    currentVersion: displayCur,
    latestVersion: best.version,
    releaseTag: best.releaseTag,
    downloadUrl: best.downloadUrl,
    sha256: best.sha256,
    sizeLabel: best.sizeLabel,
    message: `当前已是最新版本 v${displayCur}（GitHub 最新 ${best.releaseTag}）`
  };
}

export async function downloadArkDockSelfUpdate(
  downloadUrl: string,
  expectedSha256: string,
  latestVersion: string,
  filesDir: string,
  onProgress?: (p: HapDownloadProgress) => void
): Promise<SelfUpdateDownloadResult> {
  if (!filesDir || !isTrustedArkDockHapUrl(downloadUrl)) {
    return { ok: false, guide: null, error: '无效的 ArkDock 更新包地址或沙箱未就绪' };
  }
  const recvDir = `${filesDir}/received_haps`;
  try { if (!fs.accessSync(recvDir)) fs.mkdirSync(recvDir); } catch {}
  const safeVer = latestVersion.replace(/[^a-zA-Z0-9._-]/g, '_') || 'latest';
  const destPath = `${recvDir}/arkdock_self_${safeVer}.hap`;
  const dl = await SourceUpdater.downloadHap(downloadUrl, destPath, onProgress);
  if (!dl.ok) {
    return { ok: false, guide: null, error: dl.error || '下载 ArkDock 更新包失败' };
  }
  if (expectedSha256.length === 64) {
    const actualSha = await computeFileSha256Hex(destPath);
    if (!LanPairCrypto.constantTimeEqual(actualSha.toLowerCase(), expectedSha256.toLowerCase())) {
      try { fs.unlinkSync(destPath); } catch {}
      return { ok: false, guide: null, error: 'GitHub 更新包 SHA-256 校验不匹配，已取消安装' };
    }
  }
  const meta = CoreBridge.inspectHap(destPath);
  const resolvedVer = (meta.ok && meta.versionName ? meta.versionName : latestVersion) || latestVersion;
  if (ArkDockDb.isReady()) {
    await ArkDockDb.addLocalSignHistory({
      id: 0,
      hapPath: destPath,
      appName: '方舟坞 ArkDock',
      originalBundleName: 'dev.arkdock.app',
      signedBundleName: 'dev.arkdock.app',
      version: resolvedVer,
      aclRiskLevel: meta.ok ? meta.aclRiskLevel : 'safe',
      autoAclJson: JSON.stringify(meta.ok ? meta.autoAclPermissions : []),
      abcPatchedHits: 0,
      signedAt: Date.now(),
      status: 'GitHub 更新 · 待安装'
    });
  }
  return {
    ok: true,
    error: '',
    guide: {
      localPath: destPath,
      displayName: '方舟坞 ArkDock',
      bundleName: 'dev.arkdock.app',
      targetBundleName: 'dev.arkdock.app',
      versionName: resolvedVer,
      sizeLabel: `${(dl.bytes / (1024 * 1024)).toFixed(1)} MB`,
      isSelfUpdate: true,
      sourceLabel: 'GitHub 官方更新'
    }
  };
}
