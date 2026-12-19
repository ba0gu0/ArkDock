/**
 * [INPUT]: 依赖 @kit.CryptoArchitectureKit、@kit.CoreFileKit、@kit.ArkTS、@kit.PerformanceAnalysisKit 与 libpoc1probe.so
 * [OUTPUT]: 导出 HdcClient 精简端侧 HDC 客户端，提供异步连接、RSA-3072 握手、shell 执行与流式 HAP 推送安装
 * [POS]: poc/poc1-hdc-connect 协议驱动层，验证 T1.2 免电脑安装闭环与 T3.3 自覆盖续签保数据
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import poc1probe from 'libpoc1probe.so';

const DOMAIN = 0xD001;
const TAG = 'ArkDockPoC1';

const AUTH_NONE = 0;
const AUTH_SIGNATURE = 2;
const AUTH_PUBLICKEY = 3;
const AUTH_OK = 4;

const CMD_KERNEL_HANDSHAKE = 1;
const CMD_KERNEL_CHANNEL_CLOSE = 2;
const CMD_KERNEL_ECHO = 9;
const CMD_KERNEL_ECHO_RAW = 10;
const CMD_UNITY_EXECUTE = 1001;

const HDC_VERSION = 'Ver: 3.2.0f';
const TLV_LEN = 16;

interface StoredKeyJson {
  pubB64: string;
  priB64: string;
}

interface RecvHandshake {
  banner: string;
  authType: number;
  sessionId: number;
  connectKey: string;
  version: string;
  bufSize: number;
  bufBase64: string;
  bufAscii: string;
}

interface RecvFrame {
  ok: boolean;
  errno?: number;
  error?: string;
  channelId?: number;
  commandFlag?: number;
  payloadSize?: number;
  payloadBase64?: string;
  handshake?: RecvHandshake;
}

interface SendFileResponse {
  ok: boolean;
  bytesSent: number;
  elapsedMs: number;
  rateKBps: number;
  daemonMsg: string;
  error: string;
}

interface AuthSession {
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

interface NetIface {
  name: string;
  ip: string;
  up: boolean;
  running: boolean;
  loopback: boolean;
}

interface IfaceResponse {
  ok: boolean;
  interfaces: NetIface[];
}

export class HdcClient {
  private readonly filesDir: string;
  private readonly b64 = new util.Base64Helper();
  private readonly encoder = new util.TextEncoder();
  private readonly decoder = util.TextDecoder.create('utf-8');

  constructor(filesDir: string) {
    this.filesDir = filesDir;
  }

  // ==========================================================================
  // 编码与 TLV 辅助
  // ==========================================================================

  private strToBytes(text: string): Uint8Array {
    return this.encoder.encodeInto(text);
  }

  private bytesToStr(bytes: Uint8Array): string {
    return this.decoder.decodeToString(bytes);
  }

  private toBase64(bytes: Uint8Array): string {
    return this.b64.encodeToStringSync(bytes);
  }

  private fromBase64(text: string): Uint8Array {
    return this.b64.decodeSync(text);
  }

  private buildTlv(tag: string, value: string): string {
    const paddedTag = tag.padEnd(TLV_LEN, ' ');
    const paddedLen = String(value.length).padEnd(TLV_LEN, ' ');
    return `${paddedTag}${paddedLen}${value}`;
  }

  private parseTlv(raw: string): Map<string, string> {
    const result = new Map<string, string>();
    let offset = 0;
    while (offset + TLV_LEN * 2 <= raw.length) {
      const tag = raw.slice(offset, offset + TLV_LEN).trim();
      const lenStr = raw.slice(offset + TLV_LEN, offset + TLV_LEN * 2).trim();
      const len = Number(lenStr);
      offset += TLV_LEN * 2;
      if (!Number.isFinite(len) || len < 0 || offset + len > raw.length) {
        break;
      }
      result.set(tag, raw.slice(offset, offset + len));
      offset += len;
    }
    return result;
  }

  // ==========================================================================
  // 持久化 RSA-3072 密钥对管理（首次生成落盘，后续复用实现免二次弹窗）
  // ==========================================================================

  private formatPublicKeyPem(spkiDer: Uint8Array): string {
    const rawB64 = this.toBase64(spkiDer);
    const lines: string[] = ['-----BEGIN PUBLIC KEY-----'];
    for (let i = 0; i < rawB64.length; i += 64) {
      lines.push(rawB64.slice(i, i + 64));
    }
    lines.push('-----END PUBLIC KEY-----');
    return `${lines.join('\n')}\n`;
  }

  private async loadOrCreateKeyPair(emit: (msg: string) => void): Promise<cryptoFramework.KeyPair> {
    const keyPath = `${this.filesDir}/hdc_rsa3072.json`;
    const generator = cryptoFramework.createAsyKeyGenerator('RSA3072|PRIMES_2');

    try {
      if (fileIo.accessSync(keyPath)) {
        const text = fileIo.readTextSync(keyPath);
        const saved = JSON.parse(text) as StoredKeyJson;
        const pubBlob: cryptoFramework.DataBlob = { data: this.fromBase64(saved.pubB64) };
        const priBlob: cryptoFramework.DataBlob = { data: this.fromBase64(saved.priB64) };
        const loaded = await generator.convertKey(pubBlob, priBlob);
        emit(`已复用持久化 RSA-3072 密钥对 (keyFile=${text.length}B)`);
        return loaded;
      }
    } catch (err) {
      emit(`读取缓存密钥失败，将重新生成: ${JSON.stringify(err)}`);
    }

    const pair = await generator.generateKeyPair();
    const pubDer = pair.pubKey.getEncoded().data;
    const priDer = pair.priKey.getEncoded().data;
    const payload: StoredKeyJson = {
      pubB64: this.toBase64(pubDer),
      priB64: this.toBase64(priDer)
    };
    const file = fileIo.openSync(keyPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(file.fd, JSON.stringify(payload));
    fileIo.closeSync(file);
    emit(`已生成并持久化新的 RSA-3072 密钥对 (SPKI DER=${pubDer.length}B)`);
    return pair;
  }

  private async signTokenRsaPssSha512Base64(
    priKey: cryptoFramework.PriKey,
    tokenBytes: Uint8Array
  ): Promise<string> {
    const signer = cryptoFramework.createSign('RSA3072|PSS|SHA512|MGF1_SHA512');
    signer.setSignSpec(cryptoFramework.SignSpecItem.PSS_SALT_LEN_NUM, 64);
    await signer.init(priKey);
    const sigBlob = await signer.sign({ data: tokenBytes });
    return this.toBase64(sigBlob.data);
  }

  // ==========================================================================
  // 三级地址候选列表：L1 127.0.0.1 -> L2 热点/WLAN 真实网卡 IP
  // ==========================================================================

  private buildCandidateHosts(preferredHost?: string): string[] {
    const hosts: string[] = [];
    if (preferredHost && preferredHost.trim().length > 0) {
      hosts.push(preferredHost.trim());
    }
    if (!hosts.includes('127.0.0.1')) {
      hosts.push('127.0.0.1');
    }
    try {
      const parsed = JSON.parse(poc1probe.listInterfaces()) as IfaceResponse;
      if (parsed.ok && parsed.interfaces) {
        const sorted = parsed.interfaces.slice().sort((a, b) => {
          const score = (n: string): number => {
            if (n.startsWith('wlan1') || n.startsWith('ap')) return 1;
            if (n.startsWith('wlan0')) return 2;
            return 3;
          };
          return score(a.name) - score(b.name);
        });
        for (const item of sorted) {
          if (item.up && item.ip && !hosts.includes(item.ip)) {
            hosts.push(item.ip);
          }
        }
      }
    } catch (_) {
      // 保留 127.0.0.1
    }
    return hosts;
  }

  // ==========================================================================
  // 公共核心：建立已鉴权 HDC 3.2.0f 会话 + 复用单通道命令执行
  // ==========================================================================

  private async openAuthenticatedSession(
    port: number,
    emit: (msg: string) => void,
    preferredHost?: string
  ): Promise<AuthSession> {
    const keyPair = await this.loadOrCreateKeyPair(emit);
    const pemPub = this.formatPublicKeyPem(keyPair.pubKey.getEncoded().data);
    const pemLength = pemPub.length;
    emit(`公钥 PEM 准备完成 (len=${pemLength} 字节，OpenHarmony 标准=625)`);

    let fd = -1;
    let connectedHost = '';
    const candidates = this.buildCandidateHosts(preferredHost);
    for (const host of candidates) {
      emit(`异步尝试 TCP 连接 ${host}:${port} ...`);
      const rc = await poc1probe.hdcConnectAsync(host, port, 2000);
      if (rc >= 0) {
        fd = rc;
        connectedHost = host;
        emit(`TCP 连接成功: ${host}:${port} (fd=${fd})`);
        break;
      }
      emit(`连接 ${host}:${port} 失败 (rc=${rc})`);
    }

    if (fd < 0) {
      throw new Error('所有候选地址均无法连接 hdcd，请确认无线调试已开启');
    }

    try {
      const sessionId = (Math.floor(Math.random() * 0x7ffffffe) + 1) >>> 0;
      const connectKey = `${connectedHost}:${port}`;

      const initTlv = this.buildTlv('authtype', '1');
      const sendRc = poc1probe.hdcSendHandshake(
        fd,
        sessionId,
        AUTH_NONE,
        connectKey,
        this.toBase64(this.strToBytes(initTlv)),
        HDC_VERSION
      );
      if (sendRc !== 0) {
        throw new Error(`发送 AUTH_NONE 失败: rc=${sendRc}`);
      }
      emit(`已发送 AUTH_NONE 握手 (sid=${sessionId}, ver=${HDC_VERSION})`);

      let authenticated = false;
      for (let step = 0; step < 12 && !authenticated; step++) {
        const frameRaw = await poc1probe.hdcRecvFrameAsync(fd, 60000);
        const frame = JSON.parse(frameRaw) as RecvFrame;
        if (!frame.ok) {
          throw new Error(`接收握手帧失败: errno=${frame.errno} ${frame.error ?? ''}`);
        }
        if (frame.commandFlag === CMD_KERNEL_CHANNEL_CLOSE) {
          emit(`收到伴随 CHANNEL_CLOSE (ch=${frame.channelId})，继续等待授权...`);
          continue;
        }
        if (frame.commandFlag !== CMD_KERNEL_HANDSHAKE || !frame.handshake) {
          emit(`跳过非握手帧: cmd=${frame.commandFlag}, ch=${frame.channelId}`);
          continue;
        }

        const hs = frame.handshake;
        emit(`收到握手帧: banner=${hs.banner}, authType=${hs.authType}, ver=${hs.version}, bufSize=${hs.bufSize}`);

        if (hs.authType === AUTH_PUBLICKEY) {
          const pubPayload = `ArkDock\x0c${pemPub}`;
          const pubRc = poc1probe.hdcSendHandshake(
            fd,
            sessionId,
            AUTH_PUBLICKEY,
            connectKey,
            this.toBase64(this.strToBytes(pubPayload)),
            HDC_VERSION
          );
          if (pubRc !== 0) {
            throw new Error(`发送 AUTH_PUBLICKEY 失败: rc=${pubRc}`);
          }
          emit('已发送 RSA-3072 公钥；若为首次连接，请在手机弹窗点击「始终允许」...');
        } else if (hs.authType === AUTH_SIGNATURE) {
          const tokenBytes = this.fromBase64(hs.bufBase64);
          emit(`收到随机挑战 token (${tokenBytes.length} 字节)，执行 RSA-3072-PSS-SHA512 签名...`);
          const sigB64 = await this.signTokenRsaPssSha512Base64(keyPair.priKey, tokenBytes);
          const sigRc = poc1probe.hdcSendHandshake(
            fd,
            sessionId,
            AUTH_SIGNATURE,
            connectKey,
            this.toBase64(this.strToBytes(sigB64)),
            HDC_VERSION
          );
          if (sigRc !== 0) {
            throw new Error(`发送 AUTH_SIGNATURE 失败: rc=${sigRc}`);
          }
          emit(`已发送签名响应 (base64 len=${sigB64.length})`);
        } else if (hs.authType === AUTH_OK) {
          const bufStr = this.bytesToStr(this.fromBase64(hs.bufBase64));
          const tlv = this.parseTlv(bufStr);
          const authStatus = tlv.get('daemonauthstatus') ?? '';
          const emgmsg = tlv.get('emgmsg') ?? '';
          const devName = tlv.get('devname') ?? '';
          emit(`AUTH_OK 状态包: status=${authStatus}, dev=${devName}, msg=${emgmsg}`);

          if (emgmsg.includes('E000002') || authStatus.toUpperCase().includes('UNAUTHORIZED')) {
            emit('设备等待弹窗授权 (E000002)，保持连接等待用户确认...');
            continue;
          }
          if (emgmsg.includes('E000003') || emgmsg.includes('E000010') || emgmsg.includes('E000001')) {
            throw new Error(`hdcd 拒绝认证: ${emgmsg}`);
          }
          authenticated = true;
          emit('🎉 HDC 握手与 RSA 鉴权通过！');
        } else {
          throw new Error(`未知 authType=${hs.authType}`);
        }
      }

      if (!authenticated) {
        throw new Error('握手循环结束但未获得 AUTH_OK');
      }

      return { fd, host: connectedHost, pemLength };
    } catch (err) {
      poc1probe.hdcClose(fd);
      throw err instanceof Error ? err : new Error(JSON.stringify(err));
    }
  }

  private async executeShellOnSession(
    fd: number,
    channelId: number,
    shellCommand: string,
    emit: (msg: string) => void,
    timeoutMs: number = 30000
  ): Promise<string> {
    const cmdPayloadBytes = this.strToBytes(`${shellCommand}\0`);
    const cmdRc = poc1probe.hdcSendCommand(
      fd,
      channelId,
      CMD_UNITY_EXECUTE,
      this.toBase64(cmdPayloadBytes)
    );
    if (cmdRc !== 0) {
      throw new Error(`发送 CMD_UNITY_EXECUTE 失败: rc=${cmdRc}`);
    }
    emit(`已下发命令 [ch=${channelId}]: ${shellCommand}`);

    const outputChunks: string[] = [];
    for (let i = 0; i < 200; i++) {
      const respRaw = await poc1probe.hdcRecvFrameAsync(fd, timeoutMs);
      const resp = JSON.parse(respRaw) as RecvFrame;
      if (!resp.ok) {
        emit(`读取命令输出结束/异常: errno=${resp.errno} ${resp.error ?? ''}`);
        break;
      }
      if (resp.commandFlag === CMD_KERNEL_ECHO_RAW && resp.payloadBase64) {
        outputChunks.push(this.bytesToStr(this.fromBase64(resp.payloadBase64)));
      } else if (resp.commandFlag === CMD_KERNEL_ECHO && resp.payloadBase64) {
        const raw = this.fromBase64(resp.payloadBase64);
        if (raw.length > 1) {
          outputChunks.push(this.bytesToStr(raw.slice(1)));
        }
      } else if (resp.commandFlag === CMD_KERNEL_CHANNEL_CLOSE && resp.channelId === channelId) {
        if (resp.payloadBase64) {
          const closeBytes = this.fromBase64(resp.payloadBase64);
          if (closeBytes.length > 0 && closeBytes[0] > 0) {
            const ack = new Uint8Array([closeBytes[0] - 1]);
            poc1probe.hdcSendCommand(fd, channelId, CMD_KERNEL_CHANNEL_CLOSE, this.toBase64(ack));
          }
        }
        emit(`命令通道已正常关闭 (ch=${channelId})`);
        break;
      }
    }
    return outputChunks.join('').trim();
  }

  // ==========================================================================
  // 业务入口 1: T1.2 握手认证 + 执行单条 shell 命令
  // ==========================================================================

  public async connectAndExecute(
    port: number,
    shellCommand: string,
    onProgress?: (msg: string) => void,
    preferredHost?: string
  ): Promise<HdcExecResult> {
    const logs: string[] = [];
    const emit = (msg: string): void => {
      logs.push(msg);
      hilog.info(DOMAIN, TAG, 'HDC_T12: %{public}s', msg);
      if (onProgress) {
        onProgress(logs.join('\n'));
      }
    };

    let session: AuthSession | null = null;
    try {
      session = await this.openAuthenticatedSession(port, emit, preferredHost);
      const fullOutput = await this.executeShellOnSession(session.fd, 1, shellCommand, emit, 15000);
      emit(`=== 命令真实输出 ===\n${fullOutput}`);
      return {
        ok: true,
        host: session.host,
        port,
        authenticated: true,
        pemLength: session.pemLength,
        output: fullOutput,
        logs,
        error: ''
      };
    } catch (err) {
      const msg = err instanceof Error ? err.message : JSON.stringify(err);
      emit(`[FAIL] ${msg}`);
      return {
        ok: false,
        host: session?.host ?? '',
        port,
        authenticated: session !== null,
        pemLength: session?.pemLength ?? 0,
        output: '',
        logs,
        error: msg
      };
    } finally {
      if (session !== null) {
        poc1probe.hdcClose(session.fd);
      }
    }
  }

  // ==========================================================================
  // 业务入口 2: T1.2 / T3.3 端侧流式推送 HAP + bm install + 清理临时文件
  // ==========================================================================

  public async pushAndInstallHap(
    port: number,
    localHapPath: string,
    remoteHapPath: string,
    detachedSelfInstall: boolean,
    onProgress?: (msg: string) => void,
    preferredHost?: string
  ): Promise<HdcInstallResult> {
    const logs: string[] = [];
    const emit = (msg: string): void => {
      logs.push(msg);
      hilog.info(DOMAIN, TAG, 'HDC_INSTALL: %{public}s', msg);
      if (onProgress) {
        onProgress(logs.join('\n'));
      }
    };

    let session: AuthSession | null = null;
    try {
      if (!fileIo.accessSync(localHapPath)) {
        throw new Error(`本地待装 HAP 不存在: ${localHapPath}`);
      }
      session = await this.openAuthenticatedSession(port, emit, preferredHost);

      emit(`开始通过端侧 HDC 推送文件: ${localHapPath} -> ${remoteHapPath}`);
      const pushRaw = await poc1probe.hdcSendFileAsync(session.fd, 2, localHapPath, remoteHapPath, 30000);
      const pushRes = JSON.parse(pushRaw) as SendFileResponse;
      emit(`[file send] ${pushRaw}`);
      if (!pushRes.ok) {
        throw new Error(`HDC 推送 HAP 失败: ${pushRes.error} ${pushRes.daemonMsg}`);
      }
      emit(`✅ 文件推送成功: ${pushRes.bytesSent}B，耗时 ${pushRes.elapsedMs}ms (${pushRes.rateKBps} KB/s)`);

      let installCmd = `bm install -p '${remoteHapPath}'; rc=$?; rm -f '${remoteHapPath}'; echo ARKDOCK_BM_RC=$rc`;
      if (detachedSelfInstall) {
        // T3.3 自覆盖续签：脱离当前进程会话执行，避免 BMS 杀死自身进程时中断安装
        installCmd =
          `setsid nohup /system/bin/sh -c "sleep 1; bm install -p '${remoteHapPath}' > /data/local/tmp/arkdock_self_install.log 2>&1; ` +
          `echo ARKDOCK_BM_RC=\\$? >> /data/local/tmp/arkdock_self_install.log; rm -f '${remoteHapPath}'" ` +
          `>/dev/null 2>&1 & echo SELF_INSTALL_DISPATCHED`;
      }

      const installOutput = await this.executeShellOnSession(session.fd, 3, installCmd, emit, 60000);
      emit(`=== bm install 输出 ===\n${installOutput}`);

      const installOk = detachedSelfInstall
        ? installOutput.includes('SELF_INSTALL_DISPATCHED')
        : (installOutput.includes('install bundle successfully') || installOutput.includes('ARKDOCK_BM_RC=0'));

      return {
        ok: installOk,
        host: session.host,
        port,
        bytesSent: pushRes.bytesSent,
        pushMs: pushRes.elapsedMs,
        rateKBps: pushRes.rateKBps,
        installOutput,
        logs,
        error: installOk ? '' : `bm install 未返回成功标志: ${installOutput}`
      };
    } catch (err) {
      const msg = err instanceof Error ? err.message : JSON.stringify(err);
      emit(`[FAIL] ${msg}`);
      return {
        ok: false,
        host: session?.host ?? '',
        port,
        bytesSent: 0,
        pushMs: 0,
        rateKBps: 0,
        installOutput: '',
        logs,
        error: msg
      };
    } finally {
      if (session !== null) {
        poc1probe.hdcClose(session.fd);
      }
    }
  }
}
