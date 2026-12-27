import { expect, test } from "bun:test";
import type { DeviceInfo, LanPeerInfo } from "../src/api";
import {
  buildFusedDevices,
  filterUnknownDiscoveredWireless,
  isVersionUpgradeable,
} from "../src/services/deviceInventory";
import { canUpdate, storeCheckSummary, storeStatusPill } from "../src/services/storeStatus";

test("only a strictly newer, known bundled release can upgrade a phone", () => {
  expect(isVersionUpgradeable("v1.10", "V2.0.0")).toBe(true);
  expect(isVersionUpgradeable(" 1.9.2 ", "1.10")).toBe(true);
  expect(isVersionUpgradeable("v2.0.0-rc1", "v2.0.0-rc2")).toBe(true);
  expect(isVersionUpgradeable("v2.0.0-rc1", "v2.0.0-rc.2")).toBe(true);
  expect(isVersionUpgradeable("2.0.0-rc.2", "2.0.0")).toBe(true);
  expect(isVersionUpgradeable("v2.0.0-rc1", "v2.0.0-rc.1")).toBe(false);
  expect(isVersionUpgradeable("2.0.0", "v2.0.0-rc.2")).toBe(false);
  for (const installed of ["V2.0", "2.0.0.0", "2.0+1", "2.1.0", "", "unknown", undefined]) {
    expect(isVersionUpgradeable(installed, "2.0.0")).toBe(false);
  }
  expect(isVersionUpgradeable("1.0", "")).toBe(false);
  // Same HarmonyOS versionName (2.0.0) across rc builds resolves via monotonic versionCode
  expect(isVersionUpgradeable("2.0.0", "2.0.0", 2000002, 2000003)).toBe(true);
  expect(isVersionUpgradeable("2.0.0", "2.0.0", 2000003, 2000003)).toBe(false);
  expect(isVersionUpgradeable("2.0.0", "2.0.0", 2000003, 2000002)).toBe(false);
});

test("multiple channels for one phone share one upgrade and prefer a live debug probe", () => {
  const device: DeviceInfo = {
    udid: "Test", shortUdid: "Test", connectKey: "test", transport: "usb",
    availableTransports: ["usb", "wireless"], model: "Test", apiVersion: "26",
    connected: true, hdcPath: "", bootstrapped: true, transportSwitched: false,
  };
  const peer: LanPeerInfo = {
    deviceUdid: "TEST", shortUdid: "TEST", model: "Test", ip: "127.0.0.1", port: 1,
    paired: true, appVersion: "1.9", lastSeenAt: 0,
  };
  const inventory = {
    devices: [device], knownDevices: [], lanStatus: { peers: [peer] },
    bundledMobile: { versionName: "2.0" },
  };
  const fused = buildFusedDevices(inventory);
  expect(fused).toHaveLength(1);
  expect(fused[0].hasUpgrade).toBe(true);
  device.arkdockVersion = "2.1";
  expect(buildFusedDevices(inventory)[0].hasUpgrade).toBe(false);
  expect(buildFusedDevices({ ...inventory, devices: [] })[0].hasUpgrade).toBe(true);
});

test("a failed check overrides cached actions and unknown versions remain unknown", () => {
  const installed = { installedOnDevice: true, installedVersion: "1.0", latestVersion: "1.1" };
  const stale = { ...installed, checkStatus: "error", hasUpdate: true } as const;
  const current = { ...installed, checkStatus: "ok", hasUpdate: true } as const;
  expect(canUpdate(stale)).toBe(false);
  expect(canUpdate(current)).toBe(true);
  expect(storeStatusPill(stale, "zh")).toContain("检查失败");
  expect(storeStatusPill(installed, "zh")).not.toContain("暂无更新");
  expect(storeStatusPill({ installedOnDevice: true }, "en")).not.toContain("v1.");
  const uninstalled = { installedOnDevice: false, checkStatus: "ok", hasUpdate: false } as const;
  expect(storeCheckSummary([stale, installed, current, uninstalled], "zh"))
    .toBe("已检查 1 个已装应用 · 1 个可更新 · 1 个检查失败");
  expect(storeCheckSummary([uninstalled], "zh"))
    .toBe("手机暂无已安装的商店应用");
  const dshNoHap = {
    installedOnDevice: true,
    installedVersion: "2.3.0",
    latestVersion: "2.3.0",
    upstreamVersionNoHap: "2.3.3",
    checkStatus: "ok",
    hasUpdate: false,
  } as const;
  expect(canUpdate(dshNoHap)).toBe(false);
  expect(storeStatusPill(dshNoHap, "zh")).toContain("上游已发 v2.3.3（暂无鸿蒙包）");
  expect(storeCheckSummary([dshNoHap], "zh")).toBe("已检查 1 个已装应用 · 0 个可更新");
});

test("discovered wireless port for an already-listed LAN device merges into its card and is not duplicated", () => {
  const peer: LanPeerInfo = {
    deviceUdid: "0000111122223333", shortUdid: "00001111...223333", model: "HarmonyOS Phone",
    ip: "192.0.2.24", port: 18997, paired: true, hasLanPairKey: true, appVersion: "2.0.0", lastSeenAt: 0,
  };
  const discovered = [
    { addr: "192.0.2.24:37039", ip: "192.0.2.24", port: 37039, name: "HarmonyOS Phone", source: "mdns", alreadyConnected: false },
    { addr: "192.0.2.99:41000", ip: "192.0.2.99", port: 41000, name: "Other Phone", source: "udp", alreadyConnected: false },
  ];
  const fused = buildFusedDevices({
    devices: [],
    knownDevices: [],
    lanStatus: { peers: [peer] },
    bundledMobile: { versionName: "2.0.0" },
    discoveredWireless: discovered,
  });
  expect(fused).toHaveLength(1);
  expect(fused[0].wirelessAddr).toBe("192.0.2.24:37039");
  const extras = filterUnknownDiscoveredWireless(discovered, fused);
  expect(extras).toHaveLength(1);
  expect(extras[0].addr).toBe("192.0.2.99:41000");
});
