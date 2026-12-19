import { common } from '@kit.AbilityKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';

export interface QrPairParseResult {
  ok: boolean;
  ips: Array<string>;
  port: number;
  token: string;
  exp: number;
  cancelled: boolean;
  error: string;
}

function parseQueryPairs(query: string): Map<string, string> {
  const map = new Map<string, string>();
  const parts = query.split('&');
  for (let i = 0; i < parts.length; i++) {
    const seg = parts[i];
    if (!seg) {
      continue;
    }
    const eq = seg.indexOf('=');
    const k = eq >= 0 ? seg.slice(0, eq).trim() : seg.trim();
    const rawV = eq >= 0 ? seg.slice(eq + 1) : '';
    if (!k) {
      continue;
    }
    try {
      map.set(k, decodeURIComponent(rawV));
    } catch {
      map.set(k, rawV);
    }
  }
  return map;
}

function parseArkDockUriPayload(txt: string): QrPairParseResult | null {
  const lower = txt.toLowerCase();
  if (!lower.startsWith('arkdock://') && !lower.includes('/pair?')) {
    return null;
  }
  const qIdx = txt.indexOf('?');
  if (qIdx < 0) {
    return null;
  }
  const params = parseQueryPairs(txt.slice(qIdx + 1));
  const rawIps = params.get('ips') || params.get('ip') || '';
  const ips: Array<string> = [];
  const ipParts = rawIps.split(',');
  for (let i = 0; i < ipParts.length; i++) {
    const ip = ipParts[i].trim();
    if (ip.length > 0 && !ips.includes(ip)) {
      ips.push(ip);
    }
  }
  const port = Number(params.get('port') || '18996');
  const token = (params.get('token') || '').trim();
  const exp = Number(params.get('exp') || '0');
  if (exp > 0 && Math.floor(Date.now() / 1000) > exp) {
    return {
      ok: false,
      ips: [],
      port: 18996,
      token: '',
      exp,
      cancelled: false,
      error: '二维码已过期，请在电脑端点击「刷新一次性二维码」'
    };
  }
  if (ips.length > 0) {
    return { ok: true, ips, port: port > 0 ? port : 18996, token, exp, cancelled: false, error: '' };
  }
  return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: false, error: '配对链接缺少有效的电脑 IP 地址' };
}

export function parseDesktopQrPayload(raw: string): QrPairParseResult {
  const txt = (raw || '').trim();
  if (!txt) {
    return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: false, error: '二维码内容为空' };
  }
  const uriParsed = parseArkDockUriPayload(txt);
  if (uriParsed !== null) {
    return uriParsed;
  }
  try {
    if (txt.startsWith('{')) {
      const obj = JSON.parse(txt) as Record<string, Object>;
      const port = obj['port'] ? Number(obj['port']) : 18996;
      const token = obj['token'] ? String(obj['token']).trim() : '';
      const exp = obj['exp'] ? Number(obj['exp']) : 0;
      const ips: Array<string> = [];
      if (Array.isArray(obj['ips'])) {
        const arr = obj['ips'] as Array<Object>;
        for (let i = 0; i < arr.length; i++) {
          const ip = String(arr[i] ?? '').trim();
          if (ip.length > 0 && !ips.includes(ip)) {
            ips.push(ip);
          }
        }
      }
      if (ips.length === 0 && obj['ip']) {
        ips.push(String(obj['ip']).trim());
      }
      if (exp > 0 && Math.floor(Date.now() / 1000) > exp) {
        return {
          ok: false,
          ips: [],
          port: 18996,
          token: '',
          exp,
          cancelled: false,
          error: '二维码已过期，请在电脑端点击「刷新一次性二维码」'
        };
      }
      if (ips.length > 0) {
        return { ok: true, ips, port: port > 0 ? port : 18996, token, exp, cancelled: false, error: '' };
      }
    }
  } catch (err) {
    // fallback to plain URL / host:port parsing
    const _ignore = String(err);
    void _ignore;
  }

  const cleaned = txt.replace(/^https?:\/\//i, '').split('/')[0];
  const parts = cleaned.split(':');
  const hostPart = parts[0] ? parts[0].trim() : '';
  const portPart = parts.length > 1 ? Number(parts[1]) : 18996;
  const ips = hostPart.split(',').map((s: string) => s.trim()).filter((s: string) => s.length > 0);
  if (ips.length > 0) {
    return { ok: true, ips, port: portPart > 0 ? portPart : 18996, token: '', exp: 0, cancelled: false, error: '' };
  }
  return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: false, error: '未识别到有效的电脑 IP 地址' };
}

export async function scanDesktopPairQr(ctx: common.UIAbilityContext | undefined): Promise<QrPairParseResult> {
  if (!ctx) {
    return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: false, error: '上下文未就绪' };
  }
  if (canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: true
      };
      const res = await scanBarcode.startScanForResult(ctx, options);
      const raw = (res && res.originalValue ? String(res.originalValue) : '').trim();
      if (raw.length === 0) {
        return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: true, error: '' };
      }
      return parseDesktopQrPayload(raw);
    } catch (err) {
      let codeNum = 0;
      try {
        const obj = err as Record<string, Object>;
        if (obj && obj['code'] !== undefined) {
          codeNum = Number(obj['code']) || 0;
        }
      } catch {
        codeNum = 0;
      }
      const msg = `${String(err)} ${JSON.stringify(err)}`;
      // 1000500002 = ScanKit 用户主动取消扫码返回，静默退出不弹错误提示
      if (codeNum === 1000500002 || msg.includes('1000500002')) {
        return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: true, error: '' };
      }
      return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: false, error: `扫码不可用或失败：${codeNum || String(err)}` };
    }
  }
  return { ok: false, ips: [], port: 18996, token: '', exp: 0, cancelled: false, error: '当前设备不支持扫码能力' };
}
