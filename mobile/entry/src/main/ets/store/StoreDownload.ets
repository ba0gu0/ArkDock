import { StoreApp } from '../model/UiModels';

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
