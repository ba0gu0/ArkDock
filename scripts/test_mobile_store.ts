// bun scripts/test_mobile_store.ts
// Load actual ArkTS business logic without connecting to a device or any network service.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { runInNewContext } from 'node:vm';

const src = resolve(import.meta.dir, '../mobile/entry/src/main/ets');
const file = (path: string) => readFileSync(resolve(src, path), 'utf8');
const bundled = file('../resources/rawfile/default-source.json');
assert.equal(bundled, file('../../../../../repo/default-source.json'), 'Regenerate the mobile source snapshot');

const requests: string[] = [];
const routes = new Map<string, string>();
interface CatalogRow {
  repoId?: string;
  version: string;
}
interface Repository {
  id: string;
  url: string;
  name: string;
  enabled: boolean;
  lastSyncedAt: number;
}

let live: CatalogRow[] = [];
let repos: Repository[] = [];
let kvSettings = new Map<string, string>();
let writes = 0;
let failCommit = false;
const http = {
  RequestMethod: {GET: 'GET'}, HttpDataType: {STRING: 'STRING'},
  createHttp: () => ({
    async request(url: string, options: { method: string; usingCache: boolean }) {
      requests.push(url);
      if (options.method !== 'GET' || options.usingCache !== false) throw Error('not a fresh GET');
      if (!routes.has(url)) throw Error('offline');
      const result = routes.get(url);
      return { responseCode: result === 'rate-limited' ? 403 : 200, result };
    },
    destroy() {}
  })
};
const db = {
  isReady: () => true,
  listRepos: async () => repos, listStoreApps: async () => live,
  upsertRepo: async (r: Repository) => {
    const idx = repos.findIndex(x => x.id === r.id);
    if (idx >= 0) repos[idx] = r; else repos.push(r);
  },
  getSetting: async (k: string, fallback = '') => kvSettings.get(k) ?? fallback,
  setSetting: async (k: string, v: string) => { kvSettings.set(k, v); },
  replaceRepoApps: async (id: string, rows: CatalogRow[], revision?: Repository) => {
    if (failCommit || (revision && !repos.includes(revision))) return false;
    writes++;
    live = live.filter(row => row.repoId !== id).concat(rows);
    return true;
  }
};
const transpiler = new Bun.Transpiler({ loader: 'ts' });
const coreCliPath = resolve(import.meta.dir, '../core/build-mac/arkdock_core_cli');
const hasRealCoreCli = existsSync(coreCliPath);
const nativeCoreStub = {
  compareVersions: () => { throw new Error('use fallback'); },
  isPrereleaseVersion: () => { throw new Error('use fallback'); },
  matchesExpectedHapVersion: () => { throw new Error('use fallback'); },
  evaluateReleaseJson: (reqJson: string) => {
    if (!hasRealCoreCli) throw new Error('use fallback');
    return execFileSync(coreCliPath, ['eval-release'], { input: reqJson, encoding: 'utf8' }).trim();
  },
  inspectHap: () => metadata
};
const files = ['utils/VersionUtil', 'native/CoreBridge', 'store/StoreRelease', 'store/UpdateManifest', 'store/SourceUpdater',
  'store/StoreMaintenance', 'store/StoreDownload', 'services/StoreDbService', 'services/DeviceInstallService',
  'services/IndexWorkflows', 'services/SelfUpdateService'];
const body = files.map(f => file(f + '.ets').replace(/^import [\s\S]*?;\n/gm, '')
  .replace(/^const LOG_.*;$/gm,'').replace(/^export (?:type )?\{.*\}.*$/gm, '').replace(/^export /gm, '')).join('\n');
let metadata = { ok: true, versionName:'1.1.0', bundleName:'example.app' };
const api = runInNewContext(transpiler.transformSync(body) +
  '\n({checkStoreUpdates, refreshStoreCatalog, refreshStoreCatalogDetailed, seedStoreCatalog, persistSyncedPayloadToStorage, githubProject, parseStableRelease, parseWebReleaseAssets, isUpdateManifestUrl, parseUpdateManifest, fetchUpdateManifest, compareVersions, isNewerVersion, isPrereleaseVersion, matchesExpectedHapVersion, formatDownloadSpeed, formatDownloadSize, applyInstalledVersionsToApps, mapDbStoreApp, prepareStoreHapForInstall, SourceUpdater, runDownloadAndInspectStoreApp, storeDownloadUrl, matchesStoreSelection, parseArkDockPreviewManifest, isSelfUpdateNewer, checkArkDockSelfUpdate})', {
    http, ArkDockDb: db, arkdockNative: nativeCoreStub,
    LanPairCrypto: { constantTimeEqual: (a: string, b: string) => a === b },
    computeFileSha256Hex: async () => '',
    fs: { accessSync: () => false, mkdirSync: () => {}, unlinkSync: () => {} },
    util: { TextDecoder: { create: () => ({ decodeToString: () => bundled }) } },
    AppStorage: { get: () => ({ resourceManager: { getRawFileContent: async () => new Uint8Array() } }) }
  });
let passed = 0;
async function test(title: string, run: () => Promise<void> | void) {
  requests.length = 0;
  routes.clear();
  live = []; repos = []; kvSettings.clear(); writes = 0; failCommit = false;
  await run();
  passed++;
  console.log('PASS', title);
}

const feed = 'https://catalog.test/source.json';
const project = 'example/notes';
const github = 'https://github.com/' + project;
const webLatest = github + '/releases/latest';
const latest = 'https://api.github.com/repos/' + project + '/releases/latest';
const tag = 'v1.1.0';
const url = github + '/releases/download/' + tag + '/notes-arm64-unsigned.hap';
const release = { tag_name:tag, prerelease:false, draft:false,
  assets:[{name:'notes-arm64-unsigned.hap', browser_download_url:url}] };
const repo = {id:'local', name:'Local', url:feed, enabled:true, lastSyncedAt:1};
const item = {id:'app', name:'Notes', version:'1.1.0', bundleName:'example.app', downloadUrl:github};
const app = { ...item, repoId:'local', installedVersion:'1.0.0' };
const noop = () => {};
function setup(items = [item]) {
  repos.push(repo);
  routes.set(feed, JSON.stringify({apps:items}));
  routes.set(latest, JSON.stringify(release));
}
const OFFICIAL_REMOTE_URL = 'https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json';
await test('official remote catalog failure preserves existing history without downgrading to bundled snapshot', async () => {
  repos.push({...repo, id:'official-arkdock', url: OFFICIAL_REMOTE_URL});
  await api.seedStoreCatalog();
  const totalBundled = JSON.parse(bundled).apps.length;
  assert.equal(live.length, totalBundled);
  assert.equal(requests.length, 0);
  const first = live[0]; first.version = '9.9.0';
  // Remote URL fails (offline) -> MUST report failure, MUST NOT call replaceRepoApps, MUST preserve existing history
  const res = await api.refreshStoreCatalogDetailed(noop);
  assert.equal(res.ok, false);
  assert.equal(res.failedCount, 1);
  assert.match(res.message, /更新失败，已保留历史内容/);
  assert.equal(writes, 1); // only from seedStoreCatalog, 0 from failed refresh
  assert.equal(live.length, totalBundled);
  assert.equal(live[0].version, '9.9.0');
  assert.deepEqual(requests, [OFFICIAL_REMOTE_URL]);
});
await test('official remote catalog pulls live remote updates when online and cold-start seed does not revert it', async () => {
  repos.push({ ...repo, id: 'official-arkdock', url: OFFICIAL_REMOTE_URL });
  const parsed = JSON.parse(bundled);
  parsed.updatedAt = (parsed.updatedAt || 1798112837) + 3600;
  parsed.apps = [parsed.apps[0], { ...parsed.apps[1], id: 'remote-new-app', name: 'RemoteNewApp', originalBundleName: 'dev.remote.newapp' }];
  routes.set(OFFICIAL_REMOTE_URL, JSON.stringify(parsed));
  const msg = await api.refreshStoreCatalog(noop);
  assert.match(msg, /已更新/);
  assert.equal(live.length, 2);
  assert.equal(live.some((r: CatalogRow) => r.id === 'remote-new-app'), true);
  // Simulate cold start -> seedStoreCatalog() must NOT overwrite newer remote catalog with bundled rawfile
  writes = 0;
  await api.seedStoreCatalog();
  assert.equal(writes, 0);
  assert.equal(live.length, 2);
  assert.equal(live.some((r: CatalogRow) => r.id === 'remote-new-app'), true);
  // If remote subsequently goes offline, refreshing again preserves the 2 remote apps (never reverts to bundled 65)
  routes.delete(OFFICIAL_REMOTE_URL);
  const failedAgain = await api.refreshStoreCatalogDetailed(noop);
  assert.equal(failedAgain.ok, false);
  assert.equal(writes, 0);
  assert.equal(live.length, 2);
  assert.equal(live.some((r: CatalogRow) => r.id === 'remote-new-app'), true);
});
await test('ArkDock self-update resolves v2.0.0-rc.3 via Release latest.json and RC fallback without main branch feed', async () => {
  const stableLatestUrl = 'https://github.com/ba0gu0/ArkDock/releases/latest/download/latest.json';
  const rc3ManifestUrl = 'https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.3/latest.json';
  const ghApiUrl = 'https://api.github.com/repos/ba0gu0/ArkDock/releases?per_page=8';
  const rc3Url = 'https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.3/arkdock-mobile-unsigned.hap';
  const sha = 'a'.repeat(64);
  routes.delete(stableLatestUrl);
  routes.set(rc3ManifestUrl, JSON.stringify({
    version: '2.0.0-rc.3',
    mobile: { latest_version: '2.0.0', version_code: 2000003, download_url: rc3Url, sha256: sha }
  }));
  routes.set(ghApiUrl, JSON.stringify([
    { tag_name: 'v2.0.0-rc.3', prerelease: true, draft: false, assets: [{ name: 'arkdock-mobile-unsigned.hap', browser_download_url: rc3Url, size: 28000000 }] }
  ]));
  const fromRc2 = await api.checkArkDockSelfUpdate('2.0.0', 2000002);
  assert.equal(fromRc2.status, 'available');
  assert.equal(fromRc2.latestVersion, '2.0.0-rc.3');
  assert.equal(fromRc2.sha256, sha);
  const fromRc3 = await api.checkArkDockSelfUpdate('2.0.0', 2000003);
  assert.equal(fromRc3.status, 'up_to_date');
  // Even without Release latest.json (GitHub API only, versionCode=0 on remote), RC versionCode inference detects rc.2 -> rc.3
  routes.delete(rc3ManifestUrl);
  const ghOnlyRc2 = await api.checkArkDockSelfUpdate('2.0.0', 2000002);
  assert.equal(ghOnlyRc2.status, 'available');
  const ghOnlyRc3 = await api.checkArkDockSelfUpdate('2.0.0', 2000003);
  assert.equal(ghOnlyRc3.status, 'up_to_date');
  // Stable 2.0.0 (versionCode 2000100) never downgrades to rc.3
  const ghOnlyStable = await api.checkArkDockSelfUpdate('2.0.0', 2000100);
  assert.equal(ghOnlyStable.status, 'up_to_date');
});
await test('only a project or latest feed opts into GitHub release discovery', () => {
  assert.equal(api.githubProject(github),project);
  assert.equal(api.githubProject(github + '/releases/latest'),project);
  for (const value of [url, github + '/releases/tag/v1', github + '/tree/demo', 'https://notgithub.com/example/notes']) {
    assert.equal(api.githubProject(value),'');
  }
});
await test('newer release checks upstream directly without re-fetching source feed, no implicit downloads or writes', async () => {
  const second = {...item, id:'mirror',bundleName:'example.second'};
  setup([item,second]);
  const result = await api.checkStoreUpdates([{...app},{...app,...second}],noop);
  assert.equal(result.apps[0].checkedVersion, '1.1.0'); assert.equal(result.apps[0].checkedUrl,url);
  assert.equal(result.apps[0].hasUpdate,true);
  assert.deepEqual(requests,[webLatest,latest]); assert.equal(writes,0);
});
for (const installed of ['1.1.0','v1.1.0+build','1.1.0.0','2.0.0','1.10.0']) {
  await test('same or newer installed ' + installed, async () => {
    setup(); const r = await api.checkStoreUpdates([{...app,installedVersion:installed}],noop);
    assert.equal(r.apps[0].hasUpdate,false); assert.match(r.message,/未发现更新/);
  });
}
await test('stable supersedes matching rc; unknown installed version is not comparable',async () => {
  setup();
  assert.equal((await api.checkStoreUpdates([{...app,installedVersion:'1.1.0-rc.1'}],noop)).apps[0].hasUpdate,true);
  assert.match((await api.checkStoreUpdates([{...app,installedVersion:'latest'}],noop)).message,/未核对/);
});
await test('no installed apps makes no request; stale entries alone cannot offer updates',async () => {
  setup();
  const r=await api.checkStoreUpdates([{...app,installedVersion:''}],noop);
  assert.match(r.message,/扫描/); assert.equal(requests.length,0);
  const row=api.mapDbStoreApp({...app,version:'9.0.0'},new Map(),new Map([[app.bundleName,'1.0.0']]));
  assert.equal(row.hasUpdate,false);
});
await test('rate limit, draft, beta tag, ambiguous assets, wrong release and missing HAP are not latest', async () => {
  setup();
  for (const bad of ['rate-limited',{...release,draft:true},{...release,prerelease:true},
    {...release,tag_name:'v1.2.0-beta.1'},{...release,tag_name:'v1.3.0'},
    {...release,assets:[]},{...release,assets:release.assets.concat(release.assets)}]) {
    routes.set(latest,typeof bad === 'string' ? bad : JSON.stringify(bad));
    const r=await api.checkStoreUpdates([{...app,hasUpdate:true,checkedUrl:url}],noop);
    assert.equal(r.apps[0].hasUpdate,false); assert.equal(r.apps[0].checkedUrl,''); assert.match(r.message,/未核对/);
  }
});
await test('pinned direct HAP in local catalog resolves without fetching remote feed or upgrading to repository latest',async () => {
  setup([{...item,downloadUrl:url}]);
  const r = await api.checkStoreUpdates([{...app, downloadUrl: url}],noop);
  assert.equal(r.apps[0].checkedUrl,url); assert.deepEqual(requests,[]);
});
await test('local / unsupported links and insecure catalogs are skipped explicitly',async () => {
  setup([{...item,downloadUrl:'file:///local.hap'}]);
  assert.match((await api.checkStoreUpdates([{...app, downloadUrl: 'file:///local.hap'}],noop)).message,/未核对/);
  repos=[{...repo,url:'http://catalog.test/source.json'}];
  assert.match((await api.checkStoreUpdates([{...app}],noop)).apps[0].checkNote,/HTTPS/);
});
await test('offline check clears actionable status while preserving cached data',async () => {
  repos=[repo];live=[item];
  const r=await api.checkStoreUpdates([{...app,hasUpdate:true,checkedUrl:url}],noop);
  assert.match(r.message,/未核对/); assert.equal(r.apps[0].hasUpdate,false);
  assert.equal(writes,0); assert.equal(live[0],item);
});
await test('malformed, missing, empty, invalid and duplicate entries cannot erase old catalog',async () => {
  repos=[repo];live=[app];
  for (const data of ['', '<html>', '{}', '{"message":"error"}', '{"schemaVersion":2,"repoName":"Empty","apps":[]}', '{"apps":[{}]}', JSON.stringify({apps:[item,item]})]) {
    routes.set(feed,data); assert.match(await api.refreshStoreCatalog(noop),/失败/);
    assert.equal(writes,0); assert.equal(live[0],app);
  }
});
await test('successful refresh persists; disabled sources skipped, single-source refresh works, and partial failure reported',async () => {
  setup(); repos.push({...repo,id:'bad',url:feed+'/bad'},{...repo,id:'off',url:feed+'/off',enabled:false});
  assert.match(await api.refreshStoreCatalog(noop),/1\/2/);
  assert.equal(live[0].version,'1.1.0'); assert.equal(writes,1); assert.equal(requests.length,2);
  // Single-source refresh targets only the selected repoId
  requests.length = 0; writes = 0;
  const single = await api.refreshStoreCatalogDetailed(noop, undefined, 'bad');
  assert.equal(single.ok, false);
  assert.equal(single.totalCount, 1);
  assert.equal(writes, 0);
  assert.deepEqual(requests, [feed + '/bad']);
  assert.equal(live[0].version, '1.1.0');
});
await test('refresh does not report a write if revision expired or transaction fails', async () => {
  setup();failCommit=true;live=[app];
  assert.match(await api.refreshStoreCatalog(noop),/失败/); assert.equal(writes,0); assert.equal(live[0],app);
});
await test('matching bundle IDs retain their own repository results', async () => {
  setup();
  const second = { ...repo, id: 'second', url: 'https://catalog.test/second.json' };
  repos.push(second);
  const other = { ...app, repoId: second.id, version: '1.0.0', downloadUrl: 'https://catalog.test/notes.hap' };
  const result = await api.checkStoreUpdates([{ ...app }, other], noop);
  assert.equal(result.apps[0].hasUpdate, true);
  assert.equal(result.apps[1].hasUpdate, false);
});
await test('a fresh update link replaces a local-only catalog URL for both actions', async () => {
  setup();
  const entry = { ...app, downloadUrl: 'file:///notes.hap' };
  assert.equal(api.storeDownloadUrl(entry), '');
  const checked = (await api.checkStoreUpdates([{ ...app }], noop)).apps[0];
  assert.equal(api.storeDownloadUrl(checked), url);
  assert.equal(api.matchesStoreSelection(checked, [checked]), true);
  assert.equal(api.matchesStoreSelection(checked, [{ ...checked, repoId: 'other' }]), false);
  assert.equal(api.matchesStoreSelection(checked, [{ ...checked, checkedVersion: '2' }]), false);
});
await test('a changed installation invalidates a checked action; never use a mismatched HAP', async () => {
  setup();
  const checked=(await api.checkStoreUpdates([{...app}],noop)).apps[0];
  assert.equal(api.applyInstalledVersionsToApps([checked],new Map([[app.bundleName,'2.0.0']]))[0].hasUpdate,false);
  let downloadCount=0;
  api.SourceUpdater.downloadHap=async (download:string) => { assert.equal(download,url);downloadCount++;return {ok:true,bytes:20}; };
  for (const [versionName,bundleName,ok] of [['1.0.0','example.app',false],['1.1.0','other',false],['1.1.0','example.app',true]] as const) {
    metadata={ok:true,versionName,bundleName};
    assert.equal((await api.prepareStoreHapForInstall(checked, '/fake', noop, true)).ok, ok);
    const inspected = await api.runDownloadAndInspectStoreApp(checked, '/fake');
    assert.equal(inspected.ok, ok);
    if (!ok) assert.equal(inspected.localPath, '');
  }
  assert.equal(downloadCount, 6);
  // HarmonyOS app.json5 strips prerelease suffix (e.g. OpenUU tag v0.13.0-exp.6 -> HAP versionName 0.13.0)
  assert.equal(api.matchesExpectedHapVersion('0.13.0', '0.13.0-exp.6'), true);
  assert.equal(api.matchesExpectedHapVersion('0.12.0', '0.13.0-exp.6'), false);
  assert.equal(api.matchesExpectedHapVersion('0.13.0-exp.5', '0.13.0'), false);
  const preChecked = {
    ...checked,
    id: 'openuu',
    name: 'OpenUU',
    bundleName: 'ren.onekb.openuu',
    installedVersion: '0.12.0',
    checkedVersion: '0.13.0-exp.6',
    checkedUrl: url,
    hasUpdate: true
  };
  metadata = { ok: true, versionName: '0.13.0', bundleName: 'ren.onekb.openuu' };
  assert.equal((await api.prepareStoreHapForInstall(preChecked, '/fake', noop, true)).ok, true);
  metadata = { ok: true, versionName: '0.12.0', bundleName: 'ren.onekb.openuu' };
  assert.equal((await api.prepareStoreHapForInstall(preChecked, '/fake', noop, true)).ok, false);
  // Real-world OpenUU v0.13.0-exp.6: upstream tagged prerelease without bumping app.json5 (still 0.12.5)
  const openuuRealUrl = 'https://github.com/onekb/OpenUU/releases/download/v0.13.0-exp.6/OpenUU-v0.13.0-exp.6-HarmonyOS-unsigned-arm64.hap';
  api.SourceUpdater.downloadHap = async () => ({ ok: true, bytes: 20 });
  const openuuReal = {
    ...preChecked,
    installedVersion: '0.12.5',
    checkedVersion: '0.13.0-exp.6',
    checkedUrl: openuuRealUrl,
    hasUpdate: true
  };
  metadata = { ok: true, versionName: '0.12.5', bundleName: 'ren.onekb.openuu' };
  assert.equal((await api.prepareStoreHapForInstall(openuuReal, '/fake', noop, true)).ok, true);
  // Real downgrade (0.12.0 < installed 0.12.5) or wrong bundleName is still strictly blocked
  metadata = { ok: true, versionName: '0.12.0', bundleName: 'ren.onekb.openuu' };
  assert.equal((await api.prepareStoreHapForInstall(openuuReal, '/fake', noop, true)).ok, false);
  metadata = { ok: true, versionName: '0.12.5', bundleName: 'com.evil.spoof' };
  assert.equal((await api.prepareStoreHapForInstall(openuuReal, '/fake', noop, true)).ok, false);
});
await test('web release discovery succeeds even when api.github.com is rate-limited', async () => {
  const dshProject = 'ccch1mneyyy/dsh-Go';
  const dshUrl = 'https://github.com/' + dshProject;
  const dshTag = 'v2.2.0';
  const dshHap = dshUrl + '/releases/download/' + dshTag + '/dsh-go-2.2.0-ohos-unsigned.hap';
  repos.push(repo);
  routes.set(feed, JSON.stringify({ apps: [{ id: 'dsh-go', name: 'dsh-Go', version: '1.8.2', bundleName: 'ccchimneyyy.dsh.go', downloadUrl: dshUrl }] }));
  routes.set('https://api.github.com/repos/' + dshProject + '/releases/latest', 'rate-limited');
  routes.set(dshUrl + '/releases/latest', JSON.stringify({ id: 1, tag_name: dshTag }));
  routes.set(dshUrl + '/releases/expanded_assets/' + dshTag,
    `<ul><li><a href="/${dshProject}/releases/download/${dshTag}/dsh-go-2.2.0-ohos-unsigned.hap">hap</a></li><li><a href="/${dshProject}/releases/download/${dshTag}/dsh-go-2.2.0-arm64.apk">apk</a></li></ul>`);
  const result = await api.checkStoreUpdates([{ id: 'dsh-go', name: 'dsh-Go', version: '1.8.2', bundleName: 'ccchimneyyy.dsh.go', downloadUrl: dshUrl, repoId: 'local', installedVersion: '2.1.2' }], noop);
  assert.equal(result.apps[0].hasUpdate, true);
  assert.equal(result.apps[0].checkedVersion, '2.2.0');
  assert.equal(result.apps[0].checkedUrl, dshHap);
  assert.equal(requests.includes('https://api.github.com/repos/' + dshProject + '/releases/latest'), false);
});
await test('download speed and size formatting produces clean numeric labels', () => {
  assert.equal(api.formatDownloadSpeed(0), '0 KB/s');
  assert.equal(api.formatDownloadSpeed(512), '512 B/s');
  assert.equal(api.formatDownloadSpeed(256 * 1024), '256 KB/s');
  assert.equal(api.formatDownloadSpeed(3.5 * 1024 * 1024), '3.5 MB/s');
  assert.equal(api.formatDownloadSize(50 * 1048576, 100 * 1048576), '50.0 / 100.0 MB');
  assert.equal(api.formatDownloadSize(12.5 * 1048576, 0), '12.5 MB');
});
await test('catalog refresh and installed update check are fully decoupled across separate user actions', async () => {
  const added = { ...item, id: 'added', name: 'Added App', bundleName: 'example.added', version: '2.0.0', downloadUrl: url };
  setup([item, added]);
  live = [{ ...item, repoId: 'local', version: '1.0.0' }];
  // 1. User refreshes catalog in Repo Config -> only fetches feed, updates DB
  const refreshRes = await api.refreshStoreCatalogDetailed(noop);
  assert.equal(refreshRes.ok, true);
  assert.equal(writes, 1);
  assert.equal(live.length, 2);
  assert.deepEqual(requests, [feed]);

  // 2. User checks updates in Store -> makes ZERO requests to feed, only probes upstream GitHub Release
  requests.length = 0; writes = 0;
  const installed = new Map([[item.bundleName, '1.0.0'], [added.bundleName, '1.5.0']]);
  const mapped = live.map((row: CatalogRow) => api.mapDbStoreApp(row, new Map([['local', 'Local']]), installed));
  const checkRes = await api.checkStoreUpdates(mapped, noop);
  assert.equal(writes, 0);
  assert.equal(checkRes.apps[0].hasUpdate, true);
  assert.equal(checkRes.apps[0].checkedVersion, '1.1.0');
  assert.equal(checkRes.apps[1].hasUpdate, true);
  assert.equal(checkRes.apps[1].checkedVersion, '2.0.0');
  assert.equal(requests.includes(feed), false);
});
await test('offline catalog refresh preserves existing catalog apps and never clears history', async () => {
  setup([item]);
  const fresh = await api.refreshStoreCatalogDetailed(noop);
  assert.equal(fresh.ok, true);
  assert.equal(writes, 1);
  assert.equal(live.length, 1);

  requests.length = 0;
  routes.clear();
  writes = 0;
  const offline = await api.refreshStoreCatalogDetailed(noop);
  assert.equal(writes, 0);
  assert.equal(offline.ok, false);
  assert.equal(offline.failedCount, 1);
  assert.equal(live.length, 1);
  assert.match(offline.message, /更新失败，已保留历史内容/);
});
await test('prerelease versions v2.0.0-rc1 -> v2.0.0-rc.2 -> v2.0.0 compare and resolve updates cleanly', async () => {
  assert.equal(api.isPrereleaseVersion('v2.0.0-rc1'), true);
  assert.equal(api.isPrereleaseVersion('v2.0.0-rc.2'), true);
  assert.equal(api.isPrereleaseVersion('2.0.0'), false);
  assert.equal(api.isNewerVersion('v2.0.0-rc2', 'v2.0.0-rc1'), true);
  assert.equal(api.isNewerVersion('v2.0.0-rc.2', 'v2.0.0-rc1'), true);
  assert.equal(api.isNewerVersion('v2.0.0-rc1', 'v2.0.0-rc.1'), false);
  assert.equal(api.isNewerVersion('v2.0.0', 'v2.0.0-rc.2'), true);
  assert.equal(api.isNewerVersion('v2.0.0-rc.2', 'v2.0.0'), false);

  const rcRepo = 'owner/rc-demo';
  const rcGh = 'https://github.com/' + rcRepo;
  const rc2Hap = rcGh + '/releases/download/v2.0.0-rc.2/demo-2.0.0-rc.2-unsigned.hap';
  repos.push(repo);
  routes.set(feed, JSON.stringify({
    apps: [{ id: 'rc-demo', name: 'RC Demo', version: '2.0.0-rc.1', bundleName: 'demo.rc.app', updateUrl: rcGh }]
  }));
  routes.set('https://api.github.com/repos/' + rcRepo + '/releases?per_page=10', JSON.stringify([
    { tag_name: 'v2.0.0-rc.2', prerelease: true, draft: false, assets: [{ name: 'demo-2.0.0-rc.2-unsigned.hap', browser_download_url: rc2Hap, size: 1048576 }] },
    { tag_name: 'v2.0.0-rc1', prerelease: true, draft: false, assets: [{ name: 'demo-2.0.0-rc1-unsigned.hap', browser_download_url: rcGh + '/releases/download/v2.0.0-rc1/demo-2.0.0-rc1-unsigned.hap' }] }
  ]));
  const res = await api.checkStoreUpdates([
    { id: 'rc-demo', name: 'RC Demo', version: '2.0.0-rc.1', bundleName: 'demo.rc.app', downloadUrl: rcGh, repoId: 'local', installedVersion: '2.0.0-rc1' }
  ], noop);
  assert.equal(res.apps[0].hasUpdate, true);
  assert.equal(res.apps[0].checkedVersion, '2.0.0-rc.2');
  assert.equal(res.apps[0].checkedUrl, rc2Hap);
});
await test('source configured with update.json resolves ohos hap directly and handles apk-only dsh-Go fallback', async () => {
  const manifestUrl = 'https://github.com/owner/tool/releases/latest/download/update.json';
  assert.equal(api.isUpdateManifestUrl(manifestUrl), true);
  repos.push(repo);
  routes.set(feed, JSON.stringify({
    apps: [{ id: 'tool', name: 'Tool', version: '2.0.0-rc1', bundleName: 'owner.tool.app', updateUrl: manifestUrl }]
  }));
  routes.set(manifestUrl, JSON.stringify({
    schema: 1,
    version: '2.0.0-rc.2',
    tag: 'v2.0.0-rc.2',
    page: 'https://github.com/owner/tool/releases/tag/v2.0.0-rc.2',
    assets: {
      arm64: { name: 'tool-2.0.0-rc.2-arm64.apk', size: 1000 },
      ohos: { name: 'tool-2.0.0-rc.2-ohos-unsigned.hap', size: 5242880 }
    }
  }));
  const direct = await api.checkStoreUpdates([
    { id: 'tool', name: 'Tool', version: '2.0.0-rc1', bundleName: 'owner.tool.app', downloadUrl: manifestUrl, repoId: 'local', installedVersion: '2.0.0-rc1' }
  ], noop);
  assert.equal(direct.apps[0].hasUpdate, true);
  assert.equal(direct.apps[0].checkedVersion, '2.0.0-rc.2');
  assert.equal(direct.apps[0].checkedUrl, 'https://github.com/owner/tool/releases/download/v2.0.0-rc.2/tool-2.0.0-rc.2-ohos-unsigned.hap');

  // dsh-Go style: latest update.json (v2.3.3) only has apk -> falls back to v2.3.0 GitHub Release containing ohos .hap
  requests.length = 0; routes.clear(); repos = [repo];
  const dshManifest = 'https://github.com/ccch1mneyyy/dsh-Go/releases/latest/download/update.json';
  const dshHap230 = 'https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.3.0/dsh-go-2.3.0-ohos-unsigned.hap';
  routes.set(feed, JSON.stringify({
    apps: [{ id: 'dsh-go', name: 'dsh-Go', version: '2.2.0', bundleName: 'ccchimneyyy.dsh.go', updateJsonUrl: dshManifest }]
  }));
  routes.set(dshManifest, JSON.stringify({
    schema: 1,
    version: '2.3.3+12231739',
    tag: 'v2.3.3',
    page: 'https://github.com/ccch1mneyyy/dsh-Go/releases/tag/v2.3.3',
    assets: { arm64: { name: 'dsh-go-2.3.3-arm64.apk', size: 292922234 } }
  }));
  routes.set('https://api.github.com/repos/ccch1mneyyy/dsh-Go/releases/latest', JSON.stringify({
    tag_name: 'v2.3.3', prerelease: false, draft: false,
    assets: [{ name: 'dsh-go-2.3.3-arm64.apk', browser_download_url: 'https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.3.3/dsh-go-2.3.3-arm64.apk' }]
  }));
  routes.set('https://api.github.com/repos/ccch1mneyyy/dsh-Go/releases?per_page=10', JSON.stringify([
    { tag_name: 'v2.3.3', prerelease: false, draft: false, assets: [{ name: 'dsh-go-2.3.3-arm64.apk', browser_download_url: 'https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.3.3/dsh-go-2.3.3-arm64.apk' }] },
    { tag_name: 'v2.3.0', prerelease: false, draft: false, assets: [{ name: 'dsh-go-2.3.0-ohos-unsigned.hap', browser_download_url: dshHap230, size: 125000000 }] }
  ]));
  const dshRes = await api.checkStoreUpdates([
    { id: 'dsh-go', name: 'dsh-Go', version: '2.2.0', bundleName: 'ccchimneyyy.dsh.go', downloadUrl: dshManifest, repoId: 'local', installedVersion: '2.2.0' }
  ], noop);
  assert.equal(dshRes.apps[0].hasUpdate, true);
  assert.equal(dshRes.apps[0].checkedVersion, '2.3.0');
  assert.equal(dshRes.apps[0].checkedUrl, dshHap230);
  // When already on 2.3.0 (latest HAP), checkNote surfaces upstream 2.3.3 without falsely flagging hasUpdate
  const dshUpToDate = await api.checkStoreUpdates([
    { id: 'dsh-go', name: 'dsh-Go', version: '2.3.0', bundleName: 'ccchimneyyy.dsh.go', downloadUrl: dshManifest, repoId: 'local', installedVersion: '2.3.0' }
  ], noop);
  assert.equal(dshUpToDate.apps[0].hasUpdate, false);
  assert.match(dshUpToDate.apps[0].checkNote, /上游已发 v2\.3\.3（暂无 \.hap）/);
});
await test('checkStoreUpdates on builtin official repo never fetches remote catalog and only checks installed apps on GitHub', async () => {
  repos.push({ ...repo, id: 'official-arkdock', url: OFFICIAL_REMOTE_URL });
  await api.seedStoreCatalog();
  const bundledApps = JSON.parse(bundled).apps;
  const target = bundledApps.find((a: { id: string }) => a.id === 'orcanext');
  assert.ok(target);
  const orcaGh = 'https://github.com/' + target.sourceRepo;
  const orcaHap = orcaGh + '/releases/download/v0.3.0/OrcaNext-0.3.0-unsigned.hap';
  routes.set(orcaGh + '/releases/latest', JSON.stringify({ id: 2, tag_name: 'v0.3.0' }));
  routes.set(orcaGh + '/releases/expanded_assets/v0.3.0',
    `<ul><li><a href="/${target.sourceRepo}/releases/download/v0.3.0/OrcaNext-0.3.0-unsigned.hap">hap</a></li></ul>`);
  const installed = new Map([[target.originalBundleName, '0.2.7']]);
  const mapped = live.map((row: CatalogRow) => api.mapDbStoreApp(row, new Map([['official-arkdock', '官方源']]), installed));
  const res = await api.checkStoreUpdates(mapped, noop);
  assert.equal(res.apps.length, bundledApps.length);
  const checkedOrca = res.apps.find((a: { id: string }) => a.id === 'orcanext');
  assert.equal(checkedOrca.hasUpdate, true);
  assert.equal(checkedOrca.checkedVersion, '0.3.0');
  assert.equal(checkedOrca.checkedUrl, orcaHap);
  // 0 requests to OFFICIAL_REMOTE_URL, only 2 requests for the 1 installed app (0 for the other 64 uninstalled apps!)
  assert.equal(requests.includes(OFFICIAL_REMOTE_URL), false);
  assert.equal(requests.every((u: string) => u.includes(target.sourceRepo)), true);
  assert.equal(requests.length, 2);
});
await test('dsh-Go v2.4.0 update.json (lowercase page, apk-only assets) resolves release .hap without +build suffix, and sync never clobbers dynamic URL', async () => {
  repos.push({ ...repo, id: 'official-arkdock', url: OFFICIAL_REMOTE_URL });
  await api.seedStoreCatalog();
  const dshRowBefore = live.find((r: CatalogRow & { id?: string }) => r.id === 'dsh-go') as CatalogRow & { id: string; downloadUrl: string };
  assert.ok(dshRowBefore);
  const dshManifestUrl = 'https://github.com/ccch1mneyyy/dsh-Go/releases/latest/download/update.json';
  assert.equal(dshRowBefore.downloadUrl, dshManifestUrl);

  // 1. Desktop sync sending a cached pinned v2.3.0 .hap URL must NOT overwrite existing dynamic update.json URL
  await api.persistSyncedPayloadToStorage({
    repos: [{ id: 'pc-repo-0', name: 'Official', url: OFFICIAL_REMOTE_URL, repoType: 'arkdock' }],
    storeApps: [{
      id: 'dsh-go',
      repoId: 'pc-repo-0',
      name: 'dsh-Go',
      bundleName: 'ccchimneyyy.dsh.go',
      version: '2.3.0',
      downloadUrl: 'https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.3.0/dsh-go-2.3.0-ohos-unsigned.hap',
      sourceType: 'update.json'
    }]
  }, '', '', '', false, false);
  const dshRowAfterSync = live.find((r: CatalogRow & { id?: string }) => r.id === 'dsh-go') as CatalogRow & { downloadUrl: string };
  assert.equal(dshRowAfterSync.downloadUrl, dshManifestUrl);

  // 2. If DB was already clobbered by an older desktop sync, seedStoreCatalog repairs it back to update.json even when updatedAt is current
  dshRowAfterSync.downloadUrl = 'https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.3.0/dsh-go-2.3.0-ohos-unsigned.hap';
  await api.seedStoreCatalog();
  const dshRowRepaired = live.find((r: CatalogRow & { id?: string }) => r.id === 'dsh-go') as CatalogRow & { downloadUrl: string };
  assert.equal(dshRowRepaired.downloadUrl, dshManifestUrl);

  // 3. Checking updates against dsh-Go v2.4.0 update.json (lowercase page slug + apk-only assets) picks v2.4.0 .hap from expanded_assets
  const hap240 = 'https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.4.0/dsh-go-2.4.0-ohos-unsigned.hap';
  routes.set(dshManifestUrl, JSON.stringify({
    schema: 1,
    version: '2.4.0+101012312',
    tag: 'v2.4.0',
    page: 'https://github.com/ccch1mneyyy/dsh-go/releases/tag/v2.4.0',
    assets: { arm64: { name: 'dsh-go-2.4.0-arm64.apk', size: 294728064 } }
  }));
  routes.set('https://github.com/ccch1mneyyy/dsh-go/releases/expanded_assets/v2.4.0',
    '<ul><li><a href="/ccch1mneyyy/dsh-Go/releases/download/v2.4.0/dsh-go-2.4.0-ohos-unsigned.hap">hap</a></li></ul>');
  const checked = await api.checkStoreUpdates([{
    id: 'dsh-go',
    name: 'dsh-Go',
    version: 'v2.3.0',
    bundleName: 'ccchimneyyy.dsh.go',
    downloadUrl: dshRowRepaired.downloadUrl,
    repoId: 'official-arkdock',
    installedVersion: '2.3.0'
  }], noop);
  assert.equal(checked.apps[0].hasUpdate, true);
  assert.equal(checked.apps[0].checkedVersion, '2.4.0');
  assert.equal(checked.apps[0].checkedUrl, hap240);
});
console.log(passed,'mobile store regression cases passed');
