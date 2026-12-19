export const AUTH_NONE = 0;
export const AUTH_SIGNATURE = 2;
export const AUTH_PUBLICKEY = 3;
export const AUTH_OK = 4;

export const CMD_KERNEL_HANDSHAKE = 1;
export const CMD_KERNEL_CHANNEL_CLOSE = 2;
export const CMD_KERNEL_ECHO = 9;
export const CMD_KERNEL_ECHO_RAW = 10;
export const CMD_UNITY_EXECUTE = 1001;

export const HDC_VERSION = 'Ver: 3.2.0f';

export interface RecvHandshake {
  banner: string;
  authType: number;
  sessionId: number;
  connectKey: string;
  version: string;
  bufSize: number;
  bufBase64: string;
  bufAscii: string;
}

export interface RecvFrame {
  ok: boolean;
  errno?: number;
  error?: string;
  channelId?: number;
  commandFlag?: number;
  payloadSize?: number;
  payloadBase64?: string;
  handshake?: RecvHandshake;
}

export interface SendFileResponse {
  ok: boolean;
  bytesSent: number;
  elapsedMs: number;
  rateKBps: number;
  daemonMsg: string;
  error: string;
}

export interface AuthSession {
  fd: number;
  host: string;
  pemLength: number;
}

export interface HdcExecResult {
  ok: boolean;
  host: string;
  port: number;
  authenticated: boolean;
  pemLength: number;
  output: string;
  logs: string[];
  error: string;
}

export interface HdcInstallResult {
  ok: boolean;
  host: string;
  port: number;
  bytesSent: number;
  pushMs: number;
  rateKBps: number;
  installOutput: string;
  logs: string[];
  error: string;
}

export interface NetIface {
  name: string;
  ip: string;
  up: boolean;
  running: boolean;
  loopback: boolean;
}

export interface IfaceResponse {
  ok: boolean;
  interfaces: NetIface[];
}
