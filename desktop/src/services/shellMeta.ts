import { buildFusedDevices } from "./deviceInventory";
import { t } from "../i18n";
import { state, type TabId } from "../state";

export function getTabTitle(loc: "zh" | "en", tab: TabId): string {
  switch (tab) {
    case "bootstrap":
      return loc === "zh" ? "设备同步" : t(loc, "bootstrapTitle");
    case "store":
      return t(loc, "storeTitle");
    case "localsign":
      return t(loc, "localSignTitle");
    case "renew":
      return t(loc, "renewTitle");
    case "account":
      return t(loc, "accountTitle");
    case "settings":
      return t(loc, "settingsTitle");
  }
}

export function getTabSubPill(loc: "zh" | "en", tab: TabId): string {
  const ver = state.bundledMobile.versionName || "2.0.0";
  switch (tab) {
    case "bootstrap":
      return loc === "zh" ? `内置手机端 v${ver}` : `Bundled App v${ver}`;
    case "store":
      return loc === "zh" ? `已订阅 ${state.repos.length} 个软件源` : `${state.repos.length} repos`;
    case "localsign":
      return loc === "zh" ? "支持 .hap 拖入与 ACL 预检" : ".hap drop & ACL inspect";
    case "renew":
      return loc === "zh" ? "调试签名到期监控" : "Debug cert monitor";
    case "account":
      return loc === "zh" ? "电脑端签名与首次装机可选同步" : "PC signing & first-install sync";
    case "settings":
      return loc === "zh" ? "连接、签名、工具链与存储" : "Connection, signing & storage";
  }
}

export function countUpgradeableDevices(): number {
  return buildFusedDevices(state).filter(device => device.hasUpgrade).length;
}
