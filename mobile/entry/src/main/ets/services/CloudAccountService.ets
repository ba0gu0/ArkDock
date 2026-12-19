import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ArkDockDb } from '../storage/ArkDockDb';
import { DevEcoCertItem, DevEcoDeviceItem, DevEcoOAuthService } from '../provision/DevEcoOAuthService';
import { AgcDeviceItem, CertSlot, LocalCertMapping } from '../model/UiModels';

const LOG_DOMAIN = 0xD002;
const LOG_TAG = 'CloudAccountService';

interface SessionFileShape {
  jwtToken?: string;
  accessToken?: string;
  userId?: string;
  loginHost?: string;
  agcUpsHost?: string;
}

interface JwTokenUserInfo {
  name?: string;
  nickName?: string;
  headPicUrl?: string | null;
  userId?: string;
  accessToken?: string;
}

interface JwTokenCheckResponse {
  status?: boolean;
  userInfo?: JwTokenUserInfo;
}

interface HuaweiAccountGetInfoResponse {
  displayName?: string;
  headPictureURL?: string;
  nickName?: string;
  error?: string;
}

interface UpsTeamItem {
  name?: string;
}

interface UpsTeamListResponse {
  teams?: Array<UpsTeamItem>;
}

export interface DeveloperProfileResult {
  ok: boolean;
  displayName: string;
  avatarUrl: string;
}

export interface CloudCertsResult {
  ok: boolean;
  certs: Array<CertSlot>;
  error: string;
}

export interface AgcDevicesResult {
  ok: boolean;
  devices: Array<AgcDeviceItem>;
  error: string;
}

export interface AutoPairResult {
  ok: boolean;
  matched: boolean;
  certId: string;
  certName: string;
  pubKeySha256: string;
}

export function isAuthExpiredError(errMsg: string): boolean {
  const low = (errMsg || '').toLowerCase();
  return low.includes('401') || low.includes('token') || low.includes('expired') ||
    low.includes('unauthorized') || low.includes('auth') || low.includes('session');
}

function isMaskedName(name: string): boolean {
  return !name || name.includes('****') || name.includes('***');
}

function isHttpUrl(url: string): boolean {
  return url.startsWith('http://') || url.startsWith('https://');
}

async function queryJwTokenCheck(loginHost: string, jwt: string, refresh: boolean): Promise<JwTokenUserInfo | null> {
  const client = http.createHttp();
  try {
    const resp = await client.request(`${loginHost}/authrouter/auth/api/jwToken/check`, {
      method: http.RequestMethod.GET,
      connectTimeout: 8000,
      readTimeout: 10000,
      expectDataType: http.HttpDataType.STRING,
      header: {
        'jwtToken': jwt,
        'refresh': refresh ? 'true' : 'false',
        'accept-language': 'zh-CN',
        'User-Agent': 'Chrome/49.0.2623.75'
      }
    });
    if (resp.responseCode >= 200 && resp.responseCode < 300) {
      const parsed = JSON.parse(String(resp.result ?? '{}')) as JwTokenCheckResponse;
      if (parsed.status && parsed.userInfo) {
        return parsed.userInfo;
      }
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, 'jwToken/check refresh=%{public}s http=%{public}d',
      String(refresh), resp.responseCode);
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Fetch jwToken/check profile failed: %{public}s', String(err));
  } finally {
    client.destroy();
  }
  return null;
}

async function queryHuaweiAccountGetInfo(accessToken: string): Promise<HuaweiAccountGetInfoResponse | null> {
  const client = http.createHttp();
  try {
    const body = `access_token=${encodeURIComponent(accessToken)}&getNickName=1`;
    const resp = await client.request('https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo', {
      method: http.RequestMethod.POST,
      connectTimeout: 8000,
      readTimeout: 10000,
      expectDataType: http.HttpDataType.STRING,
      extraData: body,
      header: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'User-Agent': 'Chrome/49.0.2623.75'
      }
    });
    if (resp.responseCode >= 200 && resp.responseCode < 300) {
      const parsed = JSON.parse(String(resp.result ?? '{}')) as HuaweiAccountGetInfoResponse;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'GOpen.User.getInfo err=%{public}s hasName=%{public}s hasPic=%{public}s',
        parsed.error || 'none', String(Boolean(parsed.displayName || parsed.nickName)),
        String(Boolean(parsed.headPictureURL)));
      return parsed;
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, 'GOpen.User.getInfo http=%{public}d', resp.responseCode);
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Fetch GOpen.User.getInfo failed: %{public}s', String(err));
  } finally {
    client.destroy();
  }
  return null;
}

async function queryUpsTeamName(agcUpsHost: string, userId: string, accessToken: string): Promise<string> {
  const client = http.createHttp();
  try {
    const resp = await client.request(`${agcUpsHost}/api/ups/user-permission-service/v1/user-team-list`, {
      method: http.RequestMethod.GET,
      connectTimeout: 8000,
      readTimeout: 10000,
      expectDataType: http.HttpDataType.STRING,
      header: {
        'uid': userId,
        'oauth2Token': accessToken,
        'accept-language': 'zh-CN',
        'User-Agent': 'Chrome/49.0.2623.75'
      }
    });
    if (resp.responseCode >= 200 && resp.responseCode < 300) {
      const parsed = JSON.parse(String(resp.result ?? '{}')) as UpsTeamListResponse;
      const teamName = parsed.teams && parsed.teams.length > 0 ? (parsed.teams[0].name || '').trim() : '';
      hilog.info(LOG_DOMAIN, LOG_TAG, 'user-team-list http=200 teamNameLen=%{public}d masked=%{public}s',
        teamName.length, String(isMaskedName(teamName)));
      return teamName;
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, 'user-team-list http=%{public}d', resp.responseCode);
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Fetch user-team-list failed: %{public}s', String(err));
  } finally {
    client.destroy();
  }
  return '';
}

export async function fetchHuaweiDeveloperProfile(sessionPath: string): Promise<DeveloperProfileResult> {
  if (!sessionPath) {
    return { ok: false, displayName: '', avatarUrl: '' };
  }
  let sess: SessionFileShape | null = null;
  try {
    if (!fs.accessSync(sessionPath)) {
      return { ok: false, displayName: '', avatarUrl: '' };
    }
    sess = JSON.parse(fs.readTextSync(sessionPath) || '{}') as SessionFileShape;
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Read session for profile failed: %{public}s', String(err));
    return { ok: false, displayName: '', avatarUrl: '' };
  }
  const jwt = (sess?.jwtToken || '').trim();
  const loginHost = (sess?.loginHost || 'https://cn.devecostudio.huawei.com').replace(/\/+$/, '');
  const agcUpsHost = (sess?.agcUpsHost || 'https://connect-api.cloud.huawei.com').replace(/\/+$/, '');
  let displayName = '';
  let avatarUrl = '';
  let accessToken = (sess?.accessToken || '').trim();
  let userId = (sess?.userId || '').trim();

  if (jwt.length > 0) {
    // 传 refresh=true 以确保拿到有效的最新 accessToken，供 GOpen.User.getInfo 与 AGC 团队接口使用
    const info = await queryJwTokenCheck(loginHost, jwt, true);
    if (info) {
      const nick = (info.nickName || '').trim();
      const rawName = (info.name || '').trim();
      displayName = !isMaskedName(nick) ? nick : (nick || rawName);
      const pic = typeof info.headPicUrl === 'string' ? info.headPicUrl.trim() : '';
      if (isHttpUrl(pic)) {
        avatarUrl = pic;
      }
      if (info.userId && info.userId.trim().length > 0) {
        userId = info.userId.trim();
      }
      if (info.accessToken && info.accessToken.trim().length > 0) {
        accessToken = info.accessToken.trim();
      }
    }
  }

  // 1. 尝试华为账号 GOpen.User.getInfo 获取真实未脱敏昵称与开发者头像
  if (accessToken.length > 0 && (isMaskedName(displayName) || avatarUrl.length === 0)) {
    const hwInfo = await queryHuaweiAccountGetInfo(accessToken);
    if (hwInfo && !hwInfo.error) {
      const hwName = (hwInfo.displayName || hwInfo.nickName || '').trim();
      if (hwName.length > 0 && !isMaskedName(hwName)) {
        displayName = hwName;
      }
      const hwPic = (hwInfo.headPictureURL || '').trim();
      if (isHttpUrl(hwPic)) {
        avatarUrl = hwPic;
      }
    }
  }

  // 2. 若仍为脱敏名，回退到 AGC user-team-list 读取开发者/团队完整名称
  if (isMaskedName(displayName) && accessToken.length > 0 && userId.length > 0) {
    const teamName = await queryUpsTeamName(agcUpsHost, userId, accessToken);
    if (teamName.length > 0 && !isMaskedName(teamName)) {
      displayName = teamName;
    }
  }

  hilog.info(LOG_DOMAIN, LOG_TAG, 'Developer profile resolved: masked=%{public}s hasAvatar=%{public}s',
    String(isMaskedName(displayName)), String(avatarUrl.length > 0));
  return {
    ok: displayName.length > 0 || avatarUrl.length > 0,
    displayName,
    avatarUrl
  };
}

export async function loadLocalCertMappings(): Promise<Array<LocalCertMapping>> {
  if (!ArkDockDb.isReady()) {
    return [];
  }
  const raw = await ArkDockDb.getSetting('localCertMappings');
  if (!raw) {
    return [];
  }
  try {
    const parsed = JSON.parse(raw) as Array<LocalCertMapping>;
    return Array.isArray(parsed) ? parsed : [];
  } catch (err) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Failed to parse localCertMappings: %{public}s', String(err));
    return [];
  }
}

export async function upsertLocalCertMapping(entry: LocalCertMapping): Promise<void> {
  if (!ArkDockDb.isReady()) {
    return;
  }
  const list = await loadLocalCertMappings();
  const filtered = list.filter((m: LocalCertMapping) =>
    !(entry.certId && m.certId === entry.certId) &&
    !(entry.certName && m.certName === entry.certName)
  );
  filtered.unshift(entry);
  await ArkDockDb.setSetting('localCertMappings', JSON.stringify(filtered.slice(0, 12)));
}

function formatCertExpireLabel(rawExpire: string): string {
  let expLabel = rawExpire || '--';
  if (/^\d{10,13}$/.test(expLabel)) {
    const ms = expLabel.length === 13 ? Number(expLabel) : Number(expLabel) * 1000;
    const d = new Date(ms);
    const mm = String(d.getMonth() + 1).padStart(2, '0');
    const dd = String(d.getDate()).padStart(2, '0');
    expLabel = `${d.getFullYear()}-${mm}-${dd}`;
  }
  return expLabel;
}

export async function fetchAndMapCloudCerts(
  oauth: DevEcoOAuthService,
  filesDir: string,
  certSha256: string,
  tryPairSyncedP12: (p12Path: string, cerPath: string) => Promise<AutoPairResult>
): Promise<CloudCertsResult> {
  let res = await oauth.listCerts();
  if (!res.ok && isAuthExpiredError(res.error || '')) {
    const ref = await oauth.refreshSession();
    if (ref.ok) {
      res = await oauth.listCerts();
    }
  }
  if (!res.ok || !res.certList) {
    return {
      ok: false,
      certs: [],
      error: res.error || '请先登录华为账号'
    };
  }
  let mappings = await loadLocalCertMappings();
  const syncedP12 = filesDir ? `${filesDir}/creds/deveco_autosign/arkdock_debug.p12` : '';
  const syncedCer = filesDir ? `${filesDir}/creds/deveco_autosign/arkdock_debug.cer` : '';
  const hasAnyMatch = res.certList.some((c: DevEcoCertItem) => mappings.some((m: LocalCertMapping) =>
    (c.id.length > 0 && m.certId === c.id) || (c.certName.length > 0 && m.certName === c.certName)
  ));
  let hasSyncedP12 = false;
  try {
    hasSyncedP12 = Boolean(syncedP12) && fs.accessSync(syncedP12);
  } catch (err) {
    console.warn(`[ArkDock] accessSync syncedP12 failed: ${String(err)}`);
  }
  if (!hasAnyMatch && hasSyncedP12) {
    try {
      const pair = await tryPairSyncedP12(syncedP12, syncedCer);
      if (pair.ok && pair.matched) {
        await upsertLocalCertMapping({
          certId: pair.certId,
          certName: pair.certName,
          certSha256,
          pubKeySha256: pair.pubKeySha256,
          source: 'arkdock_created',
          updatedAt: Date.now()
        });
        mappings = await loadLocalCertMappings();
      }
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Auto pair synced p12 failed: %{public}s', String(err));
    }
  }

  const certs = res.certList.map((c: DevEcoCertItem): CertSlot => {
    const name = c.certName || c.certObjectId || c.id;
    const matched = mappings.find((m: LocalCertMapping) =>
      (c.id.length > 0 && m.certId === c.id) ||
      (c.certName.length > 0 && m.certName === c.certName)
    );
    const usable = matched !== undefined;
    const sourceLabel = matched
      ? (matched.source === 'arkdock_created' ? '已同步私钥 · 可用' : '已配对 .p12 · 可用')
      : '无本机私钥';
    return {
      id: c.id,
      name,
      fp: c.certObjectId || c.certType || 'AGC Debug',
      exp: formatCertExpireLabel(c.expireTime || ''),
      paired: usable,
      canDirectUse: usable,
      sourceLabel,
      certType: c.certType || '1'
    };
  });

  return { ok: true, certs, error: '' };
}

export async function fetchAndMapAgcDevices(oauth: DevEcoOAuthService): Promise<AgcDevicesResult> {
  let res = await oauth.listDevices();
  if (!res.ok && isAuthExpiredError(res.error || '')) {
    const ref = await oauth.refreshSession();
    if (ref.ok) {
      res = await oauth.listDevices();
    }
  }
  if (!res.ok || !res.devices) {
    return {
      ok: false,
      devices: [],
      error: res.error || '请先登录华为账号'
    };
  }
  const devices = res.devices.map((d: DevEcoDeviceItem): AgcDeviceItem => {
    const udid = d.udid || '';
    const shortUdid = udid.length > 16 ? `${udid.slice(0, 8)}…${udid.slice(-4)}` : udid;
    return {
      id: d.id,
      deviceName: d.deviceName || '未命名设备',
      udid,
      shortUdid,
      deviceType: d.deviceType || 'phone'
    };
  });
  return { ok: true, devices, error: '' };
}
