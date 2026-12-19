import { expect, test } from "bun:test";
import type { DeviceInfo, LanPeerInfo } from "../src/api";
import { buildFusedDevices, isVersionUpgradeable } from "../src/services/deviceInventory";
import { canUpdate, storeCheckSummary, storeStatusPill } from "../src/services/storeStatus";

test("only a strictly newer, known bundled release can upgrade a phone", () => {
  expect(isVersionUpgradeable("v1.10", "V2.0.0")).toBe(true);
  expect(isVersionUpgradeable(" 1.9.2 ", "1.10")).toBe(true);
  for (const installed of ["V2.0", "2.0.0.0", "2.0+1", "2.1.0", "", "unknown", undefined]) {
    expect(isVersionUpgradeable(installed, "2.0.0")).toBe(false);
  }
  expect(isVersionUpgradeable("1.0", "")).toBe(false);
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
  expect(storeCheckSummary([stale, installed, current], "zh"))
    .toBe("已检查 1 个 · 1 个可更新 · 1 个检查失败");
});
