import { fileUri, picker, fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';

export interface PickedHapFile {
  ok: boolean;
  sandboxPath: string;
  fileName: string;
  fileSize: number;
  error: string;
}

/**
 * 原生系统文件选择器：调用 @kit.CoreFileKit DocumentViewPicker 选取 .hap 并拷贝至应用沙箱
 */
export class HapPicker {
  static async pickHapToSandbox(ctx: common.Context, targetDir: string): Promise<PickedHapFile> {
    try {
      const viewPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['HarmonyOS 安装包|.hap'];
      const uris = await viewPicker.select(opts);
      if (!uris || uris.length === 0) {
        return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '已取消选择' };
      }
      const srcUri = uris[0];
      const rawName = decodeURIComponent(srcUri.substring(srcUri.lastIndexOf('/') + 1));
      const safeName = rawName.endsWith('.hap') ? rawName : `picked_${Date.now()}.hap`;
      const destDir = `${targetDir}/picked_haps`;
      try {
        fs.mkdirSync(destDir);
      } catch {
        // 目录已存在时忽略
      }
      const destPath = `${destDir}/${safeName}`;
      const srcFile = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
      const dstFile = fs.openSync(destPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      let totalBytes = 0;
      try {
        const chunk = new ArrayBuffer(256 * 1024);
        let readLen = fs.readSync(srcFile.fd, chunk);
        while (readLen > 0) {
          fs.writeSync(dstFile.fd, chunk, { length: readLen });
          totalBytes += readLen;
          readLen = fs.readSync(srcFile.fd, chunk);
        }
      } finally {
        fs.closeSync(srcFile);
        fs.closeSync(dstFile);
      }
      return { ok: true, sandboxPath: destPath, fileName: safeName, fileSize: totalBytes, error: '' };
    } catch (e) {
      return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: String(e) };
    }
  }

  static async pickArksyncToSandbox(ctx: common.Context, targetDir: string): Promise<PickedHapFile> {
    try {
      const viewPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['ArkDock 凭据包|.arksync'];
      const uris = await viewPicker.select(opts);
      if (!uris || uris.length === 0) {
        return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '已取消选择' };
      }
      const srcUri = uris[0];
      const rawName = decodeURIComponent(srcUri.substring(srcUri.lastIndexOf('/') + 1));
      const safeName = rawName.endsWith('.arksync') ? rawName : `imported_${Date.now()}.arksync`;
      const destDir = `${targetDir}/arksync_imports`;
      try {
        fs.mkdirSync(destDir);
      } catch {
        // 目录已存在时忽略
      }
      const destPath = `${destDir}/${safeName}`;
      const srcFile = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
      const dstFile = fs.openSync(destPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      let totalBytes = 0;
      try {
        const chunk = new ArrayBuffer(64 * 1024);
        let readLen = fs.readSync(srcFile.fd, chunk);
        while (readLen > 0) {
          fs.writeSync(dstFile.fd, chunk, { length: readLen });
          totalBytes += readLen;
          readLen = fs.readSync(srcFile.fd, chunk);
        }
      } finally {
        fs.closeSync(srcFile);
        fs.closeSync(dstFile);
      }
      return { ok: true, sandboxPath: destPath, fileName: safeName, fileSize: totalBytes, error: '' };
    } catch (e) {
      return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: String(e) };
    }
  }

  static async pickJsonToSandbox(ctx: common.Context, targetDir: string): Promise<PickedHapFile> {
    try {
      const viewPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['JSON 软件源|.json'];
      const uris = await viewPicker.select(opts);
      if (!uris || uris.length === 0) {
        return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '已取消选择' };
      }
      const srcUri = uris[0];
      const rawName = decodeURIComponent(srcUri.substring(srcUri.lastIndexOf('/') + 1));
      const safeName = rawName.endsWith('.json') ? rawName : `source_${Date.now()}.json`;
      const destDir = `${targetDir}/local_repos`;
      try {
        fs.mkdirSync(destDir);
      } catch {
        // 目录已存在时忽略
      }
      const destPath = `${destDir}/${safeName}`;
      const srcFile = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
      const dstFile = fs.openSync(destPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      let totalBytes = 0;
      try {
        const chunk = new ArrayBuffer(64 * 1024);
        let readLen = fs.readSync(srcFile.fd, chunk);
        while (readLen > 0) {
          fs.writeSync(dstFile.fd, chunk, { length: readLen });
          totalBytes += readLen;
          readLen = fs.readSync(srcFile.fd, chunk);
        }
      } finally {
        fs.closeSync(srcFile);
        fs.closeSync(dstFile);
      }
      return { ok: true, sandboxPath: destPath, fileName: safeName, fileSize: totalBytes, error: '' };
    } catch (e) {
      return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: String(e) };
    }
  }

  static async exportFileWithPicker(ctx: common.Context, sourcePath: string, suggestedName: string): Promise<PickedHapFile> {
    try {
      if (!sourcePath || !fs.accessSync(sourcePath)) {
        return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '本机尚未生成可导出的 .p12 私钥文件' };
      }
      const viewPicker = new picker.DocumentViewPicker(ctx);
      const saveOpts = new picker.DocumentSaveOptions();
      saveOpts.newFileNames = [suggestedName];
      const uris = await viewPicker.save(saveOpts);
      if (!uris || uris.length === 0) {
        return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '已取消导出' };
      }
      const dstUri = uris[0];
      const srcFile = fs.openSync(sourcePath, fs.OpenMode.READ_ONLY);
      const dstFile = fs.openSync(dstUri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      let totalBytes = 0;
      try {
        const chunk = new ArrayBuffer(64 * 1024);
        let readLen = fs.readSync(srcFile.fd, chunk);
        while (readLen > 0) {
          fs.writeSync(dstFile.fd, chunk, { length: readLen });
          totalBytes += readLen;
          readLen = fs.readSync(srcFile.fd, chunk);
        }
      } finally {
        fs.closeSync(srcFile);
        fs.closeSync(dstFile);
      }
      return { ok: true, sandboxPath: dstUri, fileName: suggestedName, fileSize: totalBytes, error: '' };
    } catch (e) {
      return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: String(e) };
    }
  }

  static async shareHapFile(
    ctx: common.UIAbilityContext | undefined,
    filePath: string,
    displayTitle?: string
  ): Promise<PickedHapFile> {
    if (!ctx) {
      return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '应用上下文未就绪' };
    }
    const cleanPath = (filePath || '').trim();
    try {
      if (!cleanPath || !fs.accessSync(cleanPath)) {
        return { ok: false, sandboxPath: '', fileName: '', fileSize: 0, error: '安装包文件不存在或已被清理' };
      }
      const stat = fs.statSync(cleanPath);
      const rawName = cleanPath.substring(cleanPath.lastIndexOf('/') + 1) || 'app.hap';
      const title = (displayTitle && displayTitle.trim().length > 0) ? displayTitle.trim() : rawName;
      const uri = fileUri.getUriFromPath(cleanPath);
      const shareData = new systemShare.SharedData({
        utd: utd.UniformDataType.OPENHARMONY_HAP,
        uri,
        title,
        description: `HarmonyOS 安装包 (${(stat.size / (1024 * 1024)).toFixed(1)} MB)`,
        label: 'FILE'
      });
      const controller = new systemShare.ShareController(shareData);
      await controller.show(ctx, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
      return { ok: true, sandboxPath: cleanPath, fileName: rawName, fileSize: stat.size, error: '' };
    } catch (e) {
      return { ok: false, sandboxPath: cleanPath, fileName: '', fileSize: 0, error: String(e) };
    }
  }
}
