import { DEVICE_ART_ALIASES } from "./deviceArtCatalog.generated";

const aliases = new Map(DEVICE_ART_ALIASES);

export function normalizeDeviceModel(model: string): string {
  let key = model.toLowerCase().replace(/[ \t\r\n\u00a0\u3000\u2060“”"″|]/g, "")
    .replace(/[－–—‑]/g, "-").replace(/＋/g, "+").replace(/^(?:huawei|华为)-?/, "");
  if (key.startsWith("matepad")) key = key.replace(/英?寸/g, "").replace(/(\d)款$/, "$1");
  return key;
}

/** Only an exact name or unambiguous full hardware code can pick an individual asset. */
export function resolveDeviceArtId(model = ""): string {
  const key = normalizeDeviceModel(model);
  const exact = aliases.get(key);
  if (exact) return exact;
  if (/^(?:emulator|模拟器)/.test(key)) return "generic-emulator";
  if (/^(?:matepad|tablet|平板)/.test(key)) return "generic-tablet";
  if (/^(?:matebook|laptop|pc(?:$|-)|电脑)/.test(key)) return "generic-laptop";
  if (/^(?:watch|手表|wearable)/.test(key)) return "generic-watch";
  if (/^(?:matext|trifold|三折叠)/.test(key)) return "generic-trifold";
  if (/^(?:pocket|novaflip|flip)/.test(key)) return "generic-flip";
  if (/^(?:fold|matex|purax(?:max|$)|折叠)/.test(key)) return "generic-fold";
  return "generic";
}

export function deviceArtUrl(id: string): string {
  // ids come from the generated catalog/constant fallback list, not a device string.
  return (import.meta.env?.BASE_URL || "./") + "device-art/" + id + ".svg";
}
