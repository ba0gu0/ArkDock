/**
 * [INPUT]: 依赖 ../../src-tauri/icons/icon.svg?raw 与 ../state 的 TabId 类型定义
 * [OUTPUT]: 导出 navIconSvg、uiIconSvg 与 arkDockLogoSvg 图标渲染函数
 * [POS]: desktop/src/ui 图标层，为侧边栏导航、工具按钮与品牌 Logo（磁吸生态块）提供内联 SVG
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import dockMark from "../../src-tauri/icons/icon.svg?raw";
import type { TabId } from "../state";

export function navIconSvg(id: TabId): string {
  const base = `class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"`;
  switch (id) {
    case "bootstrap":
      return `<svg ${base}><path d="M12 2v6"/><path d="M6 8h12"/><rect x="5" y="8" width="14" height="10" rx="2"/><path d="M9 22h6"/><path d="M12 18v4"/></svg>`;
    case "store":
      return `<svg ${base}><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg>`;
    case "localsign":
      return `<svg ${base}><path d="M12 20h9"/><path d="M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z"/></svg>`;
    case "renew":
      return `<svg ${base}><path d="M21 12a9 9 0 1 1-2.64-6.36"/><path d="M21 3v6h-6"/></svg>`;
    case "account":
      return `<svg ${base}><circle cx="12" cy="8" r="4"/><path d="M4 20a8 8 0 0 1 16 0"/></svg>`;
    case "settings":
      return `<svg ${base}><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09a1.65 1.65 0 0 0 1.51-1 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.6.85 1 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1Z"/></svg>`;
  }
}

export type UiIconName =
  | "refresh" | "globe" | "monitor" | "sun" | "moon" | "search" | "copy"
  | "qrcode" | "wifi" | "scan" | "log" | "chevron";

export function uiIconSvg(name: UiIconName): string {
  const s = `width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"`;
  switch (name) {
    case "wifi":
      return `<svg ${s}><path d="M2 8q10-9 20 0M5 12q7-6 14 0M8 16q4-3 8 0M12 20h.01"/></svg>`;
    case "scan":
      return `<svg ${s}><path d="M3 8V5q0-2 2-2h3m8 0h3q2 0 2 2v3m0 8v3q0 2-2 2h-3
        M8 21H5q-2 0-2-2v-3M3 12h18"/></svg>`;
    case "log":
      return `<svg ${s}><rect x="2" y="4" width="20" height="16" rx="3"/>
        <path d="m6 9 3 3-3 3m6 0h5"/></svg>`;
    case "chevron":
      return `<svg ${s}><path d="m6 9 6 6 6-6"/></svg>`;
    case "refresh":
      return `<svg ${s}><path d="M21 12a9 9 0 1 1-2.64-6.36"/><path d="M21 3v6h-6"/></svg>`;
    case "globe":
      return `<svg ${s}><circle cx="12" cy="12" r="9"/><path d="M3.6 9h16.8"/><path d="M3.6 15h16.8"/><path d="M12 3a14.5 14.5 0 0 0 0 18"/><path d="M12 3a14.5 14.5 0 0 1 0 18"/></svg>`;
    case "monitor":
      return `<svg ${s}><rect x="2" y="3" width="20" height="14" rx="2"/><path d="M8 21h8"/><path d="M12 17v4"/></svg>`;
    case "sun":
      return `<svg ${s}><circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/></svg>`;
    case "moon":
      return `<svg ${s}><path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/></svg>`;
    case "search":
      return `<svg ${s} class="search-icon"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>`;
    case "copy":
      return `<svg ${s}><rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>`;
    case "qrcode":
      return `<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><path d="M14 14h3v3h-3z"/><path d="M17 17h4v4h-4z"/><path d="M14 20h1"/><path d="M20 14h1"/></svg>`;
  }
}

export function arkDockLogoSvg(): string {
  return dockMark;
}
