import { expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { deviceArtUrl, resolveDeviceArtId } from "../src/ui/deviceArt";
import { DEVICE_ART_ALIASES } from "../src/ui/deviceArtCatalog.generated";

test("identity is exact, names normalize without merging variant suffixes", () => {
  expect(resolveDeviceArtId(" HUAWEI Pura X View ")).toBe("pura-x-view");
  expect(resolveDeviceArtId("VOL-AL00")).toBe("pura-x-view");
  expect(resolveDeviceArtId("VDE-AL10")).toBe("pura-x-collector");
  expect(resolveDeviceArtId("HUAWEI Pura X Max")).toBe("pura-x-max");
  expect(resolveDeviceArtId("HUAWEI Pura X")).toBe("pura-x");
  expect(resolveDeviceArtId("Mate 70 Pro＋")).toBe("mate-70-pro-plus");
  expect(resolveDeviceArtId("HUAWEI MatePad Pro 12.2″ 2024款")).toBe("matepad-pro-12-2-2024");
  expect(resolveDeviceArtId("华为畅享 90 Pro Max")).toBe("enjoy-90-pro-max");
  expect(resolveDeviceArtId("HUAWEI Mate 70 Pro++++")).toBe("generic");
  expect(resolveDeviceArtId("HUAWEI Pura 80 Ultrasonic")).toBe("generic");
});

test("shared codes are not guessed and unknowns use a safe local category image", () => {
  for (const shared of ["ALN-AL10", "LMR-AL10", "PAL-AL00", "SGT-AL10", "SKY-AL00", "YEW-AL90"]) {
    expect(resolveDeviceArtId(shared)).toBe("generic");
  }
  expect(resolveDeviceArtId("HUAWEI Pura 80 Ultra")).toBe("pura-80-ultra");
  expect(resolveDeviceArtId("HUAWEI Pura 80 Pro+")).toBe("pura-80-pro-plus");
  expect(resolveDeviceArtId("HUAWEI MatePad Pro 13.2")).toBe("generic-tablet");
  expect(resolveDeviceArtId("HUAWEI Pura X Max Unknown Edition")).toBe("generic-fold");
  expect(resolveDeviceArtId("emulator")).toBe("generic-emulator");
  expect(resolveDeviceArtId("https://not-an-asset.example/../pura-x")).toBe("generic");
  expect(deviceArtUrl(resolveDeviceArtId("VOL-AL00"))).toEndWith("/device-art/pura-x-view.svg");
});

test("every exact alias points to matching offline desktop and mobile art", () => {
  for (const [alias, id] of DEVICE_ART_ALIASES) {
    expect(resolveDeviceArtId(alias)).toBe(id);
  }
  const ids = new Set(DEVICE_ART_ALIASES.map(([, id]) => id));
  const images = new Set<string>();
  for (const id of ids) {
    const url = new URL("../public/device-art/" + id + ".svg", import.meta.url);
    const nativeUrl = new URL("../../mobile/entry/src/main/resources/base/media/device_art_" +
      id.replaceAll("-", "_") + ".svg", import.meta.url);
    expect(existsSync(url)).toBe(true);
    expect(existsSync(nativeUrl)).toBe(true);
    const svg = readFileSync(url, "utf8");
    expect(readFileSync(nativeUrl, "utf8")).toBe(svg);
    expect(svg).not.toMatch(/<script|<image|<foreignObject|(?:xlink:)?href\s*=/i);
    images.add(svg.replace(/<title>.*?<\/title>/s, ""));
  }
  expect(images.size).toBe(ids.size);
});

test("Pura X View uses its horizontal-only rear camera treatment", () => {
  const assets = new URL("../public/device-art/", import.meta.url);
  const art = (id: string) => readFileSync(new URL(id + ".svg", assets), "utf8");
  expect(art("pura-x-view")).toContain('data-camera="pura-x-view-horizontal"');
  expect(art("pura-x")).toContain('data-camera="pura-x-flip-horizontal"');
  expect(art("pura-x-max")).toContain('data-camera="pura-x-max-horizontal"');
});
