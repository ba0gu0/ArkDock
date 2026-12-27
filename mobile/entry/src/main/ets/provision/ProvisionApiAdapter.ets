/**
 * [INPUT]: 无外部运行依赖，纯 ArkTS 远端签发适配器接口与数据契约
 * [OUTPUT]: 导出 ProvisionApiAdapter 接口、签发请求/响应 DTO 及显式未实现桩 UnimplementedProvisionApiAdapter
 * [POS]: poc/poc1-hdc-connect 云端证书/Profile 签发唯一扩展点，接入方仅需实现此接口即可接入完整自动签发闭环
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */

export interface AccountStatusInfo {
  accountId: string;
  developerId: string;
  realNameVerified: boolean;
  accountType: 'personal' | 'enterprise' | 'unknown';
  certQuotaUsed: number;
  certQuotaLimit: number;
}

export interface RemoteDebugCert {
  certId: string;
  certName: string;
  status: string;
  notAfterIso: string;
  certPem: string;
}

export interface RemoteDevice {
  deviceId: string;
  deviceName: string;
  udid: string;
}

export interface IssueDebugCertRequest {
  csrPem: string;
  pubKeySha256: string;
  certName: string;
}

export interface IssueDebugCertResponse {
  certId: string;
  certName: string;
  /** PEM 格式证书链文本（含叶证书 + 中间/根 CA，优先使用） */
  certPem: string;
  /** 若服务端返回 Base64 编码证书内容，可填此字段作为回退 */
  certBase64: string;
}

export interface IssueDebugProfileRequest {
  bundleName: string;
  appName: string;
  certId: string;
  certPubKeySha256: string;
  deviceId: string;
  deviceUdid: string;
}

export interface IssueDebugProfileResponse {
  profileId: string;
  bundleName: string;
  /** PKCS#7 .p7b 二进制原始字节（与 p7bBase64 二选一） */
  p7bBytes?: Uint8Array;
  /** PKCS#7 .p7b 的 Base64 编码字符串（与 p7bBytes 二选一） */
  p7bBase64?: string;
}

export interface ProvisionApiAdapter {
  readonly name: string;

  /** 步骤 1：校验当前 OAuth Token 对应开发者账号与实名认证状态 */
  queryAccountStatus(accessToken: string): Promise<AccountStatusInfo>;

  /** 步骤 2：列出账号下已有调试证书，便于评估 3 证书配额池与复用 */
  listRemoteDebugCerts(accessToken: string): Promise<RemoteDebugCert[]>;

  /** 步骤 3：上传本地生成的 .csr 申请第一张调试证书，返回 PEM 证书链 */
  issueDebugCertificate(accessToken: string, req: IssueDebugCertRequest): Promise<IssueDebugCertResponse>;

  /** 步骤 4：确保目标设备 UDID 已注册至当前账号调试设备列表 */
  ensureDeviceRegistered(accessToken: string, udid: string, deviceName: string): Promise<RemoteDevice>;

  /** 步骤 5：基于已签发调试证书 + 设备 UDID + 派生 bundleName 签发 .p7b Profile */
  issueDebugProfile(accessToken: string, req: IssueDebugProfileRequest): Promise<IssueDebugProfileResponse>;

  /** 可选步骤 6：废除指定旧测试证书以释放配额槽位 */
  revokeDebugCertificate?(accessToken: string, certId: string): Promise<boolean>;
}

/**
 * 显式未实现占位适配器：明确标出待接入方实现的 5 个签发接口，不伪造任何端点或凭据。
 */
export class UnimplementedProvisionApiAdapter implements ProvisionApiAdapter {
  public readonly name: string = 'unimplemented_stub_adapter';

  private failNotImplemented(method: string): never {
    throw new Error(
      `ProvisionApiAdapter.${method} 尚未接入具体实现：请实现 ProvisionApiAdapter 并注入 AutoProvisionFlow`
    );
  }

  public async queryAccountStatus(_accessToken: string): Promise<AccountStatusInfo> {
    this.failNotImplemented('queryAccountStatus');
  }

  public async listRemoteDebugCerts(_accessToken: string): Promise<RemoteDebugCert[]> {
    this.failNotImplemented('listRemoteDebugCerts');
  }

  public async issueDebugCertificate(
    _accessToken: string,
    _req: IssueDebugCertRequest
  ): Promise<IssueDebugCertResponse> {
    this.failNotImplemented('issueDebugCertificate');
  }

  public async ensureDeviceRegistered(
    _accessToken: string,
    _udid: string,
    _deviceName: string
  ): Promise<RemoteDevice> {
    this.failNotImplemented('ensureDeviceRegistered');
  }

  public async issueDebugProfile(
    _accessToken: string,
    _req: IssueDebugProfileRequest
  ): Promise<IssueDebugProfileResponse> {
    this.failNotImplemented('issueDebugProfile');
  }
}
