// bun scripts/test_mobile_store.ts
// Load actual ArkTS business logic without connecting to a device or any network service.
import { strict as assert } from 'node:assert';
import { readFileSync } from 'node:fs';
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
  listRepos: async () => repos, listStoreApps: async () => live,
  replaceRepoApps: async (id: string, rows: CatalogRow[], revision: Repository) => {
    if (failCommit || !repos.includes(revision)) return false;
    writes++;
    live = live.filter(row => row.repoId !== id).concat(rows);
    return true;
  }
};
const transpiler = new Bun.Transpiler({ loader: 'ts' });
const files = ['utils/VersionUtil', 'store/StoreRelease', 'store/SourceUpdater', 'store/StoreMaintenance',
  'store/StoreDownload', 'services/StoreDbService', 'services/DeviceInstallService',
  'services/IndexWorkflows'];
const body = files.map(f => file(f + '.ets').replace(/^import [\s\S]*?;\n/gm, '')
  .replace(/^const LOG_.*;$/gm,'').replace(/^export \{.*\}.*$/gm, '').replace(/^export /gm, '')).join('\n');
let metadata = { ok: true, versionName:'1.1.0', bundleName:'example.app' };
const api = runInNewContext(transpiler.transformSync(body) +
  '\n({checkStoreUpdates, refreshStoreCatalog, seedStoreCatalog, githubProject, parseStableRelease, applyInstalledVersionsToApps, mapDbStoreApp, prepareStoreHapForInstall, SourceUpdater, runDownloadAndInspectStoreApp, storeDownloadUrl, matchesStoreSelection})', {
    http, ArkDockDb: db, CoreBridge: { inspectHap: () => metadata },
    util: { TextDecoder: { create: () => ({ decodeToString: () => bundled }) } },
    AppStorage: { get: () => ({ resourceManager: { getRawFileContent: async () => new Uint8Array() } }) }
  });
let passed = 0;
async function test(title: string, run: () => Promise<void> | void) {
  requests.length = 0;
  routes.clear();
  live = []; repos = []; writes = 0; failCommit = false;
  await run();
  passed++;
  console.log('PASS', title);
}

const feed = 'https://catalog.test/source.json';
const project = 'example/notes';
const github = 'https://github.com/' + project;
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
await test('built-in catalog is packaged, usable offline and does not replace cached versions', async () => {
  repos.push({...repo, id:'official-arkdock', url:'local://repo/default-source.json'});
  await api.seedStoreCatalog();
  assert.equal(live.length, JSON.parse(bundled).apps.length);
  const first = live[0]; first.version = '9.9.0';
  assert.match(await api.refreshStoreCatalog(noop), /失败/);
  assert.equal(live[0].version,'9.9.0'); assert.equal(writes,1);
});
await test('only a project or latest feed opts into GitHub release discovery', () => {
  assert.equal(api.githubProject(github),project);
  assert.equal(api.githubProject(github + '/releases/latest'),project);
  for (const value of [url, github + '/releases/tag/v1', github + '/tree/demo', 'https://notgithub.com/example/notes']) {
    assert.equal(api.githubProject(value),'');
  }
});
await test('newer release, one lookup per feed and project, no implicit downloads or writes', async () => {
  const second = {...item, id:'mirror',bundleName:'example.second'};
  setup([item,second]);
  const result = await api.checkStoreUpdates([{...app},{...app,...second}],noop);
  assert.equal(result.apps[0].checkedVersion, '1.1.0'); assert.equal(result.apps[0].checkedUrl,url);
  assert.equal(result.apps[0].hasUpdate,true);
  assert.deepEqual(requests,[feed,latest]); assert.equal(writes,0);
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
await test('fresh manifest checks only its pinned HAP, never upgrades to repository latest',async () => {
  setup([{...item,downloadUrl:url}]);
  const r = await api.checkStoreUpdates([{...app}],noop);
  assert.equal(r.apps[0].checkedUrl,url); assert.deepEqual(requests,[feed]);
});
await test('local / unsupported links and insecure catalogs are skipped explicitly',async () => {
  setup([{...item,downloadUrl:'file:///local.hap'}]);
  assert.match((await api.checkStoreUpdates([{...app}],noop)).message,/未核对/);
  repos=[{...repo,url:'http://catalog.test/source.json'}];
  assert.match((await api.checkStoreUpdates([{...app}],noop)).apps[0].checkNote,/HTTPS/);
});
await test('offline check clears actionable status while preserving cached data',async () => {
  repos=[repo];live=[item];
  const r=await api.checkStoreUpdates([{...app,hasUpdate:true,checkedUrl:url}],noop);
  assert.match(r.message,/未核对/); assert.equal(r.apps[0].hasUpdate,false);
  assert.equal(writes,0); assert.equal(live[0],item);
});
await test('malformed, missing, invalid and duplicate entries cannot erase old catalog',async () => {
  repos=[repo];live=[app];
  for (const data of ['', '<html>', '{}', '{"message":"error"}', '{"apps":[{}]}', JSON.stringify({apps:[item,item]})]) {
    routes.set(feed,data); assert.match(await api.refreshStoreCatalog(noop),/失败/);
    assert.equal(writes,0); assert.equal(live[0],app);
  }
});
await test('successful refresh persists; disabled sources skipped and partial failure reported',async () => {
  setup(); repos.push({...repo,id:'bad',url:feed+'/bad'},{...repo,id:'off',url:feed+'/off',enabled:false});
  assert.match(await api.refreshStoreCatalog(noop),/1\/2/);
  assert.equal(live[0].version,'1.1.0'); assert.equal(writes,1); assert.equal(requests.length,2);
});
await test('refresh does not report a write if revision expired or transaction fails', async () => {
  setup();failCommit=true;live=[app];
  assert.match(await api.refreshStoreCatalog(noop),/失败/); assert.equal(writes,0); assert.equal(live[0],app);
});
await test('matching bundle IDs retain their own repository results', async () => {
  setup();
  const second = { ...repo, id: 'second', url: 'https://catalog.test/second.json' };
  repos.push(second);
  routes.set(second.url, JSON.stringify({ apps: [
    { ...item, version: '1.0.0', downloadUrl: 'https://catalog.test/notes.hap' }
  ] }));
  const other = { ...app, repoId: second.id };
  const result = await api.checkStoreUpdates([{ ...app }, other], noop);
  assert.equal(result.apps[0].hasUpdate, true);
  assert.equal(result.apps[1].hasUpdate, false);
});
await test('a fresh update link replaces a local-only catalog URL for both actions', async () => {
  setup();
  const entry = { ...app, downloadUrl: 'file:///notes.hap' };
  assert.equal(api.storeDownloadUrl(entry), '');
  const checked = (await api.checkStoreUpdates([entry], noop)).apps[0];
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
});
console.log(passed,'mobile store regression cases passed');
