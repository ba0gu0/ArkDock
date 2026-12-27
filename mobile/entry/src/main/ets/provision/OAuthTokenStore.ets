/**
 * [INPUT]: 依赖 @kit.CoreFileKit 与 @kit.PerformanceAnalysisKit
 * [OUTPUT]: 导出 OAuthTokenRecord、OAuthTokenStatus 与 OAuthTokenStore 本地 Token 安全缓存器
 * [POS]: poc/poc1-hdc-connect 凭据提供层的 OAuth 会话持久化模块，独立于具体认证后端且禁止明文日志泄漏
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0xD001;
const TAG = 'ArkDockOAuthStore';
const DEFAULT_EXPIRY_SKEW_MS = 60_000;

export interface OAuthTokenRecord {
  accessToken: string;
  refreshToken: string;
  tokenType: string;
  scope: string;
  obtainedAtMs: number;
  expiresAtMs: number;
  accountId: string;
  realNameVerified: boolean;
  extra: Record<string, string>;
}

export interface OAuthTokenStatus {
  hasToken: boolean;
  valid: boolean;
  expired: boolean;
  canRefresh: boolean;
  remainingSec: number;
  accountId: string;
  realNameVerified: boolean;
  maskedAccessToken: string;
}

export class OAuthTokenStore {
  private readonly credsDir: string;
  private readonly tokenPath: string;

  constructor(filesDir: string) {
    this.credsDir = `${filesDir}/creds`;
    this.tokenPath = `${this.credsDir}/oauth_token.json`;
    this.ensureDir();
  }

  private ensureDir(): void {
    try {
      if (!fileIo.accessSync(this.credsDir)) {
        fileIo.mkdirSync(this.credsDir);
      }
    } catch (_) {
      // 目录已存在时忽略
    }
  }

  public static maskSecret(token: string): string {
    if (!token || token.length === 0) {
      return '';
    }
    if (token.length <= 10) {
      return '***';
    }
    return `${token.slice(0, 4)}...${token.slice(token.length - 4)} (len=${token.length})`;
  }

  // ==========================================================================
  // 本地 Token 读写、校验与清空
  // ==========================================================================

  public load(): OAuthTokenRecord | null {
    try {
      if (!fileIo.accessSync(this.tokenPath)) {
        return null;
      }
      const raw = fileIo.readTextSync(this.tokenPath);
      const parsed = JSON.parse(raw) as OAuthTokenRecord;
      if (!parsed || typeof parsed.accessToken !== 'string' || parsed.accessToken.length === 0) {
        return null;
      }
      const extraMap: Record<string, string> = parsed.extra ? parsed.extra : {};
      return {
        accessToken: parsed.accessToken,
        refreshToken: typeof parsed.refreshToken === 'string' ? parsed.refreshToken : '',
        tokenType: typeof parsed.tokenType === 'string' && parsed.tokenType.length > 0 ? parsed.tokenType : 'Bearer',
        scope: typeof parsed.scope === 'string' ? parsed.scope : '',
        obtainedAtMs: typeof parsed.obtainedAtMs === 'number' ? parsed.obtainedAtMs : 0,
        expiresAtMs: typeof parsed.expiresAtMs === 'number' ? parsed.expiresAtMs : 0,
        accountId: typeof parsed.accountId === 'string' ? parsed.accountId : '',
        realNameVerified: parsed.realNameVerified === true,
        extra: extraMap
      };
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'load oauth token failed: %{public}s', JSON.stringify(err));
      return null;
    }
  }

  public save(record: OAuthTokenRecord): void {
    this.ensureDir();
    const f = fileIo.openSync(
      this.tokenPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.writeSync(f.fd, JSON.stringify(record, null, 2));
    } finally {
      fileIo.closeSync(f);
    }
    hilog.info(
      DOMAIN,
      TAG,
      'OAUTH_TOKEN_SAVED token=%{public}s expiresAt=%{public}d canRefresh=%{public}s',
      OAuthTokenStore.maskSecret(record.accessToken),
      record.expiresAtMs,
      String(record.refreshToken.length > 0)
    );
  }

  public updateAccountMeta(accountId: string, realNameVerified: boolean): void {
    const current = this.load();
    if (current === null) {
      return;
    }
    current.accountId = accountId;
    current.realNameVerified = realNameVerified;
    this.save(current);
  }

  public clear(): void {
    try {
      if (fileIo.accessSync(this.tokenPath)) {
        fileIo.unlinkSync(this.tokenPath);
      }
    } catch (_) {
      // 文件不存在时忽略
    }
    hilog.info(DOMAIN, TAG, 'OAUTH_TOKEN_CLEARED');
  }

  public isValid(record: OAuthTokenRecord | null, skewMs: number = DEFAULT_EXPIRY_SKEW_MS): boolean {
    if (record === null || record.accessToken.length === 0) {
      return false;
    }
    if (record.expiresAtMs <= 0) {
      return true;
    }
    return Date.now() + skewMs < record.expiresAtMs;
  }

  public getStatus(skewMs: number = DEFAULT_EXPIRY_SKEW_MS): OAuthTokenStatus {
    const rec = this.load();
    if (rec === null) {
      return {
        hasToken: false,
        valid: false,
        expired: false,
        canRefresh: false,
        remainingSec: 0,
        accountId: '',
        realNameVerified: false,
        maskedAccessToken: ''
      };
    }
    const now = Date.now();
    const remainingSec = rec.expiresAtMs > 0 ? Math.max(0, Math.floor((rec.expiresAtMs - now) / 1000)) : -1;
    const valid = this.isValid(rec, skewMs);
    return {
      hasToken: true,
      valid,
      expired: !valid,
      canRefresh: rec.refreshToken.length > 0,
      remainingSec,
      accountId: rec.accountId,
      realNameVerified: rec.realNameVerified,
      maskedAccessToken: OAuthTokenStore.maskSecret(rec.accessToken)
    };
  }
}
