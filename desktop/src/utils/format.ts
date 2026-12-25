import type { DeviceInfo, SourceAppItem } from "../api";
import { isIconFailed, isIconLoaded } from "../services/iconLoader";

export function genPin6(): string {
  return String(Math.floor(100000 + Math.random() * 900000));
}

/** 生成与原包名严格等长的共存包名（保持 ets/modules.abc 原地修补与类表顺序合法） */
export function suggestCoexistBundleName(orig: string): string {
  const s = orig.trim();
  if (!s) return "dev.arkdock.apq";
  const chars = s.split("");
  for (let i = chars.length - 1; i >= 0; i--) {
    const code = chars[i].charCodeAt(0);
    if (code >= 97 && code <= 122) {
      chars[i] = String.fromCharCode(code === 122 ? 97 : code + 1);
      return chars.join("");
    }
    if (code >= 65 && code <= 90) {
      chars[i] = String.fromCharCode(code === 90 ? 65 : code + 1);
      return chars.join("");
    }
    if (code >= 48 && code <= 57) {
      chars[i] = String.fromCharCode(code === 57 ? 48 : code + 1);
      return chars.join("");
    }
  }
  return `${s}2`;
}

export function formatMb(bytes: number): string {
  if (!bytes || bytes <= 0) return "未知大小";
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function formatRelativeTime(ts: number): string {
  if (!ts) return "刚刚";
  const diff = Math.max(0, Math.floor(Date.now() / 1000) - ts);
  if (diff < 60) return "刚刚";
  if (diff < 3600) return `${Math.floor(diff / 60)} 分钟前`;
  if (diff < 86400) return `${Math.floor(diff / 3600)} 小时前`;
  return `${Math.floor(diff / 86400)} 天前`;
}

export function compatLabel(c: string): string {
  if (c === "full") return "完整直签";
  if (c === "trimmed") return "已裁剪 ACL";
  if (c === "manual_acl") return "需手工 ACL";
  return "全部";
}

export function compatTooltip(c: string): string {
  if (c === "full") return "普通权限或 AGC 自动签名支持的受限权限，可直接一键重签安装";
  if (c === "trimmed") return "已裁剪非必要受限权限，可直接重签安装";
  if (c === "manual_acl") return "包含受限系统权限，需在 AGC 后台手工配置 ACL 后安装";
  return "显示所有兼容性等级的应用";
}

export function isAppDownloadable(a: SourceAppItem): boolean {
  const u = (a.resolvedDownloadUrl || a.updateUrl || "").trim();
  return (
    u.startsWith("http://") ||
    u.startsWith("https://") ||
    u.startsWith("file://") ||
    u.startsWith("github:") ||
    u.startsWith("gitlab:")
  );
}

export function appIconGradient(id: string): string {
  const palette: Record<string, string> = {
    clashh: "linear-gradient(135deg, #0a59f7, #3b82f6)",
    readyou: "linear-gradient(135deg, #059669, #10b981)",
    localsend: "linear-gradient(135deg, #0284c7, #38bdf8)",
    biliyou: "linear-gradient(135deg, #ec4899, #f43f5e)",
    termohos: "linear-gradient(135deg, #6366f1, #8b5cf6)",
  };
  return palette[id] || "linear-gradient(135deg, #0a59f7, #3b82f6)";
}

export function transportBadgeLabel(d: DeviceInfo): string {
  if (d.availableTransports && d.availableTransports.length > 1) {
    return d.transport === "usb" ? "双通道 · 优先 USB" : "双通道 · 无线";
  }
  return d.transport === "wireless" ? "无线调试" : "有线 USB";
}

export function transportShortName(tr?: string): string {
  return tr === "wireless" ? "无线调试" : "有线 USB";
}

export function escapeHtml(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

export function renderAppIconHtml(
  app: { id: string; name: string; iconUrl?: string },
  extraClass = "",
  immediate = false
): string {
  const initials = escapeHtml((app.name || "?").slice(0, 2).toUpperCase());
  const rawIcon = (app.iconUrl || "").trim();
  const hasHttpIcon = /^https?:\/\//i.test(rawIcon) && !isIconFailed(rawIcon);
  const cls = extraClass ? `app-monogram ${extraClass}` : "app-monogram";
  let imgHtml = "";
  if (hasHttpIcon) {
    if (isIconLoaded(rawIcon)) {
      imgHtml = `<img class="app-icon-img loaded" src="${escapeHtml(rawIcon)}" width="42" height="42" alt="" decoding="async" referrerpolicy="no-referrer" onerror="this.remove()" />`;
    } else if (immediate) {
      imgHtml = `<img class="app-icon-img" src="${escapeHtml(rawIcon)}" width="42" height="42" alt="" decoding="async" referrerpolicy="no-referrer" onload="this.classList.add('loaded')" onerror="this.remove()" />`;
    } else {
      imgHtml = `<img class="app-icon-img" data-icon-src="${escapeHtml(rawIcon)}" width="42" height="42" alt="" decoding="async" referrerpolicy="no-referrer" />`;
    }
  }
  return `<div class="${cls}" style="background:${appIconGradient(app.id)}"><span class="app-monogram-label">${initials}</span>${imgHtml}</div>`;
}
