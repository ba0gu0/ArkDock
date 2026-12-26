import { StoreApp } from '../model/UiModels';
import { CoreBridge } from '../native/CoreBridge';
import { isPrereleaseVersion } from '../utils/VersionUtil';
import { isVersion } from './StoreRelease';

// An update is bound to the checked release, even if the catalog has an older local URL.
export function storeDownloadUrl(app: StoreApp): string {
  const url = (app.hasUpdate ? app.checkedUrl : app.downloadUrl)?.trim() || '';
  return url.startsWith('https://') || url.startsWith('http://') ? url : '';
}

export function matchesStoreSelection(app: StoreApp, catalog: StoreApp[]): boolean {
  if (!app.hasUpdate) return true;
  if (!storeDownloadUrl(app) || !app.checkedVersion) return false;
  return catalog.some((entry: StoreApp) => entry.id === app.id && entry.repoId === app.repoId &&
    entry.bundleName === app.bundleName && Boolean(entry.hasUpdate) &&
    entry.checkedVersion === app.checkedVersion && entry.checkedUrl === app.checkedUrl &&
    entry.installedVersion === app.installedVersion);
}

export function isDownloadedUpdateCompatible(
  metaBundle: string,
  metaVersion: string,
  app: StoreApp,
  downloadUrl: string
): boolean {
  if (!app.hasUpdate) return true;
  if (metaBundle !== app.bundleName || !app.checkedVersion || !isVersion(metaVersion, false)) {
    return false;
  }
  const installed = (app.installedVersion || '').trim();
  const cmpInstalled = isVersion(installed, false)
    ? CoreBridge.compareVersions(metaVersion, installed)
    : 1;
  if (cmpInstalled < 0) return false;
  if (cmpInstalled > 0 && CoreBridge.matchesExpectedHapVersion(metaVersion, app.checkedVersion)) {
    return true;
  }
  // 开源鸿蒙预发布版（如 OpenUU v0.13.0-exp.6）常见上游未同步递增 app.json5 versionName：
  // 只要下载链接锁定目标标签、包名完全一致且包内版本不低于本机已装版本，允许按包名更新。
  const wantClean = app.checkedVersion.replace(/^[vV]/, '').toLowerCase();
  return isPrereleaseVersion(app.checkedVersion) &&
    wantClean.length > 0 &&
    downloadUrl.toLowerCase().includes(wantClean);
}
