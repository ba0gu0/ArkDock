import { common, Want } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';

export interface GithubRepoMeta {
  slug: string;
  url: string;
  rawBase: string;
}

export interface ReadmeFetchResult {
  ok: boolean;
  filename: string;
  rawContent: string;
  fromCache: boolean;
  error: string;
}

interface DiskReadmePayload {
  filename?: string;
  rawContent?: string;
  cachedAt?: number;
  cacheVersion?: number;
}

const README_CACHE_VERSION = 2;
const README_CACHE: Map<string, ReadmeFetchResult> = new Map<string, ReadmeFetchResult>();

export function clearMemoryReadmeCache(): void {
  README_CACHE.clear();
}

function getReadmeCachePath(slug: string): string {
  const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
  if (!filesDir) {
    return '';
  }
  const safe = slug.replace(/[^A-Za-z0-9._-]/g, '_');
  return `${filesDir}/readme_cache/${safe}.json`;
}

function readDiskReadmeCache(slug: string): ReadmeFetchResult | null {
  const path = getReadmeCachePath(slug);
  if (!path) {
    return null;
  }
  try {
    if (!fs.accessSync(path)) {
      return null;
    }
    const raw = fs.readTextSync(path);
    const parsed = JSON.parse(raw) as DiskReadmePayload;
    const content = typeof parsed?.rawContent === 'string' ? parsed.rawContent : '';
    const ver = typeof parsed?.cacheVersion === 'number' ? parsed.cacheVersion : 0;
    if (content.trim().length === 0 || ver < README_CACHE_VERSION) {
      return null;
    }
    return {
      ok: true,
      filename: typeof parsed?.filename === 'string' && parsed.filename.trim().length > 0
        ? parsed.filename
        : 'README.md',
      rawContent: content,
      fromCache: true,
      error: ''
    };
  } catch {
    return null;
  }
}

function writeDiskReadmeCache(slug: string, filename: string, rawContent: string): void {
  const filesDir = AppStorage.get<string>('sandboxFilesDir') ?? '';
  const path = getReadmeCachePath(slug);
  if (!filesDir || !path) {
    return;
  }
  try {
    const dir = `${filesDir}/readme_cache`;
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir);
    }
    const payload: DiskReadmePayload = {
      filename,
      rawContent,
      cachedAt: Date.now(),
      cacheVersion: README_CACHE_VERSION
    };
    const f = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, JSON.stringify(payload));
    } finally {
      fs.closeSync(f);
    }
  } catch {
    // 忽略本地缓存写入异常，不影响正常阅读
  }
}

export function resolveGithubRepo(urlOrSlug: string): GithubRepoMeta | null {
  const trimmed = (urlOrSlug || '').trim();
  if (!trimmed) {
    return null;
  }
  const ghMatch = trimmed.match(/^https?:\/\/github\.com\/([^/\s#?]+)\/([^/\s#?]+)/i);
  if (ghMatch && ghMatch[1] && ghMatch[2]) {
    const repo = ghMatch[2].replace(/\.git$/i, '');
    const slug = `${ghMatch[1]}/${repo}`;
    return {
      slug,
      url: `https://github.com/${slug}`,
      rawBase: `https://raw.githubusercontent.com/${slug}/HEAD/`
    };
  }
  const slugMatch = trimmed.match(/^([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)$/);
  if (slugMatch && slugMatch[1] && slugMatch[2]) {
    const repo = slugMatch[2].replace(/\.git$/i, '');
    const slug = `${slugMatch[1]}/${repo}`;
    return {
      slug,
      url: `https://github.com/${slug}`,
      rawBase: `https://raw.githubusercontent.com/${slug}/HEAD/`
    };
  }
  return null;
}

export async function openExternalWebUrl(url: string): Promise<boolean> {
  const trimmed = (url || '').trim();
  if (!/^https?:\/\//i.test(trimmed)) {
    return false;
  }
  const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
  if (!ctx) {
    return false;
  }
  const browserWant: Want = {
    action: 'ohos.want.action.viewData',
    entities: ['entity.system.browsable'],
    uri: trimmed
  };
  try {
    await ctx.startAbility(browserWant);
    return true;
  } catch {
    return false;
  }
}

export function copyTextToClipboard(text: string): boolean {
  const content = (text || '').trim();
  if (!content) {
    return false;
  }
  try {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, content);
    const board = pasteboard.getSystemPasteboard();
    board.setDataSync(data);
    return true;
  } catch {
    return false;
  }
}

export function resolveRawAssetUrl(raw: string, rawBase: string): string {
  const clean = (raw || '').trim().replace(/^<|>$/g, '');
  if (!clean || clean.startsWith('#') || /^(javascript|vbscript|data):/i.test(clean)) {
    return '';
  }
  if (/^https?:\/\//i.test(clean)) {
    return clean;
  }
  if (clean.startsWith('//')) {
    return `https:${clean}`;
  }
  const base = rawBase.endsWith('/') ? rawBase : `${rawBase}/`;
  return `${base}${clean.replace(/^\.?\//, '')}`;
}

export function resolveRepoLinkUrl(raw: string, repoUrl: string): string {
  const clean = (raw || '').trim().replace(/^<|>$/g, '');
  if (!clean || clean.startsWith('#') || /^(javascript|vbscript|data):/i.test(clean)) {
    return '';
  }
  if (/^https?:\/\//i.test(clean)) {
    return clean;
  }
  if (clean.startsWith('//')) {
    return `https:${clean}`;
  }
  const base = `${repoUrl.replace(/\/$/, '')}/blob/HEAD/`;
  return `${base}${clean.replace(/^\.?\//, '')}`;
}

export function preprocessGithubMarkdown(md: string, rawBase: string): string {
  let out = (md || '').replace(/\r\n/g, '\n');
  out = out.replace(/<!--[\s\S]*?-->/g, '');

  out = out.replace(/!\[([^\]]*)\]\(([^)\s]+)([^)]*)\)/g, (full: string, alt: string, src: string, rest: string) => {
    const trimmedSrc = src.trim();
    if (/^(https?:\/\/|\$rawfile\(|data:)/i.test(trimmedSrc)) {
      return full;
    }
    const resolved = resolveRawAssetUrl(trimmedSrc, rawBase);
    return resolved ? `![${alt}](${resolved}${rest})` : full;
  });

  out = out.replace(/<img\b([^>]*)\bsrc=(["'])([^"']+)\2([^>]*)>/gi,
    (full: string, pre: string, quote: string, src: string, post: string) => {
      const trimmedSrc = src.trim();
      if (/^(https?:\/\/|data:)/i.test(trimmedSrc)) {
        return full;
      }
      const resolved = resolveRawAssetUrl(trimmedSrc, rawBase);
      return resolved ? `<img${pre}src=${quote}${resolved}${quote}${post}>` : full;
    });

  return out.trim();
}

async function fetchTextUrl(url: string, accept: string): Promise<string> {
  const client = http.createHttp();
  try {
    const resp = await client.request(url, {
      method: http.RequestMethod.GET,
      usingCache: false,
      header: { 'Accept': accept, 'User-Agent': 'ArkDock/2.0' },
      connectTimeout: 8000,
      readTimeout: 10000,
      expectDataType: http.HttpDataType.STRING
    });
    if (resp.responseCode >= 200 && resp.responseCode < 300) {
      return String(resp.result ?? '');
    }
    return '';
  } catch {
    return '';
  } finally {
    client.destroy();
  }
}

export async function fetchRepoReadme(
  meta: GithubRepoMeta,
  forceRefresh: boolean = false
): Promise<ReadmeFetchResult> {
  if (!forceRefresh) {
    const mem = README_CACHE.get(meta.slug);
    if (mem && mem.ok) {
      return {
        ok: true,
        filename: mem.filename,
        rawContent: mem.rawContent,
        fromCache: true,
        error: ''
      };
    }
    const disk = readDiskReadmeCache(meta.slug);
    if (disk && disk.ok) {
      README_CACHE.set(meta.slug, disk);
      return disk;
    }
  }
  // 中文版 README 优先；并行拉取常见中文与默认文件名，单轮 RTT 取优先级最高的一份
  const candidates: Array<string> = [
    'README_CN.md',
    'README.zh-CN.md',
    'README_zh-CN.md',
    'README.zh_CN.md',
    'README_zh.md',
    'README.zh.md',
    'README-CN.md',
    'README_ZH.md',
    'README.md',
    'readme.md'
  ];
  const texts: Array<string> = await Promise.all(
    candidates.map((file: string) => fetchTextUrl(`${meta.rawBase}${file}`, 'text/plain'))
  );
  for (let i = 0; i < candidates.length; i++) {
    const text = texts[i];
    if (text && text.trim().length > 0) {
      const file = candidates[i];
      const processed = preprocessGithubMarkdown(text, meta.rawBase);
      const res: ReadmeFetchResult = {
        ok: true,
        filename: file,
        rawContent: processed,
        fromCache: false,
        error: ''
      };
      README_CACHE.set(meta.slug, res);
      writeDiskReadmeCache(meta.slug, file, processed);
      return res;
    }
  }
  const apiText = await fetchTextUrl(
    `https://api.github.com/repos/${meta.slug}/readme`,
    'application/vnd.github.raw+json'
  );
  if (apiText.trim().length > 0) {
    const processed = preprocessGithubMarkdown(apiText, meta.rawBase);
    const res: ReadmeFetchResult = {
      ok: true,
      filename: 'README.md',
      rawContent: processed,
      fromCache: false,
      error: ''
    };
    README_CACHE.set(meta.slug, res);
    writeDiskReadmeCache(meta.slug, 'README.md', processed);
    return res;
  }
  return {
    ok: false,
    filename: '',
    rawContent: '',
    fromCache: false,
    error: '未能从 GitHub 加载 README，请检查网络或点击上方链接在浏览器查看'
  };
}
