import arkdockNative from 'libarkdock_mobile.so';
import type { HapMetaResult, HapRewriteResult, HdcScanResult } from 'libarkdock_mobile.so';

export type { HapMetaResult, HapRewriteResult, HdcScanResult };

/**
 * ArkTS 强类型桥接层：统一调用 libarkdock_mobile.so（C++17 Core 引擎）
 */
export class CoreBridge {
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
