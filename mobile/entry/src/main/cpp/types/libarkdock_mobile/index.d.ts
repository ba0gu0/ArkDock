export interface HdcScanResult {
  found: boolean;
  port: number;
  elapsedMs: number;
}

export interface HapMetaResult {
  ok: boolean;
  bundleName: string;
  versionName: string;
  versionCode: number;
  minApiVersion: number;
  isDebugBuild: boolean;
  hasNativeSo: boolean;
  nativeLibCount: number;
  fileSizeBytes: number;
  requestPermissions: Array<string>;
  autoAclPermissions: Array<string>;
  restrictedPermissions: Array<string>;
  aclRiskLevel: string;
  suggestedCoexistBundle: string;
  error: string;
}

export interface HapRewriteResult {
  ok: boolean;
  oldBundleName: string;
  newBundleName: string;
  abcPatchedFiles: number;
  abcPatchedHits: number;
  textPatchedFiles: number;
  textPatchedHits: number;
  unpatchedBinaryHits: Array<string>;
  outputBytes: number;
  error: string;
}

export const classifyRenewTrack: (realName: boolean, validDays: number) => 'long_365' | 'short_14';
export const scanLoopbackHdc: (startPort: number, endPort: number) => HdcScanResult;
export const probeLoopbackHdc: (port: number) => boolean;
export const suggestCoexistBundleName: (origBundleName: string) => string;
export const inspectHap: (hapPath: string) => HapMetaResult;
export const rewriteHapBundle: (inputHapPath: string, outputHapPath: string, newBundleName: string) => HapRewriteResult;
export const compareVersions: (a: string, b: string) => number;
export const isPrereleaseVersion: (ver: string) => boolean;
export const matchesExpectedHapVersion: (hapVer: string, expectedVer: string) => boolean;
export const evaluateReleaseJson: (requestJson: string) => string;
