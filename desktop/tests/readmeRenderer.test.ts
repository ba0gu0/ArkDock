import { expect, test } from "bun:test";
import { extractGithubRepoRef, renderMarkdownToSafeHtml } from "../src/services/readmeRenderer";

const RAW_BASE = "https://raw.githubusercontent.com/owner/demo/HEAD/";
const REPO_URL = "https://github.com/owner/demo";

test("renders GFM tables, task lists, alerts, details, and highlighted ArkTS code blocks", () => {
  const md = [
    "# Demo App",
    "",
    "> [!TIP]",
    "> 支持一键安装",
    "",
    "- [x] 表格支持",
    "- [ ] 计划特性",
    "",
    "| 功能 | 状态 |",
    "| :--- | ---: |",
    "| 签名 | `OK` |",
    "",
    "```arkts",
    "const count: number = 42;",
    "```",
    "",
    "<details><summary>展开日志</summary><p>细节说明</p></details>",
  ].join("\n");

  const html = renderMarkdownToSafeHtml(md, RAW_BASE, REPO_URL);
  expect(html).toContain('id="demo-app"');
  expect(html).toContain("readme-alert-tip");
  expect(html).toContain('class="readme-checkbox"');
  expect(html).toContain("checked");
  expect(html).toContain('<table class="readme-table">');
  expect(html).toContain('data-copy-code="1"');
  expect(html).toContain("hljs-keyword");
  expect(html).toContain("<details>");
  expect(html).toContain("<summary>展开日志</summary>");
});

test("rewrites relative Markdown/HTML images and links and strips XSS payloads", () => {
  const md = [
    "![Shot](./docs/shot.png)",
    "![Badge](https://img.shields.io/badge/OHOS-NEXT-blue.svg)",
    '<div align="center"><img src="assets/logo.png" width="80" /><a href="./GUIDE.md">指南</a></div>',
    "[锚点](#demo-app)",
    '<script>alert(1)</script>',
    '<img src="https://example.com/a.png" onerror="alert(2)" />',
    "[bad](javascript:alert(3))",
  ].join("\n\n");

  const html = renderMarkdownToSafeHtml(md, RAW_BASE, REPO_URL);
  expect(html).toContain(`${RAW_BASE}docs/shot.png`);
  expect(html).toContain(`${RAW_BASE}assets/logo.png`);
  expect(html).toContain('class="readme-badge"');
  expect(html).toContain(`data-ext-url="${REPO_URL}/blob/HEAD/GUIDE.md"`);
  expect(html).toContain('data-readme-anchor="demo-app"');
  expect(html).not.toContain("<script");
  expect(html).not.toContain("onerror=");
  expect(html).not.toContain("javascript:");
});

test("extractGithubRepoRef parses GitHub URLs and owner/repo slugs", () => {
  expect(extractGithubRepoRef("https://github.com/ccch1mneyyy/dsh-Go.git")).toEqual({
    slug: "ccch1mneyyy/dsh-Go",
    url: "https://github.com/ccch1mneyyy/dsh-Go",
  });
  expect(extractGithubRepoRef("owner/repo")).toEqual({
    slug: "owner/repo",
    url: "https://github.com/owner/repo",
  });
});
