import { fileIo as fs } from '@kit.CoreFileKit';
import { SandboxCacheStats } from '../model/UiModels';
import { clearMemoryReadmeCache } from '../services/ReadmeService';

export class CacheManager {
  static formatBytes(bytes: number): string {
    if (bytes <= 0) {
      return '0 KB';
    }
    if (bytes < 1024 * 1024) {
      return `${Math.max(1, Math.round(bytes / 1024))} KB`;
    }
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  }

  private static isCacheFile(name: string): boolean {
    const low = name.toLowerCase();
    return low.endsWith('.hap') || low.endsWith('.arksync');
  }

  private static scanDirBytes(dirPath: string): Array<number> {
    let count = 0;
    let bytes = 0;
    try {
      if (!fs.accessSync(dirPath)) {
        return [0, 0];
      }
      const names = fs.listFileSync(dirPath);
      for (let i = 0; i < names.length; i++) {
        const full = `${dirPath}/${names[i]}`;
        try {
          const st = fs.statSync(full);
          if (st.isFile()) {
            count += 1;
            bytes += st.size;
          }
        } catch {
          // 忽略单个文件读取异常
        }
      }
    } catch {
      // 目录不存在
    }
    return [count, bytes];
  }

  static getCacheStats(filesDir: string): SandboxCacheStats {
    if (!filesDir) {
      return { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
    }
    let fileCount = 0;
    let totalBytes = 0;
    try {
      const rootNames = fs.listFileSync(filesDir);
      for (let i = 0; i < rootNames.length; i++) {
        const name = rootNames[i];
        if (!CacheManager.isCacheFile(name)) {
          continue;
        }
        try {
          const st = fs.statSync(`${filesDir}/${name}`);
          if (st.isFile()) {
            fileCount += 1;
            totalBytes += st.size;
          }
        } catch {
          // 忽略
        }
      }
    } catch {
      // 忽略
    }
    const subDirs = [
      `${filesDir}/picked_haps`,
      `${filesDir}/received_haps`,
      `${filesDir}/arksync_imports`,
      `${filesDir}/readme_cache`
    ];
    for (let i = 0; i < subDirs.length; i++) {
      const res = CacheManager.scanDirBytes(subDirs[i]);
      fileCount += res[0];
      totalBytes += res[1];
    }
    return {
      fileCount,
      totalBytes,
      totalLabel: CacheManager.formatBytes(totalBytes)
    };
  }

  static clearCache(filesDir: string): SandboxCacheStats {
    if (!filesDir) {
      return { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
    }
    let removedCount = 0;
    let removedBytes = 0;
    try {
      const rootNames = fs.listFileSync(filesDir);
      for (let i = 0; i < rootNames.length; i++) {
        const name = rootNames[i];
        if (!CacheManager.isCacheFile(name)) {
          continue;
        }
        const full = `${filesDir}/${name}`;
        try {
          const st = fs.statSync(full);
          if (st.isFile()) {
            fs.unlinkSync(full);
            removedCount += 1;
            removedBytes += st.size;
          }
        } catch {
          // 忽略
        }
      }
    } catch {
      // 忽略
    }
    const subDirs = [
      `${filesDir}/picked_haps`,
      `${filesDir}/received_haps`,
      `${filesDir}/arksync_imports`,
      `${filesDir}/readme_cache`
    ];
    for (let i = 0; i < subDirs.length; i++) {
      const dir = subDirs[i];
      try {
        if (!fs.accessSync(dir)) {
          continue;
        }
        const names = fs.listFileSync(dir);
        for (let j = 0; j < names.length; j++) {
          const full = `${dir}/${names[j]}`;
          try {
            const st = fs.statSync(full);
            if (st.isFile()) {
              fs.unlinkSync(full);
              removedCount += 1;
              removedBytes += st.size;
            }
          } catch {
            // 忽略
          }
        }
      } catch {
        // 忽略
      }
    }
    clearMemoryReadmeCache();
    return {
      fileCount: removedCount,
      totalBytes: removedBytes,
      totalLabel: CacheManager.formatBytes(removedBytes)
    };
  }
}
