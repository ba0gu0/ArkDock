import { DEVICE_ART_ALIASES } from './DeviceArtAliases.generated';
import { deviceArtResource } from './DeviceArtResources.generated';

const aliases: Map<string, string> = new Map<string, string>(DEVICE_ART_ALIASES);

function normalizeDeviceModel(model: string): string {
  let key = model.toLowerCase().replace(/[ \t\r\n\u00a0\u3000\u2060“”"″|]/g, '')
    .replace(/[－–—‑]/g, '-').replace(/＋/g, '+').replace(/^(?:huawei|华为)-?/, '');
  if (key.startsWith('matepad')) key = key.replace(/英?寸/g, '').replace(/(\d)款$/, '$1');
  return key;
}

export function resolveDeviceArt(model: string, productModel: string, kind: string, foldable: boolean): Resource {
  const key = normalizeDeviceModel(model);
  let exact = aliases.get(key) ?? aliases.get(normalizeDeviceModel(productModel));
  if (exact) return deviceArtResource(exact);

  if (/^(?:emulator|模拟器)/.test(key)) return deviceArtResource('generic-emulator');
  if (kind === 'tablet' || /^(?:matepad|tablet|平板)/.test(key)) return deviceArtResource('generic-tablet');
  if (kind === 'pc' || kind === '2in1' || /^(?:matebook|laptop|pc(?:$|-)|电脑)/.test(key)) {
    return deviceArtResource('generic-laptop');
  }
  if (kind === 'wearable' || /^(?:watch|手表|wearable)/.test(key)) return deviceArtResource('generic-watch');
  if (/^(?:matext|trifold|三折叠)/.test(key)) return deviceArtResource('generic-trifold');
  if (/^(?:pocket|novaflip|flip)/.test(key)) return deviceArtResource('generic-flip');
  if (foldable || /^(?:fold|matex|purax(?:max|$)|折叠)/.test(key)) return deviceArtResource('generic-fold');
  return deviceArtResource('generic');
}
