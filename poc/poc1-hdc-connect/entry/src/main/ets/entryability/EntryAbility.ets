/**
 * [INPUT]: 依赖 @kit.AbilityKit、@kit.ArkUI、@kit.PerformanceAnalysisKit、HdcClient、HdcDiscovery、CredentialStore 与 DevEcoOAuthService
 * [OUTPUT]: 导出 ArkDock UIAbility，支持 want.parameters 触发 probe / discover / hdc / install / bench_resign / gen_csr / inspect_creds / resign_install / oauth_status / deveco_auto_sign
 * [POS]: poc/poc1-hdc-connect 应用入口，管理文件目录注入与命令行无感自动化验证
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import poc1probe from 'libpoc1probe.so';
import { HdcClient } from '../hdc/HdcClient';
import { discoverHdcPort, runParallelTcpProbe } from '../hdc/HdcDiscovery';
import { CredentialStore } from '../provision/CredentialStore';
import { AutoProvisionFlow } from '../provision/AutoProvisionFlow';
import { DevEcoOAuthService } from '../provision/DevEcoOAuthService';
import { DevEcoProvisionApiAdapter } from '../provision/DevEcoProvisionApiAdapter';
import { createEmptyOAuthConfig, OAuthClient } from '../provision/OAuthClient';
import { OAuthTokenStore } from '../provision/OAuthTokenStore';

const DOMAIN = 0xD001;
const TAG = 'ArkDockPoC1';

export default class EntryAbility extends UIAbility {
  private runAutoActionIfRequested(want: Want): void {
    const filesDir = this.context.filesDir;
    AppStorage.setOrCreate('filesDir', filesDir);

    const action = want.parameters?.['action'] !== undefined ? String(want.parameters['action']) : '';

    if (action === 'discover') {
      AppStorage.setOrCreate('autoReport', '正在执行 T1.3 自动发现无线调试端口 (127.0.0.1 指纹扫口) ...');
      discoverHdcPort(this.context, 2200, (progress: string) => {
        AppStorage.setOrCreate('autoReport', progress);
      }).then((res) => {
        if (res.found && res.port > 0) {
          AppStorage.setOrCreate('autoPort', String(res.port));
        }
        hilog.info(
          DOMAIN,
          TAG,
          'DISCOVER_RESULT=found:%{public}s port:%{public}d source:%{public}s mdnsCount:%{public}d',
          String(res.found),
          res.port,
          res.source,
          res.mdnsItems.length
        );
      });
      return;
    }

    if (action === 'bench_resign') {
      const inHap = String(want.parameters?.['inHap'] ?? `${filesDir}/test_install.hap`);
      const newBundle = String(want.parameters?.['newBundle'] ?? 'dev.arkdock.u2026poc2.bench');
      const workDir = `${filesDir}/poc2_bench`;
      AppStorage.setOrCreate('autoReport', `正在端侧零 JVM 执行 T2.2 改包名 + T2.1 fs-verity 重签基准...\n输入: ${inHap}\n目标包名: ${newBundle}`);
      poc1probe.benchSelfSignAsync(workDir, inHap, newBundle).then((resJson: string) => {
        AppStorage.setOrCreate('autoReport', `=== PoC-2 端侧原生重签结果 ===\n${resJson}`);
        hilog.info(DOMAIN, TAG, 'BENCH_RESIGN_RESULT=%{public}s', resJson);
      });
      return;
    }

    if (action === 'oauth_status') {
      const tokenStore = new OAuthTokenStore(filesDir);
      const oauthClient = new OAuthClient(createEmptyOAuthConfig(), tokenStore);
      const devecoSvc = new DevEcoOAuthService(filesDir);
      const flow = new AutoProvisionFlow(
        new CredentialStore(filesDir),
        oauthClient,
        new DevEcoProvisionApiAdapter(devecoSvc)
      );
      const devecoStatus = devecoSvc.getSessionStatus();
      const summaryObj: Record<string, Object> = {
        'providerId': flow.id,
        'adapterName': flow.getAdapter().name,
        'devecoSession': devecoStatus,
        'legacyTokenStatus': tokenStore.getStatus()
      };
      const summary = JSON.stringify(summaryObj);
      AppStorage.setOrCreate('autoReport', `=== DevEco OAuth & 自动签发状态 ===\n${summary}`);
      hilog.info(DOMAIN, TAG, 'OAUTH_STATUS=%{public}s', summary);
      return;
    }

    if (action === 'deveco_auto_sign') {
      const inHap = String(want.parameters?.['inHap'] ?? `${filesDir}/test_install.hap`);
      const outHap = String(want.parameters?.['outHap'] ?? '');
      const udid = String(want.parameters?.['udid'] ?? '');
      const newBundle = String(want.parameters?.['newBundle'] ?? '');
      const deviceType = String(want.parameters?.['deviceType'] ?? 'phone');
      const autoInstall = String(want.parameters?.['autoInstall'] ?? 'false') === 'true';
      const portParam = Number(want.parameters?.['port'] ?? 0);
      this.runDevEcoAutoSignHeadless(filesDir, inHap, outHap, udid, newBundle, deviceType, autoInstall, portParam);
      return;
    }

    if (action === 'gen_csr') {
      const overwrite = String(want.parameters?.['overwrite'] ?? 'false') === 'true';
      const store = new CredentialStore(filesDir);
      AppStorage.setOrCreate('autoReport', '正在端侧零 JVM 生成/复用 ECDSA P-256 .p12 + .csr ...');
      store.prepareLocalKeyAndCsr(overwrite).then((res) => {
        const summary = JSON.stringify({
          ok: res.ok,
          reusedExisting: res.reusedExisting,
          elapsedMs: res.elapsedMs,
          pubKeySha256: res.pubKeySha256,
          csrOutPath: res.csrOutPath,
          csrLen: res.csrPem.length,
          error: res.error
        });
        AppStorage.setOrCreate('autoReport', `=== 端侧本地密钥与 CSR ===\n${summary}`);
        hilog.info(DOMAIN, TAG, 'GEN_CSR_RESULT=%{public}s', summary);
      });
      return;
    }

    if (action === 'inspect_creds') {
      const importFile = String(want.parameters?.['importFile'] ?? '');
      const sourceName = String(want.parameters?.['sourceName'] ?? importFile);
      const udidParam = String(want.parameters?.['udid'] ?? '');
      const store = new CredentialStore(filesDir);
      if (udidParam.length > 0) {
        store.saveDeviceUdid(udidParam);
      }
      const runInspect = async (): Promise<void> => {
        const lines: string[] = [];
        if (importFile.length > 0) {
          const imp = await store.importArtifact(importFile, sourceName);
          lines.push(`IMPORT=${JSON.stringify(imp)}`);
          hilog.info(DOMAIN, TAG, 'CRED_IMPORT_RESULT=%{public}s', JSON.stringify(imp));
        }
        const snap = await store.getVaultSnapshot(udidParam);
        const snapStr = JSON.stringify(snap);
        lines.push(`VAULT=${snapStr}`);
        AppStorage.setOrCreate('autoReport', lines.join('\n'));
        hilog.info(DOMAIN, TAG, 'VAULT_SNAPSHOT=%{public}s', snapStr);
      };
      runInspect();
      return;
    }

    if (action === 'resign_install') {
      const inHap = String(want.parameters?.['inHap'] ?? `${filesDir}/clashh_release_unsigned.hap`);
      const newBundle = String(want.parameters?.['newBundle'] ?? '');
      const versionCode = Number(want.parameters?.['versionCode'] ?? 0);
      const keystoreFile = String(want.parameters?.['keystoreFile'] ?? '');
      const keystorePwd = String(want.parameters?.['keystorePwd'] ?? '');
      const keyAlias = String(want.parameters?.['keyAlias'] ?? '');
      const keyPwd = String(want.parameters?.['keyPwd'] ?? keystorePwd);
      const appCertFile = String(want.parameters?.['appCertFile'] ?? '');
      const profileFile = String(want.parameters?.['profileFile'] ?? '');
      const portParam = Number(want.parameters?.['port'] ?? 0);
      this.runFullResignAndInstall(
        filesDir,
        inHap,
        newBundle,
        versionCode,
        keystoreFile,
        keystorePwd,
        keyAlias,
        keyPwd,
        appCertFile,
        profileFile,
        portParam
      );
      return;
    }

    const rawPort = want.parameters?.['port'];
    if (rawPort === undefined || rawPort === null) {
      return;
    }
    const port = Number(rawPort);
    if (!Number.isFinite(port) || port <= 0 || port > 65535) {
      return;
    }
    AppStorage.setOrCreate('autoPort', String(port));

    const effectiveAction = action || 'probe';
    if (effectiveAction === 'hdc') {
      const cmd = String(want.parameters?.['cmd'] ?? 'id; bm get --udid');
      const client = new HdcClient(filesDir);
      AppStorage.setOrCreate('autoReport', `正在发起端侧 HDC 握手连接 ${port} ...`);
      client.connectAndExecute(port, cmd, (progress: string) => {
        AppStorage.setOrCreate('autoReport', progress);
      }).then((res) => {
        hilog.info(
          DOMAIN,
          TAG,
          'HDC_RESULT=ok:%{public}s auth:%{public}s host:%{public}s err:%{public}s outLen:%{public}d',
          String(res.ok),
          String(res.authenticated),
          res.host,
          res.error,
          res.output.length
        );
      });
      return;
    }

    if (effectiveAction === 'install') {
      const localPath = String(want.parameters?.['localPath'] ?? `${filesDir}/test_install.hap`);
      const remotePath = String(want.parameters?.['remotePath'] ?? '/data/local/tmp/arkdock_test.hap');
      const detached = String(want.parameters?.['detached'] ?? 'false') === 'true';
      const client = new HdcClient(filesDir);
      AppStorage.setOrCreate('autoReport', `正在执行 T1.2/T3.3 端侧推包自装 (${localPath} -> ${remotePath}) ...`);
      client.pushAndInstallHap(port, localPath, remotePath, detached, (progress: string) => {
        AppStorage.setOrCreate('autoReport', progress);
      }).then((res) => {
        hilog.info(
          DOMAIN,
          TAG,
          'INSTALL_RESULT=ok:%{public}s bytes:%{public}d pushMs:%{public}d rate:%{public}d err:%{public}s',
          String(res.ok),
          res.bytesSent,
          res.pushMs,
          res.rateKBps,
          res.error
        );
      });
      return;
    }

    AppStorage.setOrCreate('autoReport', `正在并行异步探测端口 ${port} ...`);
    runParallelTcpProbe(port, 1500, 120).then((report) => {
      AppStorage.setOrCreate('autoReport', report.summaryText);
      hilog.info(
        DOMAIN,
        TAG,
        'PROBE_RESULT=port:%{public}d elapsedMs:%{public}d connected:%{public}s',
        report.port,
        report.elapsedMs,
        report.connectedHosts.join(',')
      );
    });
  }

  private async runFullResignAndInstall(
    filesDir: string,
    inHap: string,
    newBundle: string,
    versionCode: number,
    keystoreFile: string,
    keystorePwd: string,
    keyAlias: string,
    keyPwd: string,
    appCertFile: string,
    profileFile: string,
    portHint: number
  ): Promise<void> {
    const logs: string[] = [];
    const emit = (msg: string): void => {
      logs.push(msg);
      hilog.info(DOMAIN, TAG, 'E2E_RESIGN_INSTALL: %{public}s', msg);
      AppStorage.setOrCreate('autoReport', logs.join('\n'));
    };

    try {
      // 未显式传参时自动从本地 CredentialStore 解析签名材料（单 .p12/.cer + 对应 bundleName 的 .p7b）
      let effKeystore = keystoreFile;
      let effKeystorePwd = keystorePwd;
      let effKeyAlias = keyAlias;
      let effKeyPwd = keyPwd;
      let effAppCert = appCertFile;
      let effProfile = profileFile;
      let effBundle = newBundle;

      if (effKeystorePwd.length === 0 || effAppCert.length === 0 || effProfile.length === 0) {
        const store = new CredentialStore(filesDir);
        const mat = await store.resolveSigningMaterial(newBundle);
        if (mat === null) {
          throw new Error('本地 CredentialStore 中缺少已配对的 .p12 / .cer / .p7b 签名材料');
        }
        effKeystore = mat.keystoreFile;
        effKeystorePwd = mat.keystorePwd;
        effKeyAlias = mat.keyAlias;
        effKeyPwd = mat.keyPwd;
        effAppCert = mat.appCertFile;
        effProfile = mat.profileFile;
        if (effBundle.length === 0) {
          effBundle = mat.bundleName;
        }
      }

      let signInput = inHap;
      if (effBundle.length > 0) {
        const rewrittenPath = `${filesDir}/e2e_rewritten.hap`;
        emit(`[Step 1/4] T2.2 动态改包名 -> ${effBundle} (versionCode=${versionCode})`);
        const rwRaw = await poc1probe.rewriteHapBundleAsync(inHap, rewrittenPath, effBundle, versionCode, '');
        emit(`[T2.2] ${rwRaw}`);
        const rw = JSON.parse(rwRaw) as Record<string, Object>;
        if (rw['ok'] !== true) {
          throw new Error(`T2.2 改包名失败: ${rwRaw}`);
        }
        signInput = rewrittenPath;
      }

      const signedPath = `${filesDir}/e2e_signed.hap`;
      emit(`[Step 2/4] T2.1 端侧零 JVM fs-verity 重签 -> ${signedPath}`);
      const signCfg: Record<string, Object> = {
        'inputHapPath': signInput,
        'outputHapPath': signedPath,
        'keystoreFile': effKeystore,
        'keystorePwd': effKeystorePwd,
        'keyAlias': effKeyAlias,
        'keyPwd': effKeyPwd,
        'appCertFile': effAppCert,
        'profileFile': effProfile,
        'signAlg': 'SHA256withECDSA',
        'signCode': true,
        'compatibleVersion': '12'
      };
      const signRaw = await poc1probe.signHapAsync(JSON.stringify(signCfg));
      emit(`[T2.1] ${signRaw}`);
      const sr = JSON.parse(signRaw) as Record<string, Object>;
      if (sr['ok'] !== true) {
        throw new Error(`T2.1 重签失败: ${signRaw}`);
      }

      let port = portHint;
      if (port <= 0) {
        emit('[Step 3/4] T1.3 自动发现本机无线调试端口...');
        const lbRaw = await poc1probe.discoverHdcLoopbackAsync(0);
        emit(`[T1.3] ${lbRaw}`);
        const lb = JSON.parse(lbRaw) as Record<string, Object>;
        port = Number(lb['port'] ?? 0);
        if (port <= 0) {
          throw new Error('T1.3 未发现无线调试端口');
        }
      }

      emit(`[Step 4/4] T1.2 端侧 HDC 推包并执行 bm install (port=${port})...`);
      const client = new HdcClient(filesDir);
      const installRes = await client.pushAndInstallHap(
        port,
        signedPath,
        '/data/local/tmp/arkdock_e2e_install.hap',
        false,
        (p: string) => {
          AppStorage.setOrCreate('autoReport', `${logs.join('\n')}\n---\n${p}`);
        }
      );
      emit(`E2E_RESULT=ok:${installRes.ok} bytes:${installRes.bytesSent} pushMs:${installRes.pushMs} err:${installRes.error}`);
    } catch (err) {
      const msg = err instanceof Error ? err.message : JSON.stringify(err);
      emit(`E2E_RESULT=ok:false err:${msg}`);
    }
  }

  private async runDevEcoAutoSignHeadless(
    filesDir: string,
    inHap: string,
    outHap: string,
    udid: string,
    newBundle: string,
    deviceType: string,
    autoInstall: boolean,
    portHint: number
  ): Promise<void> {
    const svc = new DevEcoOAuthService(filesDir);
    AppStorage.setOrCreate('autoReport', `正在执行端侧 DevEco AGC 自动签发与重签 (${inHap}) ...`);
    try {
      const res = await svc.autoSignApp({
        deviceUdid: udid,
        inputHapPath: inHap,
        outputHapPath: outHap,
        newBundleName: newBundle,
        deviceType
      });
      const resStr = JSON.stringify(res);
      AppStorage.setOrCreate('autoReport', `=== DevEco 自动签发结果 ===\n${resStr}`);
      hilog.info(DOMAIN, TAG, 'DEVECO_AUTO_SIGN_RESULT=%{public}s', resStr);
      if (autoInstall && res.ok && res.signedHapPath && res.signedHapPath.length > 0 && portHint > 0) {
        const client = new HdcClient(filesDir);
        await client.pushAndInstallHap(
          portHint,
          res.signedHapPath,
          '/data/local/tmp/arkdock_autosigned.hap',
          false,
          (p: string) => {
            AppStorage.setOrCreate('autoReport', `${resStr}\n---\n${p}`);
          }
        );
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      AppStorage.setOrCreate('autoReport', `DEVECO_AUTO_SIGN_ERROR=${msg}`);
      hilog.error(DOMAIN, TAG, 'DEVECO_AUTO_SIGN_ERROR=%{public}s', msg);
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
    this.runAutoActionIfRequested(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onNewWant');
    this.runAutoActionIfRequested(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow((winErr, winClass) => {
      if (!winErr.code && winClass) {
        winClass.setWindowKeepScreenOn(true).then(() => {
          hilog.info(DOMAIN, TAG, 'KeepScreenOn enabled for PoC debugging');
        }).catch((err: Object) => {
          hilog.error(DOMAIN, TAG, 'setWindowKeepScreenOn failed: %{public}s', JSON.stringify(err));
        });
      }
    });
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
      }
    });
  }
}
