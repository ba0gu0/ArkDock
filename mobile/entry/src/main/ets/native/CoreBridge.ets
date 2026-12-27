import arkdockNative from 'libarkdock_mobile.so';
import type { HapMetaResult, HapRewriteResult, HdcScanResult } from 'libarkdock_mobile.so';
import {
  compareVersions,
  isNewerVersion,
  isPrereleaseVersion,
  matchesExpectedHapVersion,
  normalizeVersionStr
} from '../utils/VersionUtil';

export type { HapMetaResult, HapRewriteResult, HdcScanResult };

export interface ReleaseAssetEvalInput {
  name: string;
  url: string;
  sizeBytes?: number;
  keyHint?: string;
}

export interface ReleaseCandidateEvalInput {
  tag: string;
  prerelease?: boolean;
  draft?: boolean;
  assets: Array<ReleaseAssetEvalInput>;
}

export interface ReleaseEvalRequest {
  installedVersion?: string;
  catalogVersion?: string;
  tagHint?: string;
  patternHint?: string;
  upstreamLatestHint?: string;
  allowPrerelease?: boolean;
  rejectAmbiguousTie?: boolean;
  releases: Array<ReleaseCandidateEvalInput>;
}

export interface ReleaseEvalDecision {
  ok: boolean;
  allowPrerelease: boolean;
  latestVersion: string;
  downloadUrl: string;
  assetName: string;
  sizeBytes: number;
  bestScore: number;
  hasUpdate: boolean;
  upstreamVersionNoHap: string;
  status: string;
  error: string;
}

function scoreAssetFallback(name: string, keyHint: string = ''): number {
  const clean = (name || '').split(/[?#]/)[0].toLowerCase();
  const isHap = clean.endsWith('.hap');
  const isHsp = clean.endsWith('.hsp');
  const isHar = clean.endsWith('.har');
  const isApp = clean.endsWith('.app');
  if (!isHap && !isHsp && !isHar && !isApp) return -1000;
  if (/(?:x86|armeabi|arm32|simulator|emulator)/.test(clean)) return -1000;
  let score = 10;
  const kl = (keyHint || '').toLowerCase();
  if (kl.includes('ohos') || kl.includes('harmony') || kl === 'mobile') score += 50;
  if (isHap) score += 20;
  else if (isHsp) score += 14;
  else if (isHar) score += 12;
  if (clean.includes('ohos') || clean.includes('harmony')) score += 40;
  if (clean.includes('unsigned')) score += 16;
  if (clean.includes('arm64') || clean.includes('aarch64')) score += 10;
  if (!clean.includes('debug')) score += 4;
  return score;
}

interface FallbackReleasePick {
  version: string;
  asset: ReleaseAssetEvalInput;
  score: number;
}

function evaluateReleaseFallback(req: ReleaseEvalRequest): ReleaseEvalDecision {
  const installed = normalizeVersionStr(req.installedVersion || '');
  const allowPre = req.allowPrerelease !== undefined
    ? Boolean(req.allowPrerelease)
    : (isPrereleaseVersion(req.installedVersion || '') ||
      isPrereleaseVersion(req.catalogVersion || '') ||
      isPrereleaseVersion(req.tagHint || ''));
  let highestUpstream = '';
  const considerUp = (ver: string, isPre: boolean): void => {
    const nv = normalizeVersionStr(ver);
    if (!nv || !/^\d/.test(nv)) return;
    if (!allowPre && (isPre || isPrereleaseVersion(nv))) return;
    if (!highestUpstream || compareVersions(nv, highestUpstream) > 0) highestUpstream = nv;
  };
  if (req.upstreamLatestHint) considerUp(req.upstreamLatestHint, isPrereleaseVersion(req.upstreamLatestHint));
  let bestStable: FallbackReleasePick | null = null;
  let bestAny: FallbackReleasePick | null = null;
  let sawAmbiguous = false;
  for (let i = 0; i < req.releases.length; i++) {
    const rel = req.releases[i];
    if (!rel || rel.draft) continue;
    const nv = normalizeVersionStr(rel.tag || '');
    if (!nv || !/^\d/.test(nv)) continue;
    const isPre = Boolean(rel.prerelease) || isPrereleaseVersion(nv);
    considerUp(nv, isPre);
    let topScore = -1000;
    let tied = false;
    let topAsset: ReleaseAssetEvalInput | null = null;
    for (let j = 0; j < rel.assets.length; j++) {
      const a = rel.assets[j];
      if (!a || !a.name || !a.url) continue;
      const sc = scoreAssetFallback(a.name, a.keyHint || '');
      if (sc <= 0) continue;
      if (!topAsset || sc > topScore) { topAsset = a; topScore = sc; tied = false; }
      else if (sc === topScore) tied = true;
    }
    if (!topAsset) continue;
    if (req.rejectAmbiguousTie && tied) { sawAmbiguous = true; continue; }
    if (!isPre && (!bestStable || compareVersions(nv, bestStable.version) > 0)) {
      bestStable = { version: nv, asset: topAsset, score: topScore };
    }
    if (!bestAny || compareVersions(nv, bestAny.version) > 0) {
      bestAny = { version: nv, asset: topAsset, score: topScore };
    }
  }
  const chosen = allowPre ? bestAny : (bestStable || bestAny);
  if (!chosen) {
    return {
      ok: false, allowPrerelease: allowPre, latestVersion: '', downloadUrl: '', assetName: '',
      sizeBytes: 0, bestScore: 0, hasUpdate: false, upstreamVersionNoHap: highestUpstream,
      status: 'unavailable', error: sawAmbiguous ? '存在多个安装包，请在电脑端选择' : '最近发布中未提供适用的 HAP'
    };
  }
  const hasUpdate = installed ? isNewerVersion(chosen.version, installed) : true;
  let upstreamNoHap = '';
  if (highestUpstream && isNewerVersion(highestUpstream, chosen.version) &&
    (!installed || isNewerVersion(highestUpstream, installed))) {
    const plusIdx = highestUpstream.indexOf('+');
    upstreamNoHap = plusIdx >= 0 ? highestUpstream.substring(0, plusIdx) : highestUpstream;
  }
  const status = hasUpdate ? 'update_available'
    : (upstreamNoHap ? 'upstream_no_hap'
      : (installed && compareVersions(chosen.version, installed) < 0 ? 'local_newer' : 'up_to_date'));
  return {
    ok: true, allowPrerelease: allowPre, latestVersion: chosen.version, downloadUrl: chosen.asset.url,
    assetName: chosen.asset.name, sizeBytes: chosen.asset.sizeBytes || 0, bestScore: chosen.score,
    hasUpdate, upstreamVersionNoHap: upstreamNoHap, status, error: ''
  };
}

/**
 * ArkTS 强类型桥接层：统一调用 libarkdock_mobile.so（C++17 Core 引擎）
 */
export class CoreBridge {
  static compareVersions(a: string, b: string): number {
    try {
      return arkdockNative.compareVersions(a, b);
    } catch {
      return compareVersions(a, b);
    }
  }

  static isPrereleaseVersion(ver: string): boolean {
    try {
      return arkdockNative.isPrereleaseVersion(ver);
    } catch {
      return isPrereleaseVersion(ver);
    }
  }

  static matchesExpectedHapVersion(hapVer: string, expectedVer: string): boolean {
    try {
      return arkdockNative.matchesExpectedHapVersion(hapVer, expectedVer);
    } catch {
      return matchesExpectedHapVersion(hapVer, expectedVer);
    }
  }

  static evaluateRelease(req: ReleaseEvalRequest): ReleaseEvalDecision {
    try {
      const raw = arkdockNative.evaluateReleaseJson(JSON.stringify(req));
      if (raw && raw.startsWith('{')) {
        return JSON.parse(raw) as ReleaseEvalDecision;
      }
    } catch {
      // 主机端离线单测无 .so 时回退到等语义 ArkTS 实现
    }
    return evaluateReleaseFallback(req);
  }

  static classifyRenewTrack(realName: boolean, validDays: number): 'long_365' | 'short_14' {
    try {
      return arkdockNative.classifyRenewTrack(realName, validDays);
    } catch {
      return realName && validDays > 30 ? 'long_365' : 'short_14';
    }
  }

  static scanLoopbackHdc(startPort: number = 30000, endPort: number = 49999): HdcScanResult {
    try {
      return arkdockNative.scanLoopbackHdc(startPort, endPort);
    } catch {
      return { found: false, port: 0, elapsedMs: 0 };
    }
  }

  static probeLoopbackHdc(port: number): boolean {
    try {
      return arkdockNative.probeLoopbackHdc(port);
    } catch {
      return false;
    }
  }

  static suggestCoexistBundleName(origBundleName: string): string {
    try {
      return arkdockNative.suggestCoexistBundleName(origBundleName);
    } catch {
      if (!origBundleName) {
        return '';
      }
      const chars: Array<string> = origBundleName.split('');
      for (let i = chars.length - 1; i >= 0; i--) {
        const code = chars[i].charCodeAt(0);
        if (code >= 97 && code <= 122) {
          chars[i] = String.fromCharCode(code === 122 ? 97 : code + 1);
          return chars.join('');
        }
        if (code >= 48 && code <= 57) {
          chars[i] = String.fromCharCode(code === 57 ? 49 : code + 1);
          return chars.join('');
        }
      }
      return `${origBundleName}.ak`;
    }
  }

  static inspectHap(hapPath: string): HapMetaResult {
    try {
      return arkdockNative.inspectHap(hapPath);
    } catch {
      return {
        ok: false,
        bundleName: '',
        versionName: '',
        versionCode: 0,
        minApiVersion: 0,
        isDebugBuild: false,
        hasNativeSo: false,
        nativeLibCount: 0,
        fileSizeBytes: 0,
        requestPermissions: [],
        autoAclPermissions: [],
        restrictedPermissions: [],
        aclRiskLevel: 'safe',
        suggestedCoexistBundle: '',
        error: 'native bridge unavailable'
      };
    }
  }

  static rewriteHapBundle(inputHapPath: string, outputHapPath: string, newBundleName: string): HapRewriteResult {
    try {
      return arkdockNative.rewriteHapBundle(inputHapPath, outputHapPath, newBundleName);
    } catch {
      return {
        ok: false,
        oldBundleName: '',
        newBundleName,
        abcPatchedFiles: 0,
        abcPatchedHits: 0,
        textPatchedFiles: 0,
        textPatchedHits: 0,
        unpatchedBinaryHits: [],
        outputBytes: 0,
        error: 'native rewrite bridge unavailable'
      };
    }
  }
}
