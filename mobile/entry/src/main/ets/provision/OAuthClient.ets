/**
 * [INPUT]: 依赖 @kit.NetworkKit (http)、@kit.CryptoArchitectureKit (SHA256)、@kit.ArkTS (util) 与 OAuthTokenStore
 * [OUTPUT]: 导出 OAuthConfig、OAuthAuthRequest 与 OAuthClient（标准 RFC 6749 + PKCE S256 授权、换票、刷新与缓存编排）
 * [POS]: poc/poc1-hdc-connect 凭据提供层 OAuth 协议客户端，所有端点与 clientId 均由调用方配置注入
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OAuthTokenRecord, OAuthTokenStore } from './OAuthTokenStore';

const DOMAIN = 0xD001;
const TAG = 'ArkDockOAuthClient';

export interface OAuthConfig {
  authorizeEndpoint: string;
  tokenEndpoint: string;
  refreshEndpoint: string;
  clientId: string;
  clientSecret: string;
  redirectUri: string;
  scopes: string[];
  usePkce: boolean;
  extraAuthorizeParams: Record<string, string>;
  extraTokenParams: Record<string, string>;
}

export interface OAuthAuthRequest {
  authorizeUrl: string;
  state: string;
  codeVerifier: string;
  codeChallenge: string;
  redirectUri: string;
}

export interface OAuthCallbackParsed {
  ok: boolean;
  code: string;
  state: string;
  error: string;
  errorDescription: string;
}

export type InteractiveAuthHandler = (req: OAuthAuthRequest) => Promise<string>;

export function createEmptyOAuthConfig(): OAuthConfig {
  // 留空由接入方按自身 OAuth 凭据配置填写，禁止在此硬编码未授权客户端标识
  return {
    authorizeEndpoint: '',
    tokenEndpoint: '',
    refreshEndpoint: '',
    clientId: '',
    clientSecret: '',
    redirectUri: '',
    scopes: [],
    usePkce: true,
    extraAuthorizeParams: {},
    extraTokenParams: {}
  };
}

export class OAuthClient {
  private readonly config: OAuthConfig;
  private readonly tokenStore: OAuthTokenStore;
  private readonly b64 = new util.Base64Helper();
  private readonly encoder = new util.TextEncoder();

  constructor(config: OAuthConfig, tokenStore: OAuthTokenStore) {
    this.config = config;
    this.tokenStore = tokenStore;
  }

  public getTokenStore(): OAuthTokenStore {
    return this.tokenStore;
  }

  public isConfigured(): boolean {
    return (
      this.config.authorizeEndpoint.trim().length > 0 &&
      this.config.tokenEndpoint.trim().length > 0 &&
      this.config.clientId.trim().length > 0 &&
      this.config.redirectUri.trim().length > 0
    );
  }

  // ==========================================================================
  // 1. RFC 7636 PKCE (S256) 与授权链接构造
  // ==========================================================================

  private toBase64Url(bytes: Uint8Array): string {
    return this.b64
      .encodeToStringSync(bytes)
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/g, '');
  }

  private generateRandomUrlSafe(segments: number): string {
    const parts: string[] = [];
    for (let i = 0; i < segments; i++) {
      parts.push(util.generateRandomUUID(true).replace(/-/g, ''));
    }
    return parts.join('');
  }

  private async computeSha256Base64Url(plain: string): Promise<string> {
    const md = cryptoFramework.createMd('SHA256');
    const data = this.encoder.encodeInto(plain);
    await md.update({ data });
    const digest = await md.digest();
    return this.toBase64Url(digest.data);
  }

  private encodeForm(params: Record<string, string>): string {
    const pairs: string[] = [];
    const keys = Object.keys(params);
    for (const k of keys) {
      const v = params[k];
      if (v !== undefined && v.length > 0) {
        pairs.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`);
      }
    }
    return pairs.join('&');
  }

  public async createAuthorizationRequest(): Promise<OAuthAuthRequest> {
    if (!this.isConfigured()) {
      throw new Error('OAuthConfig 尚未配置 authorizeEndpoint / tokenEndpoint / clientId / redirectUri');
    }

    const state = this.generateRandomUrlSafe(1);
    const codeVerifier = this.config.usePkce ? this.generateRandomUrlSafe(2) : '';
    const codeChallenge = this.config.usePkce ? await this.computeSha256Base64Url(codeVerifier) : '';

    const query: Record<string, string> = {
      'response_type': 'code',
      'client_id': this.config.clientId,
      'redirect_uri': this.config.redirectUri,
      'state': state
    };
    if (this.config.scopes.length > 0) {
      query['scope'] = this.config.scopes.join(' ');
    }
    if (this.config.usePkce) {
      query['code_challenge'] = codeChallenge;
      query['code_challenge_method'] = 'S256';
    }
    const extraKeys = Object.keys(this.config.extraAuthorizeParams);
    for (const k of extraKeys) {
      query[k] = this.config.extraAuthorizeParams[k];
    }

    const sep = this.config.authorizeEndpoint.includes('?') ? '&' : '?';
    const authorizeUrl = `${this.config.authorizeEndpoint}${sep}${this.encodeForm(query)}`;
    return {
      authorizeUrl,
      state,
      codeVerifier,
      codeChallenge,
      redirectUri: this.config.redirectUri
    };
  }

  // ==========================================================================
  // 2. 回调 URL 解析与防 CSRF state 校验
  // ==========================================================================

  public parseCallbackUrl(callbackUrl: string, expectedState: string): OAuthCallbackParsed {
    const queryIdx = callbackUrl.indexOf('?');
    if (queryIdx < 0) {
      return { ok: false, code: '', state: '', error: 'missing_query', errorDescription: '回调 URL 缺少查询参数' };
    }
    const hashIdx = callbackUrl.indexOf('#', queryIdx);
    const queryStr = hashIdx >= 0 ? callbackUrl.slice(queryIdx + 1, hashIdx) : callbackUrl.slice(queryIdx + 1);

    const map = new Map<string, string>();
    for (const part of queryStr.split('&')) {
      const eq = part.indexOf('=');
      if (eq > 0) {
        const key = decodeURIComponent(part.slice(0, eq));
        const val = decodeURIComponent(part.slice(eq + 1).replace(/\+/g, ' '));
        map.set(key, val);
      }
    }

    const error = map.get('error') ?? '';
    const errorDescription = map.get('error_description') ?? '';
    const state = map.get('state') ?? '';
    const code = map.get('code') ?? '';

    if (error.length > 0) {
      return { ok: false, code: '', state, error, errorDescription };
    }
    if (expectedState.length > 0 && state !== expectedState) {
      return { ok: false, code: '', state, error: 'state_mismatch', errorDescription: 'OAuth state 校验失败' };
    }
    if (code.length === 0) {
      return { ok: false, code: '', state, error: 'missing_code', errorDescription: '回调中缺少授权码 code' };
    }
    return { ok: true, code, state, error: '', errorDescription: '' };
  }

  // ==========================================================================
  // 3. 授权码换票、Token 刷新与本地缓存编排
  // ==========================================================================

  private async postTokenForm(endpoint: string, formParams: Record<string, string>): Promise<OAuthTokenRecord> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Accept': 'application/json'
      };
      const resp = await req.request(endpoint, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: this.encodeForm(formParams),
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 15000,
        readTimeout: 20000
      });

      const bodyText = typeof resp.result === 'string' ? resp.result : JSON.stringify(resp.result);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`OAuth token HTTP ${resp.responseCode}: ${bodyText.slice(0, 240)}`);
      }

      const data = JSON.parse(bodyText) as Record<string, Object>;
      const accessToken = String(data['access_token'] ?? '');
      if (accessToken.length === 0) {
        throw new Error(`OAuth 响应缺少 access_token: ${bodyText.slice(0, 240)}`);
      }

      const now = Date.now();
      const expiresInSec = Number(data['expires_in'] ?? 3600);
      const record: OAuthTokenRecord = {
        accessToken,
        refreshToken: String(data['refresh_token'] ?? ''),
        tokenType: String(data['token_type'] ?? 'Bearer'),
        scope: String(data['scope'] ?? ''),
        obtainedAtMs: now,
        expiresAtMs: Number.isFinite(expiresInSec) && expiresInSec > 0 ? now + expiresInSec * 1000 : 0,
        accountId: String(data['sub'] ?? data['uid'] ?? ''),
        realNameVerified: false,
        extra: {}
      };
      this.tokenStore.save(record);
      return record;
    } finally {
      req.destroy();
    }
  }

  public async exchangeCodeForToken(code: string, codeVerifier: string): Promise<OAuthTokenRecord> {
    if (!this.isConfigured()) {
      throw new Error('OAuthConfig 未完成配置，无法执行授权码换票');
    }
    const params: Record<string, string> = {
      'grant_type': 'authorization_code',
      'client_id': this.config.clientId,
      'redirect_uri': this.config.redirectUri,
      'code': code
    };
    if (this.config.clientSecret.length > 0) {
      params['client_secret'] = this.config.clientSecret;
    }
    if (this.config.usePkce && codeVerifier.length > 0) {
      params['code_verifier'] = codeVerifier;
    }
    const extraKeys = Object.keys(this.config.extraTokenParams);
    for (const k of extraKeys) {
      params[k] = this.config.extraTokenParams[k];
    }
    return this.postTokenForm(this.config.tokenEndpoint, params);
  }

  public async refreshAccessToken(refreshToken: string): Promise<OAuthTokenRecord> {
    const endpoint = this.config.refreshEndpoint.trim().length > 0
      ? this.config.refreshEndpoint
      : this.config.tokenEndpoint;
    if (endpoint.trim().length === 0 || this.config.clientId.trim().length === 0) {
      throw new Error('OAuthConfig 缺少 tokenEndpoint 或 clientId，无法刷新 Token');
    }

    const params: Record<string, string> = {
      'grant_type': 'refresh_token',
      'client_id': this.config.clientId,
      'refresh_token': refreshToken
    };
    if (this.config.clientSecret.length > 0) {
      params['client_secret'] = this.config.clientSecret;
    }

    const refreshed = await this.postTokenForm(endpoint, params);
    // 某些 OAuth 服务端刷新时不重发 refresh_token，保留旧 refresh_token 避免丢失续期能力
    if (refreshed.refreshToken.length === 0) {
      refreshed.refreshToken = refreshToken;
      this.tokenStore.save(refreshed);
    }
    return refreshed;
  }

  public importExternalToken(record: OAuthTokenRecord): void {
    this.tokenStore.save(record);
  }

  public async ensureValidToken(onNeedInteractiveAuth?: InteractiveAuthHandler): Promise<OAuthTokenRecord> {
    const cached = this.tokenStore.load();
    if (this.tokenStore.isValid(cached) && cached !== null) {
      hilog.info(DOMAIN, TAG, 'OAUTH_CACHE_HIT token=%{public}s', OAuthTokenStore.maskSecret(cached.accessToken));
      return cached;
    }

    if (cached !== null && cached.refreshToken.length > 0) {
      try {
        hilog.info(DOMAIN, TAG, 'OAUTH_REFRESH_START');
        return await this.refreshAccessToken(cached.refreshToken);
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'OAUTH_REFRESH_FAILED fallback to interactive: %{public}s', JSON.stringify(err));
      }
    }

    if (!onNeedInteractiveAuth) {
      throw new Error('本地无有效 OAuth Token（且未提供交互式授权回调或外部导入 Token）');
    }

    const authReq = await this.createAuthorizationRequest();
    const callbackUrl = await onNeedInteractiveAuth(authReq);
    const parsed = this.parseCallbackUrl(callbackUrl, authReq.state);
    if (!parsed.ok) {
      throw new Error(`OAuth 回调失败 (${parsed.error}): ${parsed.errorDescription}`);
    }
    return this.exchangeCodeForToken(parsed.code, authReq.codeVerifier);
  }
}
