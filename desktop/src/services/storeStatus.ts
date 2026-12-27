import type { SourceAppItem } from "../api";
import { t, type ResolvedLocale } from "../i18n";
import { escapeHtml } from "../utils/format";

type StoreVersion = Pick<SourceAppItem,
  "installedOnDevice" | "installedVersion" | "checkStatus" | "hasUpdate" | "latestVersion" | "upstreamVersionNoHap"
>;

export function canUpdate(app: StoreVersion): boolean {
  return Boolean(app.installedOnDevice && app.hasUpdate && app.checkStatus !== "error");
}

export function storeStatusPill(app: StoreVersion, loc: ResolvedLocale): string {
  const current = app.installedVersion?.replace(/^v/i, "");
  const installed = current
    ? t(loc, "store.installedVersion", { version: current })
    : t(loc, "store.installed");
  const label = app.installedOnDevice ? installed : t(loc, "store.notInstalled");
  let text = label;
  let color = "muted";
  if (app.checkStatus === "error") {
    color = "amber";
    text = t(loc, "store.unverified", { label });
  } else if (canUpdate(app)) {
    color = "green";
    text = t(loc, "store.updateAvailable", { label });
  } else if (app.checkStatus === "ok" && app.installedOnDevice && app.upstreamVersionNoHap) {
    color = "amber";
    text = t(loc, "store.upstreamNoHap", {
      label,
      upstream: app.upstreamVersionNoHap.replace(/^v/i, ""),
    });
  } else if (app.checkStatus === "ok" && current && app.latestVersion && app.installedOnDevice) {
    text = t(loc, "store.noUpdate", { label });
  }
  return `<span class="pill pill-${color}">${escapeHtml(text)}</span>`;
}

export function storeCheckSummary(apps: StoreVersion[], loc: ResolvedLocale): string {
  const installed = apps.filter(app => app.installedOnDevice);
  if (installed.length === 0) {
    return t(loc, "store.noInstalledToCheck");
  }
  const updated = installed.filter(canUpdate).length;
  const checked = installed.filter(app => app.checkStatus === "ok").length;
  const failed = installed.filter(app => app.checkStatus === "error").length;
  return t(loc, failed ? "store.partial" : "store.checked", { updated, checked, failed });
}
