import DOMPurify from "dompurify";
import hljs from "highlight.js/lib/core";
import langBash from "highlight.js/lib/languages/bash";
import langC from "highlight.js/lib/languages/c";
import langCpp from "highlight.js/lib/languages/cpp";
import langCss from "highlight.js/lib/languages/css";
import langDart from "highlight.js/lib/languages/dart";
import langDiff from "highlight.js/lib/languages/diff";
import langGo from "highlight.js/lib/languages/go";
import langIni from "highlight.js/lib/languages/ini";
import langJava from "highlight.js/lib/languages/java";
import langJavascript from "highlight.js/lib/languages/javascript";
import langJson from "highlight.js/lib/languages/json";
import langKotlin from "highlight.js/lib/languages/kotlin";
import langMarkdown from "highlight.js/lib/languages/markdown";
import langPython from "highlight.js/lib/languages/python";
import langRust from "highlight.js/lib/languages/rust";
import langShell from "highlight.js/lib/languages/shell";
import langSql from "highlight.js/lib/languages/sql";
import langTypescript from "highlight.js/lib/languages/typescript";
import langXml from "highlight.js/lib/languages/xml";
import langYaml from "highlight.js/lib/languages/yaml";
import { Marked, type Tokens } from "marked";
import { escapeHtml } from "../utils/format";

let hljsInitialized = false;

function ensureHljsLanguages(): void {
  if (hljsInitialized) return;
  hljsInitialized = true;
  hljs.registerLanguage("bash", langBash);
  hljs.registerLanguage("shell", langShell);
  hljs.registerLanguage("c", langC);
  hljs.registerLanguage("cpp", langCpp);
  hljs.registerLanguage("css", langCss);
  hljs.registerLanguage("dart", langDart);
  hljs.registerLanguage("diff", langDiff);
  hljs.registerLanguage("go", langGo);
  hljs.registerLanguage("ini", langIni);
  hljs.registerLanguage("java", langJava);
  hljs.registerLanguage("javascript", langJavascript);
  hljs.registerLanguage("json", langJson);
  hljs.registerLanguage("kotlin", langKotlin);
  hljs.registerLanguage("markdown", langMarkdown);
  hljs.registerLanguage("python", langPython);
  hljs.registerLanguage("rust", langRust);
  hljs.registerLanguage("sql", langSql);
  hljs.registerLanguage("typescript", langTypescript);
  hljs.registerLanguage("xml", langXml);
  hljs.registerLanguage("yaml", langYaml);

  hljs.registerAliases(["sh", "zsh", "console"], { languageName: "bash" });
  hljs.registerAliases(["arkts", "ets", "ts", "tsx"], { languageName: "typescript" });
  hljs.registerAliases(["js", "jsx", "mjs", "cjs"], { languageName: "javascript" });
  hljs.registerAliases(["json5", "jsonc"], { languageName: "json" });
  hljs.registerAliases(["html", "xhtml", "svg", "plist"], { languageName: "xml" });
  hljs.registerAliases(["yml"], { languageName: "yaml" });
  hljs.registerAliases(["toml"], { languageName: "ini" });
  hljs.registerAliases(["py"], { languageName: "python" });
  hljs.registerAliases(["rs"], { languageName: "rust" });
  hljs.registerAliases(["kt", "kts"], { languageName: "kotlin" });
  hljs.registerAliases(["cc", "cxx", "hpp", "hh", "h"], { languageName: "cpp" });
  hljs.registerAliases(["md"], { languageName: "markdown" });
}

export interface GithubRepoRef {
  slug: string;
  url: string;
}

export function extractGithubRepoRef(sourceRepo?: string, updateUrl?: string): GithubRepoRef | null {
  const candidates = [sourceRepo || "", updateUrl || ""];
  for (const raw of candidates) {
    const trimmed = raw.trim();
    if (!trimmed) continue;
    const ghMatch = trimmed.match(/^https?:\/\/github\.com\/([^/\s#?]+)\/([^/\s#?]+)/i);
    if (ghMatch) {
      const repo = ghMatch[2].replace(/\.git$/i, "");
      const slug = `${ghMatch[1]}/${repo}`;
      return { slug, url: `https://github.com/${slug}` };
    }
    const slugMatch = trimmed.match(/^([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)$/);
    if (slugMatch) {
      const repo = slugMatch[2].replace(/\.git$/i, "");
      const slug = `${slugMatch[1]}/${repo}`;
      return { slug, url: `https://github.com/${slug}` };
    }
  }
  return null;
}

export function formatStarsCount(stars?: number): string {
  const n = Number(stars || 0);
  if (!Number.isFinite(n) || n <= 0) return "";
  if (n >= 1000) return `${(n / 1000).toFixed(1)}k`;
  return String(Math.round(n));
}

function isSafeHttpUrl(url: string): boolean {
  return /^https?:\/\//i.test(url.trim());
}

function resolveRelativeUrl(raw: string, base: string): string {
  const trimmed = (raw || "").trim().replace(/^<|>$/g, "");
  if (!trimmed || trimmed.startsWith("#")) return "";
  if (isSafeHttpUrl(trimmed)) return trimmed;
  if (/^(javascript|data|vbscript|mailto|tel):/i.test(trimmed)) return "";
  if (trimmed.startsWith("//")) return `https:${trimmed}`;
  const cleanBase = base.endsWith("/") ? base : `${base}/`;
  const cleanRel = trimmed.replace(/^\.?\//, "");
  return `${cleanBase}${cleanRel}`;
}

function isBadgeImageUrl(url: string): boolean {
  return /shields\.io|badgen\.net|badge\.svg|github\.com\/.+\/workflows\/.+\/badge|img\.shields|komarev\.com|forthebadge\.com/i.test(
    url
  );
}

function slugifyHeading(raw: string): string {
  return raw
    .toLowerCase()
    .replace(/<[^>]+>/g, "")
    .replace(/[^\p{L}\p{N}\s_-]+/gu, "")
    .trim()
    .replace(/\s+/g, "-");
}

function highlightCode(text: string, lang?: string): { html: string; label: string } {
  ensureHljsLanguages();
  const cleanLang = (lang || "").trim().split(/\s+/)[0].toLowerCase();
  if (cleanLang && hljs.getLanguage(cleanLang)) {
    try {
      return {
        html: hljs.highlight(text, { language: cleanLang, ignoreIllegals: true }).value,
        label: cleanLang,
      };
    } catch {
      // fall back to escaped plain code
    }
  }
  return { html: escapeHtml(text), label: cleanLang || "text" };
}

const ALERT_META: Record<string, { cls: string; title: string }> = {
  NOTE: { cls: "readme-alert-note", title: "说明" },
  TIP: { cls: "readme-alert-tip", title: "提示" },
  IMPORTANT: { cls: "readme-alert-important", title: "重要" },
  WARNING: { cls: "readme-alert-warning", title: "注意" },
  CAUTION: { cls: "readme-alert-caution", title: "警告" },
};

function renderAlertOrQuote(innerHtml: string): string {
  const alertMatch = innerHtml.match(/^\s*<p[^>]*>\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(?:<br\s*\/?>|\n)?/i);
  if (alertMatch) {
    const kind = alertMatch[1].toUpperCase();
    const meta = ALERT_META[kind];
    if (meta) {
      const body = innerHtml.replace(alertMatch[0], "<p>");
      return `<div class="readme-alert ${meta.cls}"><div class="readme-alert-title">${meta.title}</div>${body}</div>`;
    }
  }
  return `<blockquote class="readme-quote">${innerHtml}</blockquote>`;
}

function rewriteHtmlAssetsAndLinks(html: string, rawBaseUrl: string, repoBlobBase: string): string {
  let out = html;

  // Rewrite <img ... src="..."> inside raw HTML blocks & classify badges vs screenshots
  out = out.replace(/<img\b([^>]*)>/gi, (full, attrs: string) => {
    const srcMatch = attrs.match(/\bsrc=(["'])([^"']+)\1/i);
    if (!srcMatch) return full;
    const abs = resolveRelativeUrl(srcMatch[2], rawBaseUrl);
    if (!abs) return "";
    let nextAttrs = attrs.replace(srcMatch[0], `src="${escapeHtml(abs)}"`);
    const cls = isBadgeImageUrl(abs) ? "readme-badge" : "readme-img";
    if (!/\bclass=/i.test(nextAttrs)) {
      nextAttrs += ` class="${cls}"`;
    }
    if (!/\bloading=/i.test(nextAttrs)) {
      nextAttrs += ' loading="lazy"';
    }
    return `<img${nextAttrs}>`;
  });

  // Rewrite <source srcset="..."> inside GitHub <picture> elements
  out = out.replace(/<source\b([^>]*)\bsrcset=(["'])([^"']+)\2([^>]*)>/gi, (_m, pre: string, _q: string, val: string, post: string) => {
    const abs = resolveRelativeUrl(val, rawBaseUrl);
    if (!abs) return "";
    return `<source${pre}srcset="${escapeHtml(abs)}"${post}>`;
  });

  // Rewrite raw HTML <a href="..."> so relative repo links work and external links route via data-ext-url
  out = out.replace(/<a\b([^>]*)>/gi, (full, attrs: string) => {
    const hrefMatch = attrs.match(/\bhref=(["'])([^"']+)\1/i);
    if (!hrefMatch) return full;
    const rawHref = hrefMatch[2].trim();
    if (rawHref.startsWith("#")) {
      let nextAttrs = attrs;
      if (!/\bdata-readme-anchor=/i.test(nextAttrs)) {
        nextAttrs += ` data-readme-anchor="${escapeHtml(rawHref.slice(1))}"`;
      }
      if (!/\bclass=/i.test(nextAttrs)) {
        nextAttrs += ' class="readme-link"';
      }
      return `<a${nextAttrs}>`;
    }
    const abs = resolveRelativeUrl(rawHref, repoBlobBase);
    if (!abs) {
      return full.replace(hrefMatch[0], 'href="#"');
    }
    let nextAttrs = attrs.replace(hrefMatch[0], `href="${escapeHtml(abs)}"`);
    if (!/\bdata-ext-url=/i.test(nextAttrs)) {
      nextAttrs += ` data-ext-url="${escapeHtml(abs)}"`;
    }
    if (!/\bclass=/i.test(nextAttrs)) {
      nextAttrs += ' class="readme-link"';
    }
    return `<a${nextAttrs}>`;
  });

  return out;
}

function sanitizeRenderedHtml(html: string): string {
  if (DOMPurify && typeof DOMPurify.sanitize === "function") {
    return DOMPurify.sanitize(html, {
      USE_PROFILES: { html: true },
      ADD_TAGS: ["details", "summary", "picture", "source", "kbd", "mark", "input"],
      ADD_ATTR: [
        "data-ext-url",
        "data-copy-code",
        "data-readme-anchor",
        "align",
        "loading",
        "open",
        "type",
        "checked",
        "disabled",
        "media",
        "srcset",
        "width",
        "height",
        "colspan",
        "rowspan",
      ],
      FORBID_TAGS: ["script", "style", "iframe", "object", "embed", "form", "textarea", "select", "svg", "math"],
      FORBID_ATTR: ["onerror", "onload", "onclick", "onmouseover", "onfocus", "onblur", "style"],
    });
  }
  // Defense-in-depth fallback when running headless in non-DOM test runtimes
  return html
    .replace(/<(script|style|iframe|object|embed|svg|math)\b[\s\S]*?<\/\1>/gi, "")
    .replace(/<(script|style|iframe|object|embed)\b[^>]*\/?>/gi, "")
    .replace(/\s+on[a-z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)/gi, "")
    .replace(/\b(href|src)\s*=\s*(["'])\s*(?:javascript|vbscript|data):[^"']*\2/gi, '$1="#"');
}

const MAX_RENDERED_HTML_CACHE = 24;
const renderedHtmlCache = new Map<string, string>();

function fastContentHash(text: string): number {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

export function renderMarkdownToSafeHtml(markdown: string, rawBaseUrl: string, repoUrl: string): string {
  const source = (markdown || "").replace(/\r\n/g, "\n").trim();
  if (!source) {
    return '<p class="readme-p">该项目 README 内容为空。</p>';
  }
  const cacheKey = `${repoUrl}|${rawBaseUrl}|${source.length}|${fastContentHash(source)}`;
  const cached = renderedHtmlCache.get(cacheKey);
  if (cached !== undefined) {
    renderedHtmlCache.delete(cacheKey);
    renderedHtmlCache.set(cacheKey, cached);
    return cached;
  }

  const repoBlobBase = `${repoUrl.replace(/\/$/, "")}/blob/HEAD/`;
  const usedIds = new Map<string, number>();

  const instance = new Marked({ gfm: true, breaks: false, async: false });
  instance.use({
    renderer: {
      heading({ tokens, depth }: Tokens.Heading): string {
        const inner = this.parser.parseInline(tokens);
        const level = Math.min(Math.max(depth, 1), 6);
        const baseId = slugifyHeading(inner) || `section-${level}`;
        const seen = usedIds.get(baseId) ?? 0;
        usedIds.set(baseId, seen + 1);
        const idAttr = seen === 0 ? baseId : `${baseId}-${seen}`;
        return `<h${level} id="${escapeHtml(idAttr)}" class="readme-h${Math.min(level, 4)}">${inner}</h${level}>\n`;
      },
      code({ text, lang }: Tokens.Code): string {
        const { html, label } = highlightCode(text, lang);
        return [
          '<div class="readme-code-block">',
          '  <div class="readme-code-head">',
          `    <span class="readme-code-lang mono">${escapeHtml(label)}</span>`,
          '    <button type="button" class="readme-copy-btn" data-copy-code="1">复制</button>',
          "  </div>",
          `  <pre class="readme-code"><code class="hljs">${html}</code></pre>`,
          "</div>\n",
        ].join("\n");
      },
      codespan({ text }: Tokens.Codespan): string {
        return `<code class="readme-inline-code">${escapeHtml(text)}</code>`;
      },
      blockquote({ tokens }: Tokens.Blockquote): string {
        const inner = this.parser.parse(tokens);
        return `${renderAlertOrQuote(inner)}\n`;
      },
      hr(): string {
        return '<hr class="readme-hr" />\n';
      },
      table(token: Tokens.Table): string {
        const headerHtml = token.header
          .map((cell) => {
            const align = cell.align ? ` align="${cell.align}"` : "";
            return `<th${align}>${this.parser.parseInline(cell.tokens)}</th>`;
          })
          .join("");
        const bodyHtml = token.rows
          .map((row) => {
            const cells = row
              .map((cell) => {
                const align = cell.align ? ` align="${cell.align}"` : "";
                return `<td${align}>${this.parser.parseInline(cell.tokens)}</td>`;
              })
              .join("");
            return `<tr>${cells}</tr>`;
          })
          .join("");
        return `<div class="readme-table-wrap"><table class="readme-table"><thead><tr>${headerHtml}</tr></thead><tbody>${bodyHtml}</tbody></table></div>\n`;
      },
      checkbox({ checked }: Tokens.Checkbox): string {
        return `<input class="readme-checkbox" type="checkbox" disabled${checked ? " checked" : ""} /> `;
      },
      link({ href, title, tokens }: Tokens.Link): string {
        const body = this.parser.parseInline(tokens);
        const rawHref = (href || "").trim();
        const titleAttr = title ? ` title="${escapeHtml(title)}"` : "";
        if (rawHref.startsWith("#")) {
          return `<a class="readme-link" href="${escapeHtml(rawHref)}" data-readme-anchor="${escapeHtml(rawHref.slice(1))}"${titleAttr}>${body}</a>`;
        }
        const abs = resolveRelativeUrl(rawHref, repoBlobBase);
        if (!abs) return body;
        return `<a class="readme-link" href="${escapeHtml(abs)}" data-ext-url="${escapeHtml(abs)}"${titleAttr}>${body}</a>`;
      },
      image({ href, title, text }: Tokens.Image): string {
        const abs = resolveRelativeUrl(href || "", rawBaseUrl);
        if (!abs) return "";
        const cls = isBadgeImageUrl(abs) ? "readme-badge" : "readme-img";
        const titleAttr = title ? ` title="${escapeHtml(title)}"` : "";
        return `<img class="${cls}" src="${escapeHtml(abs)}" alt="${escapeHtml(text || "")}"${titleAttr} loading="lazy" />`;
      },
    },
  });

  const parsed = instance.parse(source, { async: false });
  const rewritten = rewriteHtmlAssetsAndLinks(parsed, rawBaseUrl, repoBlobBase);
  const safe = sanitizeRenderedHtml(rewritten).trim() || '<p class="readme-p">该项目 README 内容为空。</p>';
  renderedHtmlCache.set(cacheKey, safe);
  if (renderedHtmlCache.size > MAX_RENDERED_HTML_CACHE) {
    const oldestKey = renderedHtmlCache.keys().next().value;
    if (oldestKey !== undefined) renderedHtmlCache.delete(oldestKey);
  }
  return safe;
}
