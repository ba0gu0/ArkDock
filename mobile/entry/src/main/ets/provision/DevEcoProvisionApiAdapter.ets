/**
 * [INPUT]: 依赖 DevEcoOAuthService 与 ProvisionApiAdapter 接口定义
 * [OUTPUT]: 导出 DevEcoProvisionApiAdapter，基于 Native DevEco OAuth + AGC REST 真实实现 ProvisionApiAdapter 全部 6 个签发与配额方法
 * [POS]: poc/poc1-hdc-connect 云端证书/Profile 签发适配器真实实现，替换 UnimplementedProvisionApiAdapter 驱动 AutoProvisionFlow 闭环
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { DevEcoOAuthService, DevEcoCertItem } from './DevEcoOAuthService';
import {
  AccountStatusInfo,
  IssueDebugCertRequest,
  IssueDebugCertResponse,
  IssueDebugProfileRequest,
  IssueDebugProfileResponse,
  ProvisionApiAdapter,
  RemoteDebugCert,
  RemoteDevice
} from './ProvisionApiAdapter';

export class DevEcoProvisionApiAdapter implements ProvisionApiAdapter {
  public readonly name: string = 'deveco_agc_native_adapter';
  private readonly service: DevEcoOAuthService;

  constructor(service: DevEcoOAuthService) {
    this.service = service;
  }

  public async queryAccountStatus(_accessToken: string): Promise<AccountStatusInfo> {
    const status = this.service.getSessionStatus();
    if (!status.hasSession || status.userId.length === 0) {
      throw new Error(`未找到有效 DevEco OAuth 会话: ${status.error || '请先完成浏览器登录授权'}`);
    }
    const certs = await this.service.listCerts();
    let debugCount = 0;
    if (certs.ok) {
      debugCount = certs.certList.filter((c: DevEcoCertItem) => c.certType === '1').length;
    }
    const rnLower = status.realName.trim().toLowerCase();
    const realNameVerified = rnLower !== '0' && rnLower !== 'false' && rnLower !== 'n';

    return {
      accountId: status.userId,
      developerId: status.teamId || status.userId,
      realNameVerified,
      accountType: 'personal',
      certQuotaUsed: debugCount,
      certQuotaLimit: 3
    };
  }

  public async listRemoteDebugCerts(_accessToken: string): Promise<RemoteDebugCert[]> {
    const res = await this.service.listCerts();
    if (!res.ok) {
      throw new Error(`查询云端证书列表失败: ${res.error}`);
    }
    const out: RemoteDebugCert[] = [];
    for (const c of res.certList) {
      if (c.certType === '1') {
        out.push({
          certId: c.id,
          certName: c.certName,
          status: 'active',
          notAfterIso: c.expireTime,
          certPem: ''
        });
      }
    }
    return out;
  }

  public async issueDebugCertificate(
    _accessToken: string,
    req: IssueDebugCertRequest
  ): Promise<IssueDebugCertResponse> {
    const outCer = `${this.service.getWorkDir()}/adapter_issued_${Date.now()}.cer`;
    const res = await this.service.issueDebugCert(req.csrPem, req.certName, outCer);
    if (!res.ok) {
      throw new Error(`签发调试证书失败: ${res.error}`);
    }
    return {
      certId: res.certId ?? '',
      certName: res.certName ?? req.certName,
      certPem: res.certPem ?? '',
      certBase64: ''
    };
  }

  public async ensureDeviceRegistered(
    _accessToken: string,
    udid: string,
    deviceName: string
  ): Promise<RemoteDevice> {
    const res = await this.service.registerDevice(udid, deviceName, 'phone');
    if (!res.ok) {
      throw new Error(`注册调试设备 UDID 失败: ${res.error}`);
    }
    return {
      deviceId: res.deviceId ?? '',
      deviceName: res.deviceName ?? deviceName,
      udid: res.udid ?? udid
    };
  }

  public async issueDebugProfile(
    _accessToken: string,
    req: IssueDebugProfileRequest
  ): Promise<IssueDebugProfileResponse> {
    const outP7b = `${this.service.getWorkDir()}/adapter_profile_${Date.now()}.p7b`;
    const res = await this.service.issueDebugProfile(req.certId, req.deviceId, req.bundleName, outP7b, true);
    if (!res.ok) {
      throw new Error(`签发调试 Profile (.p7b) 失败: ${res.error}`);
    }
    return {
      profileId: res.profileId ?? '',
      bundleName: req.bundleName,
      p7bBase64: res.p7bBase64 ?? ''
    };
  }

  public async revokeDebugCertificate(_accessToken: string, certId: string): Promise<boolean> {
    const res = await this.service.deleteCert(certId);
    return res.ok;
  }
}
