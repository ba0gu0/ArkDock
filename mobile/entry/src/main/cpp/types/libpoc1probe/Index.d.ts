/**
 * [INPUT]: 无外部 ArkTS 依赖，映射 Native 动态库 libpoc1probe.so 导出符号
 * [OUTPUT]: 声明非阻塞网络探测、HDC 端口发现与帧收发、HAP 动态重签名、本地凭据校验及 DevEco OAuth/AGC 自动签名接口
 * [POS]: poc/poc1-hdc-connect Native 桥接类型契约，供 HdcClient、CredentialStore、DevEcoProvisionApiAdapter 与 UI 页面调用
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
export const listInterfaces: () => string;
export const probeTcpAsync: (host: string, port: number, timeoutMs: number, peekMs?: number) => Promise<string>;
export const discoverHdcUdpAsync: (timeoutMs?: number) => Promise<string>;
export const discoverHdcLoopbackAsync: (hintPort?: number) => Promise<string>;
export const hdcConnectAsync: (host: string, port: number, timeoutMs: number) => Promise<number>;
export const hdcSendHandshake: (
  fd: number,
  sessionId: number,
  authType: number,
  connectKey: string,
  bufBase64: string,
  version: string
) => number;
export const hdcSendCommand: (
  fd: number,
  channelId: number,
  commandFlag: number,
  payloadBase64: string
) => number;
export const hdcRecvFrameAsync: (fd: number, timeoutMs: number) => Promise<string>;
export const hdcSendFileAsync: (
  fd: number,
  channelId: number,
  localPath: string,
  remotePath: string,
  timeoutMs: number
) => Promise<string>;
export const hdcClose: (fd: number) => void;
export const rewriteHapBundleAsync: (
  inputHapPath: string,
  outputHapPath: string,
  newBundleName: string,
  newVersionCode?: number,
  newVersionName?: string
) => Promise<string>;
export const signHapAsync: (configJson: string) => Promise<string>;
export const benchSelfSignAsync: (
  workDir: string,
  inputHapPath: string,
  newBundleName: string
) => Promise<string>;
export const generateKeyAndCsrAsync: (configJson: string) => Promise<string>;
export const inspectCertAsync: (configJson: string) => Promise<string>;
export const inspectProfileAsync: (p7bPath: string, expectedPubKeySha256?: string) => Promise<string>;
export const devecoStartOAuthLoopbackAsync: (configJson?: string) => Promise<string>;
export const devecoAwaitOAuthLoginAsync: (sessionPath: string) => Promise<string>;
export const devecoCancelOAuthLogin: () => void;
export const devecoGetSessionStatus: (sessionPath: string) => string;
export const devecoRefreshSessionAsync: (sessionPath: string) => Promise<string>;
export const devecoListCertsAsync: (sessionPath: string) => Promise<string>;
export const devecoDeleteCertAsync: (sessionPath: string, certId: string) => Promise<string>;
export const devecoPairKeystoreAsync: (configJson: string) => Promise<string>;
export const devecoListDevicesAsync: (sessionPath: string) => Promise<string>;
export const devecoRegisterDeviceAsync: (configJson: string) => Promise<string>;
export const devecoIssueDebugCertAsync: (configJson: string) => Promise<string>;
export const devecoIssueDebugProfileAsync: (configJson: string) => Promise<string>;
export const devecoAutoSignAppAsync: (configJson: string) => Promise<string>;
export const readHapInfoAsync: (hapPath: string) => Promise<string>;
