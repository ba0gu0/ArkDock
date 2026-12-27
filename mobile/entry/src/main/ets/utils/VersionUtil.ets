interface PreIdent {
  isNum: boolean;
  numVal: number;
  textVal: string;
}

interface ParsedVersion {
  core: Array<number>;
  prerelease: Array<PreIdent>;
  hasDigits: boolean;
}

const PRE_STAGE_RANK: Record<string, number> = {
  'dev': 0,
  'nightly': 0,
  'snapshot': 0,
  'canary': 0,
  'alpha': 1,
  'a': 1,
  'beta': 2,
  'b': 2,
  'pre': 3,
  'preview': 3,
  'rc': 4
};

export function normalizeVersionStr(ver: string): string {
  return (ver || '').trim().replace(/^[vV]/, '');
}

function isAsciiDigit(ch: string): boolean {
  const code = ch.charCodeAt(0);
  return code >= 48 && code <= 57;
}

function pushPreTokens(raw: string, out: Array<PreIdent>): void {
  const parts = raw.split(/[._-]/);
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    if (!part) {
      continue;
    }
    let cur = '';
    let curIsDigit = false;
    let hasCur = false;
    for (let j = 0; j < part.length; j++) {
      const ch = part.charAt(j);
      const isD = isAsciiDigit(ch);
      if (hasCur && curIsDigit !== isD) {
        out.push({
          isNum: curIsDigit,
          numVal: curIsDigit ? (Number(cur) || 0) : 0,
          textVal: curIsDigit ? '' : cur.toLowerCase()
        });
        cur = '';
      }
      cur += ch;
      curIsDigit = isD;
      hasCur = true;
    }
    if (hasCur && cur.length > 0) {
      out.push({
        isNum: curIsDigit,
        numVal: curIsDigit ? (Number(cur) || 0) : 0,
        textVal: curIsDigit ? '' : cur.toLowerCase()
      });
    }
  }
}

function parseSemver(ver: string): ParsedVersion {
  const normalized = normalizeVersionStr(ver);
  const plusIdx = normalized.indexOf('+');
  const withoutBuild = (plusIdx >= 0 ? normalized.substring(0, plusIdx) : normalized).trim();
  const dashIdx = withoutBuild.indexOf('-');
  const mainPart = dashIdx >= 0 ? withoutBuild.substring(0, dashIdx) : withoutBuild;
  const dashPre = dashIdx >= 0 ? withoutBuild.substring(dashIdx + 1) : '';

  const core: Array<number> = [];
  let inlinePre = '';
  let hasDigits = false;
  const segs = mainPart.split('.');
  for (let i = 0; i < segs.length; i++) {
    const seg = segs[i];
    let digitEnd = 0;
    while (digitEnd < seg.length && isAsciiDigit(seg.charAt(digitEnd))) {
      digitEnd += 1;
    }
    if (digitEnd > 0) {
      hasDigits = true;
      core.push(Number(seg.substring(0, digitEnd)) || 0);
    }
    const rest = seg.substring(digitEnd);
    if (rest.length > 0) {
      inlinePre = inlinePre.length > 0 ? `${inlinePre}.${rest}` : rest;
    }
  }

  const prerelease: Array<PreIdent> = [];
  if (inlinePre.length > 0) {
    pushPreTokens(inlinePre, prerelease);
  }
  if (dashPre.length > 0) {
    pushPreTokens(dashPre, prerelease);
  }
  return { core, prerelease, hasDigits };
}

function comparePreIdent(a: PreIdent, b: PreIdent): number {
  if (a.isNum && b.isNum) {
    return a.numVal === b.numVal ? 0 : (a.numVal > b.numVal ? 1 : -1);
  }
  if (a.isNum !== b.isNum) {
    return a.isNum ? -1 : 1;
  }
  const ra = PRE_STAGE_RANK[a.textVal];
  const rb = PRE_STAGE_RANK[b.textVal];
  if (ra !== undefined && rb !== undefined && ra !== rb) {
    return ra > rb ? 1 : -1;
  }
  if (a.textVal === b.textVal) {
    return 0;
  }
  return a.textVal > b.textVal ? 1 : -1;
}

export function compareVersions(a: string, b: string): number {
  const pa = parseSemver(a);
  const pb = parseSemver(b);
  const maxCore = Math.max(pa.core.length, pb.core.length);
  for (let i = 0; i < maxCore; i++) {
    const va = i < pa.core.length ? pa.core[i] : 0;
    const vb = i < pb.core.length ? pb.core[i] : 0;
    if (va !== vb) {
      return va > vb ? 1 : -1;
    }
  }
  const aStable = pa.prerelease.length === 0;
  const bStable = pb.prerelease.length === 0;
  if (aStable && bStable) {
    return 0;
  }
  if (aStable !== bStable) {
    return aStable ? 1 : -1;
  }
  const minPre = Math.min(pa.prerelease.length, pb.prerelease.length);
  for (let i = 0; i < minPre; i++) {
    const ord = comparePreIdent(pa.prerelease[i], pb.prerelease[i]);
    if (ord !== 0) {
      return ord;
    }
  }
  if (pa.prerelease.length === pb.prerelease.length) {
    return 0;
  }
  return pa.prerelease.length > pb.prerelease.length ? 1 : -1;
}

export function isPrereleaseVersion(ver: string): boolean {
  const parsed = parseSemver(ver);
  return parsed.hasDigits && parsed.prerelease.length > 0;
}

export function matchesExpectedHapVersion(hapVer: string, expectedVer: string): boolean {
  if (compareVersions(hapVer, expectedVer) === 0) {
    return true;
  }
  // 鸿蒙 app.json5 不允许 versionName 含 -rc.3 / -exp.6 等预发布后缀，允许纯数字核心段与预发布标签匹配
  if (isPrereleaseVersion(expectedVer) && !isPrereleaseVersion(hapVer)) {
    const pHap = parseSemver(hapVer);
    const pExp = parseSemver(expectedVer);
    if (!pHap.hasDigits || !pExp.hasDigits) {
      return false;
    }
    return compareVersions(pHap.core.join('.'), pExp.core.join('.')) === 0;
  }
  return false;
}

export function isNewerVersion(remoteVer: string, installedVer: string): boolean {
  const r = normalizeVersionStr(remoteVer);
  const l = normalizeVersionStr(installedVer);
  const rLower = r.toLowerCase();
  if (!r || !l || rLower === 'latest' || rLower === 'rolling' || rLower === l.toLowerCase()) {
    return false;
  }
  const pr = parseSemver(r);
  const pl = parseSemver(l);
  if (!pr.hasDigits || !pl.hasDigits) {
    return false;
  }
  return compareVersions(r, l) > 0;
}
