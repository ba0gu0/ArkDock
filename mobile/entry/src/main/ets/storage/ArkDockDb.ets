import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export const LEGACY_BUILTIN_REPO_URL = 'local://repo/default-source.json';
export const OFFICIAL_REMOTE_REPO_URL =
  'https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json';

export interface DbRepoRow {
  id: string;
  name: string;
  url: string;
  repoType: string;
  appCount: number;
  enabled: boolean;
  lastSyncedAt: number;
}

export interface DbStoreAppRow {
  id: string;
  repoId: string;
  name: string;
  bundleName: string;
  version: string;
  sizeLabel: string;
  category: string;
  description: string;
  iconUrl?: string;
  highlightsJson?: string;
  screenshotsJson?: string;
  downloadUrl: string;
  sourceType: string;
  updatedAt: number;
}

export interface DbManagedAppRow {
  bundleName: string;
  appName: string;
  version: string;
  originalBundleName: string;
  coexist: boolean;
  installedAt: number;
  expireAt: number;
  renewTrack: string;
  sourceRepo: string;
  lastStatus: string;
}

export interface DbLocalSignRecord {
  id: number;
  hapPath: string;
  appName: string;
  originalBundleName: string;
  signedBundleName: string;
  version: string;
  aclRiskLevel: string;
  autoAclJson: string;
  abcPatchedHits: number;
  signedAt: number;
  status: string;
}

const DB_CONFIG: relationalStore.StoreConfig = {
  name: 'arkdock_mobile.db',
  securityLevel: relationalStore.SecurityLevel.S1
};

export class ArkDockDb {
  private static store: relationalStore.RdbStore | null = null;
  private static initPromise: Promise<boolean> | null = null;

  static isReady(): boolean {
    return ArkDockDb.store !== null;
  }

  static async init(ctx: common.Context): Promise<boolean> {
    if (ArkDockDb.store !== null) {
      return true;
    }
    if (ArkDockDb.initPromise !== null) {
      return ArkDockDb.initPromise;
    }
    ArkDockDb.initPromise = ArkDockDb.doInit(ctx);
    const ok = await ArkDockDb.initPromise;
    if (!ok) {
      ArkDockDb.initPromise = null;
    }
    return ok;
  }

  private static async doInit(ctx: common.Context): Promise<boolean> {
    try {
      const rdb = await relationalStore.getRdbStore(ctx, DB_CONFIG);
      await rdb.executeSql('CREATE TABLE IF NOT EXISTS repos (id TEXT PRIMARY KEY, name TEXT NOT NULL, url TEXT NOT NULL, repo_type TEXT NOT NULL, app_count INTEGER NOT NULL, enabled INTEGER NOT NULL, last_synced_at INTEGER NOT NULL)');
      await rdb.executeSql('CREATE TABLE IF NOT EXISTS store_apps (id TEXT PRIMARY KEY, repo_id TEXT NOT NULL, name TEXT NOT NULL, bundle_name TEXT NOT NULL, version TEXT NOT NULL, size_label TEXT NOT NULL, category TEXT NOT NULL, description TEXT NOT NULL, icon_url TEXT NOT NULL DEFAULT \'\', highlights_json TEXT NOT NULL DEFAULT \'\', screenshots_json TEXT NOT NULL DEFAULT \'\', download_url TEXT NOT NULL, source_type TEXT NOT NULL, updated_at INTEGER NOT NULL)');
      try { await rdb.executeSql('ALTER TABLE store_apps ADD COLUMN icon_url TEXT NOT NULL DEFAULT \'\''); } catch { /* already migrated */ }
      try { await rdb.executeSql('ALTER TABLE store_apps ADD COLUMN highlights_json TEXT NOT NULL DEFAULT \'\''); } catch { /* already migrated */ }
      try { await rdb.executeSql('ALTER TABLE store_apps ADD COLUMN screenshots_json TEXT NOT NULL DEFAULT \'\''); } catch { /* already migrated */ }
      try {
        await rdb.executeSql(
          `UPDATE repos SET url = '${OFFICIAL_REMOTE_REPO_URL}' WHERE id = 'official-arkdock' AND url = '${LEGACY_BUILTIN_REPO_URL}'`
        );
      } catch { /* ignore migration error */ }
      await rdb.executeSql('CREATE TABLE IF NOT EXISTS managed_apps (bundle_name TEXT PRIMARY KEY, app_name TEXT NOT NULL, version TEXT NOT NULL, original_bundle_name TEXT NOT NULL, coexist INTEGER NOT NULL, installed_at INTEGER NOT NULL, expire_at INTEGER NOT NULL, renew_track TEXT NOT NULL, source_repo TEXT NOT NULL, last_status TEXT NOT NULL)');
      await rdb.executeSql('CREATE TABLE IF NOT EXISTS local_sign_history (id INTEGER PRIMARY KEY AUTOINCREMENT, hap_path TEXT NOT NULL, app_name TEXT NOT NULL, original_bundle_name TEXT NOT NULL, signed_bundle_name TEXT NOT NULL, version TEXT NOT NULL, acl_risk_level TEXT NOT NULL, auto_acl_json TEXT NOT NULL, abc_patched_hits INTEGER NOT NULL, signed_at INTEGER NOT NULL, status TEXT NOT NULL)');
      await rdb.executeSql('CREATE TABLE IF NOT EXISTS kv_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL)');
      ArkDockDb.store = rdb;
      await ArkDockDb.seedDefaultsIfEmpty();
      return true;
    } catch {
      return false;
    }
  }

  private static async seedDefaultsIfEmpty(): Promise<void> {
    const repos = await ArkDockDb.listRepos();
    if (repos.length > 0) {
      return;
    }
    const now = Date.now();
    await ArkDockDb.upsertRepo({
      id: 'official-arkdock',
      name: 'ArkDock 官方开源主源',
      url: OFFICIAL_REMOTE_REPO_URL,
      repoType: 'arkdock',
      appCount: 0,
      enabled: true,
      lastSyncedAt: now
    });
  }

  static async listRepos(): Promise<Array<DbRepoRow>> {
    if (!ArkDockDb.store) {
      return [];
    }
    const out: Array<DbRepoRow> = [];
    const predicates = new relationalStore.RdbPredicates('repos');
    predicates.orderByDesc('last_synced_at');
    let rs: relationalStore.ResultSet | null = null;
    try {
      rs = await ArkDockDb.store.query(predicates);
      while (rs.goToNextRow()) {
        out.push({
          id: rs.getString(rs.getColumnIndex('id')),
          name: rs.getString(rs.getColumnIndex('name')),
          url: rs.getString(rs.getColumnIndex('url')),
          repoType: rs.getString(rs.getColumnIndex('repo_type')),
          appCount: rs.getLong(rs.getColumnIndex('app_count')),
          enabled: rs.getLong(rs.getColumnIndex('enabled')) !== 0,
          lastSyncedAt: rs.getLong(rs.getColumnIndex('last_synced_at'))
        });
      }
    } catch (err) {
      console.error(`[ArkDockDb] listRepos failed: ${String(err)}`);
    } finally {
      if (rs !== null) {
        try { rs.close(); } catch { /* ignore */ }
      }
    }
    return out;
  }

  static async upsertRepo(repo: DbRepoRow): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = {
      id: repo.id,
      name: repo.name,
      url: repo.url,
      repo_type: repo.repoType,
      app_count: repo.appCount,
      enabled: repo.enabled ? 1 : 0,
      last_synced_at: repo.lastSyncedAt
    };
    try {
      await ArkDockDb.store.insert('repos', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    } catch (err) {
      console.error(`[ArkDockDb] upsertRepo failed: ${String(err)}`);
    }
  }

  static async deleteRepo(repoId: string): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    try {
      const pRepo = new relationalStore.RdbPredicates('repos');
      pRepo.equalTo('id', repoId);
      await ArkDockDb.store.delete(pRepo);
      const pApps = new relationalStore.RdbPredicates('store_apps');
      pApps.equalTo('repo_id', repoId);
      await ArkDockDb.store.delete(pApps);
    } catch (err) {
      console.error(`[ArkDockDb] deleteRepo failed: ${String(err)}`);
    }
  }

  static async listStoreApps(): Promise<Array<DbStoreAppRow>> {
    if (!ArkDockDb.store) {
      return [];
    }
    const out: Array<DbStoreAppRow> = [];
    const predicates = new relationalStore.RdbPredicates('store_apps');
    predicates.orderByDesc('updated_at');
    let rs: relationalStore.ResultSet | null = null;
    try {
      rs = await ArkDockDb.store.query(predicates);
      const idxIcon = rs.getColumnIndex('icon_url');
      const idxHighlights = rs.getColumnIndex('highlights_json');
      const idxScreenshots = rs.getColumnIndex('screenshots_json');
      while (rs.goToNextRow()) {
        const repoId = rs.getString(rs.getColumnIndex('repo_id'));
        const key = rs.getString(rs.getColumnIndex('id'));
        const prefix = `${repoId.length}:${repoId}:`;
        out.push({
          id: key.startsWith(prefix) ? key.slice(prefix.length) : key,
          repoId,
          name: rs.getString(rs.getColumnIndex('name')),
          bundleName: rs.getString(rs.getColumnIndex('bundle_name')),
          version: rs.getString(rs.getColumnIndex('version')),
          sizeLabel: rs.getString(rs.getColumnIndex('size_label')),
          category: rs.getString(rs.getColumnIndex('category')),
          description: rs.getString(rs.getColumnIndex('description')),
          iconUrl: idxIcon >= 0 ? rs.getString(idxIcon) : '',
          highlightsJson: idxHighlights >= 0 ? rs.getString(idxHighlights) : '',
          screenshotsJson: idxScreenshots >= 0 ? rs.getString(idxScreenshots) : '',
          downloadUrl: rs.getString(rs.getColumnIndex('download_url')),
          sourceType: rs.getString(rs.getColumnIndex('source_type')),
          updatedAt: rs.getLong(rs.getColumnIndex('updated_at'))
        });
      }
    } catch (err) {
      console.error(`[ArkDockDb] listStoreApps failed: ${String(err)}`);
    } finally {
      if (rs !== null) {
        try { rs.close(); } catch { /* ignore */ }
      }
    }
    return out;
  }

  // Commit the catalog and its revision together. No await while the API 12 transaction is open.
  static async replaceRepoApps(repoId: string, apps: Array<DbStoreAppRow>, revision?: DbRepoRow,
    nextName?: string, migrated: Array<DbStoreAppRow> = []): Promise<boolean> {
    const db = ArkDockDb.store;
    if (!db || apps.length === 0) return false;
    let active = false;
    try {
      db.beginTransaction();
      active = true;
      if (revision) {
        const current = new relationalStore.RdbPredicates('repos');
        current.equalTo('id', repoId).equalTo('url', revision.url).equalTo('enabled', 1)
          .equalTo('last_synced_at', revision.lastSyncedAt);
        const changes: relationalStore.ValuesBucket = {
          name: nextName || revision.name, app_count: apps.length,
          last_synced_at: Math.max(Date.now(), revision.lastSyncedAt + 1)
        };
        if (db.updateSync(changes, current) !== 1) throw new Error('source changed');
      }
      const pDel = new relationalStore.RdbPredicates('store_apps');
      pDel.equalTo('repo_id', repoId);
      db.deleteSync(pDel);
      for (let j = 0; j < migrated.length; j++) {
        const row = migrated[j];
        const old = new relationalStore.RdbPredicates('store_apps');
        old.equalTo('id', row.id).equalTo('repo_id', row.repoId).equalTo('bundle_name', row.bundleName);
        db.deleteSync(old);
      }
      for (let i = 0; i < apps.length; i++) {
        const a = apps[i];
        const bucket: relationalStore.ValuesBucket = {
          id: `${repoId.length}:${repoId}:${a.id}`,
          repo_id: repoId,
          name: a.name,
          bundle_name: a.bundleName,
          version: a.version,
          size_label: a.sizeLabel,
          category: a.category,
          description: a.description,
          icon_url: a.iconUrl ?? '',
          highlights_json: a.highlightsJson ?? '',
          screenshots_json: a.screenshotsJson ?? '',
          download_url: a.downloadUrl,
          source_type: a.sourceType,
          updated_at: a.updatedAt
        };
        db.insertSync('store_apps', bucket);
      }
      db.commit();
      return true;
    } catch (err) {
      if (active) {
        try { db.rollBack(); } catch { /* transaction already closed */ }
      }
      console.error(`[ArkDockDb] replaceRepoApps failed: ${String(err)}`);
      return false;
    }
  }

  static async listManagedApps(): Promise<Array<DbManagedAppRow>> {
    if (!ArkDockDb.store) {
      return [];
    }
    const out: Array<DbManagedAppRow> = [];
    const predicates = new relationalStore.RdbPredicates('managed_apps');
    predicates.orderByDesc('installed_at');
    let rs: relationalStore.ResultSet | null = null;
    try {
      rs = await ArkDockDb.store.query(predicates);
      while (rs.goToNextRow()) {
        out.push({
          bundleName: rs.getString(rs.getColumnIndex('bundle_name')),
          appName: rs.getString(rs.getColumnIndex('app_name')),
          version: rs.getString(rs.getColumnIndex('version')),
          originalBundleName: rs.getString(rs.getColumnIndex('original_bundle_name')),
          coexist: rs.getLong(rs.getColumnIndex('coexist')) !== 0,
          installedAt: rs.getLong(rs.getColumnIndex('installed_at')),
          expireAt: rs.getLong(rs.getColumnIndex('expire_at')),
          renewTrack: rs.getString(rs.getColumnIndex('renew_track')),
          sourceRepo: rs.getString(rs.getColumnIndex('source_repo')),
          lastStatus: rs.getString(rs.getColumnIndex('last_status'))
        });
      }
    } catch (err) {
      console.error(`[ArkDockDb] listManagedApps failed: ${String(err)}`);
    } finally {
      if (rs !== null) {
        try { rs.close(); } catch { /* ignore */ }
      }
    }
    return out;
  }

  static async upsertManagedApp(app: DbManagedAppRow): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = {
      bundle_name: app.bundleName,
      app_name: app.appName,
      version: app.version,
      original_bundle_name: app.originalBundleName,
      coexist: app.coexist ? 1 : 0,
      installed_at: app.installedAt,
      expire_at: app.expireAt,
      renew_track: app.renewTrack,
      source_repo: app.sourceRepo,
      last_status: app.lastStatus
    };
    try {
      await ArkDockDb.store.insert('managed_apps', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    } catch (err) {
      console.error(`[ArkDockDb] upsertManagedApp failed: ${String(err)}`);
    }
  }

  static async deleteManagedApp(bundleName: string): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    try {
      const p = new relationalStore.RdbPredicates('managed_apps');
      p.equalTo('bundle_name', bundleName);
      await ArkDockDb.store.delete(p);
    } catch (err) {
      console.error(`[ArkDockDb] deleteManagedApp failed: ${String(err)}`);
    }
  }

  static async listLocalSignHistory(limit: number = 30): Promise<Array<DbLocalSignRecord>> {
    if (!ArkDockDb.store) {
      return [];
    }
    const out: Array<DbLocalSignRecord> = [];
    const predicates = new relationalStore.RdbPredicates('local_sign_history');
    predicates.orderByDesc('signed_at');
    predicates.limitAs(limit);
    let rs: relationalStore.ResultSet | null = null;
    try {
      rs = await ArkDockDb.store.query(predicates);
      while (rs.goToNextRow()) {
        out.push({
          id: rs.getLong(rs.getColumnIndex('id')),
          hapPath: rs.getString(rs.getColumnIndex('hap_path')),
          appName: rs.getString(rs.getColumnIndex('app_name')),
          originalBundleName: rs.getString(rs.getColumnIndex('original_bundle_name')),
          signedBundleName: rs.getString(rs.getColumnIndex('signed_bundle_name')),
          version: rs.getString(rs.getColumnIndex('version')),
          aclRiskLevel: rs.getString(rs.getColumnIndex('acl_risk_level')),
          autoAclJson: rs.getString(rs.getColumnIndex('auto_acl_json')),
          abcPatchedHits: rs.getLong(rs.getColumnIndex('abc_patched_hits')),
          signedAt: rs.getLong(rs.getColumnIndex('signed_at')),
          status: rs.getString(rs.getColumnIndex('status'))
        });
      }
    } catch (err) {
      console.error(`[ArkDockDb] listLocalSignHistory failed: ${String(err)}`);
    } finally {
      if (rs !== null) {
        try { rs.close(); } catch { /* ignore */ }
      }
    }
    return out;
  }

  static async addLocalSignHistory(rec: DbLocalSignRecord): Promise<number> {
    if (!ArkDockDb.store) {
      return -1;
    }
    const bucket: relationalStore.ValuesBucket = {
      hap_path: rec.hapPath,
      app_name: rec.appName,
      original_bundle_name: rec.originalBundleName,
      signed_bundle_name: rec.signedBundleName,
      version: rec.version,
      acl_risk_level: rec.aclRiskLevel,
      auto_acl_json: rec.autoAclJson,
      abc_patched_hits: rec.abcPatchedHits,
      signed_at: rec.signedAt,
      status: rec.status
    };
    try {
      return await ArkDockDb.store.insert('local_sign_history', bucket);
    } catch (err) {
      console.error(`[ArkDockDb] addLocalSignHistory failed: ${String(err)}`);
      return -1;
    }
  }

  static async deleteLocalSignHistoryItem(id: number): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    try {
      const p = new relationalStore.RdbPredicates('local_sign_history');
      p.equalTo('id', id);
      await ArkDockDb.store.delete(p);
    } catch (err) {
      console.error(`[ArkDockDb] deleteLocalSignHistoryItem failed: ${String(err)}`);
    }
  }

  static async clearLocalSignHistory(): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    try {
      const p = new relationalStore.RdbPredicates('local_sign_history');
      await ArkDockDb.store.delete(p);
    } catch (err) {
      console.error(`[ArkDockDb] clearLocalSignHistory failed: ${String(err)}`);
    }
  }

  static async getSetting(key: string, fallback: string = ''): Promise<string> {
    if (!ArkDockDb.store) {
      return fallback;
    }
    const p = new relationalStore.RdbPredicates('kv_settings');
    p.equalTo('key', key);
    let rs: relationalStore.ResultSet | null = null;
    try {
      rs = await ArkDockDb.store.query(p);
      if (rs.goToFirstRow()) {
        return rs.getString(rs.getColumnIndex('value'));
      }
      return fallback;
    } catch (err) {
      console.error(`[ArkDockDb] getSetting failed: ${String(err)}`);
      return fallback;
    } finally {
      if (rs !== null) {
        try { rs.close(); } catch { /* ignore */ }
      }
    }
  }

  static async setSetting(key: string, value: string): Promise<void> {
    if (!ArkDockDb.store) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = {
      key,
      value,
      updated_at: Date.now()
    };
    try {
      await ArkDockDb.store.insert('kv_settings', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    } catch (err) {
      console.error(`[ArkDockDb] setSetting failed: ${String(err)}`);
    }
  }
}
