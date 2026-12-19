/**
 * [INPUT]: 依赖 @kit.AbilityKit、@kit.CoreFileKit (picker)、DevEcoOAuthService、HdcClient 与父页面共享状态 (portText/filesDir/report)
 * [OUTPUT]: 导出 AutoSignPanel ArkUI 组件，提供端侧华为浏览器 OAuth 登录、云端证书查询/删除、系统文件选择器导入 .p12/.hap、UDID 读取与 Debug/Release HAP 一键签发自装 UI
 * [POS]: poc/poc1-hdc-connect 端内 OAuth 与自动签名交互面板，与 Index.ets 底层 HDC 探针分栏解耦
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { HdcClient } from '../hdc/HdcClient';
import {
  DevEcoCertItem,
  DevEcoOAuthService,
  DevEcoSessionStatus,
  extractUdidFromBmOutput
} from '../provision/DevEcoOAuthService';

@Component
export struct AutoSignPanel {
  @Link portText: string;
  @Link report: string;
  @Link filesDir: string;

  @State isBusy: boolean = false;
  @State isOAuthListening: boolean = false;
  @State countryCode: string = 'CN';
  @State authUrlDisplay: string = '';
  @State sessionSummary: string = '未登录（点击“浏览器登录授权”完成 OAuth）';
  @State hasSession: boolean = false;

  @State remoteCerts: DevEcoCertItem[] = [];
  @State certQuotaHint: string = '提示：未知旧证书密码时直接点步骤 3 一键签名即可；ArkDock 会新建不重名调试证书，不会覆盖旧证书（个人账号最多 3 张）。';
  @State showPairForm: boolean = false;
  @State pairP12Path: string = '';
  @State pairP12Pwd: string = '';
  @State pairKeyAlias: string = 'debugkey';

  @State udidText: string = '';
  @State inputHapPath: string = '';
  @State newBundleName: string = '';
  @State hapInfoSummary: string = '未检测（支持 debug / release 两种构建包，均使用个人 Debug 证书 + UDID .p7b 签名）';
  @State lastSignedHapPath: string = '';

  private getService(): DevEcoOAuthService {
    const dir = this.filesDir || getContext(this).filesDir;
    return new DevEcoOAuthService(dir);
  }

  aboutToAppear(): void {
    const dir = this.filesDir || getContext(this).filesDir;
    if (this.inputHapPath.length === 0) {
      this.inputHapPath = `${dir}/test_install.hap`;
    }
    this.reloadSessionStatus();
  }

  private reloadSessionStatus(): void {
    try {
      const s: DevEcoSessionStatus = this.getService().getSessionStatus();
      this.hasSession = s.hasSession;
      if (s.hasSession) {
        this.sessionSummary =
          `已登录 | userId=${s.userId} | teamId=${s.teamId || s.userId} | 站点=${s.countryCode || 'CN'} | token=${s.maskedAccessToken}`;
      } else {
        this.sessionSummary = '未登录（请先点击“浏览器登录授权”）';
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.sessionSummary = `读取会话失败: ${msg}`;
    }
  }

  private async runBrowserOAuthLogin(): Promise<void> {
    if (this.isBusy) return;
    this.isBusy = true;
    this.isOAuthListening = true;
    this.authUrlDisplay = '';
    this.report = '正在解析华为 GRS 入口并启动本地 127.0.0.1 回环监听...';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const res = await this.getService().startAndLoginInBrowser(
        ctx,
        this.countryCode,
        300,
        (msg: string, authUrl?: string) => {
          this.report = msg;
          if (authUrl && authUrl.length > 0) {
            this.authUrlDisplay = authUrl;
          }
        }
      );
      this.reloadSessionStatus();
      this.report = `=== 华为 OAuth 授权结果 ===\n${JSON.stringify(res, null, 2)}`;
      if (res.ok) {
        this.authUrlDisplay = '';
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.report = `OAuth 登录异常: ${msg}`;
    } finally {
      this.isOAuthListening = false;
      this.isBusy = false;
    }
  }

  private cancelOAuthLogin(): void {
    this.getService().cancelLogin();
    this.report = '已请求取消 OAuth 本地回环监听。';
  }

  private async runRefreshToken(): Promise<void> {
    if (this.isBusy) return;
    this.isBusy = true;
    this.report = '正在使用 jwtToken 静默刷新 accessToken...';
    try {
      const res = await this.getService().refreshSession();
      this.reloadSessionStatus();
      this.report = `=== OAuth Token 刷新结果 ===\n${JSON.stringify(res, null, 2)}`;
    } finally {
      this.isBusy = false;
    }
  }

  private updateCertQuotaHint(): void {
    const debugCount = this.remoteCerts.filter((c: DevEcoCertItem) => c.certType === '1').length;
    if (debugCount >= 3) {
      this.certQuotaHint =
        `云端调试证书已达上限 (${debugCount}/3)：不会自动覆盖旧证书。请删除 1 张不再使用的旧证书，或导入已知密码的 .p12 配对复用。`;
    } else {
      this.certQuotaHint =
        `云端调试证书 ${debugCount}/3（剩余 ${3 - debugCount} 个名额）：未导入旧 .p12 时将自动新建不重名调试证书，不会覆盖已有证书。`;
    }
  }

  private async runListCerts(): Promise<void> {
    if (this.isBusy) return;
    this.isBusy = true;
    this.report = '正在查询 AGC 云端证书列表...';
    try {
      const res = await this.getService().listCerts();
      this.remoteCerts = res.ok ? res.certList : [];
      if (res.ok) {
        this.updateCertQuotaHint();
      }
      this.report = `=== AGC 云端证书列表 (${this.remoteCerts.length}) ===\n${JSON.stringify(res, null, 2)}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async runDeleteCert(certId: string): Promise<void> {
    if (this.isBusy) return;
    this.isBusy = true;
    this.report = `正在删除云端证书 certId=${certId}...`;
    try {
      const res = await this.getService().deleteCert(certId);
      const refreshed = await this.getService().listCerts();
      this.remoteCerts = refreshed.ok ? refreshed.certList : [];
      if (refreshed.ok) {
        this.updateCertQuotaHint();
      }
      this.report = `=== 删除证书结果 ===\n${JSON.stringify(res, null, 2)}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async runPickP12File(): Promise<void> {
    if (this.isBusy) return;
    this.isBusy = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.selectMode = picker.DocumentSelectMode.FILE;
      const uris: Array<string> = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        this.report = '已取消选择 .p12 密钥文件。';
        return;
      }
      this.report = `正在将所选密钥导入沙箱: ${uris[0]} ...`;
      const localPath = await this.getService().importPickedFileToSandbox(uris[0], 'creds/imported.p12');
      this.pairP12Path = localPath;
      this.report = `已导入本地 .p12 到沙箱:\n${localPath}\n请输入该 .p12 密码后点击「执行公钥指纹配对并下载 .cer」。`;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.report = `选择或导入 .p12 失败: ${msg}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async runPickHapFile(): Promise<void> {
    if (this.isBusy) return;
    this.isBusy = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.selectMode = picker.DocumentSelectMode.FILE;
      const uris: Array<string> = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        this.report = '已取消选择待签名 .hap 文件。';
        return;
      }
      this.report = `正在将所选 .hap 导入应用沙箱: ${uris[0]} ...`;
      const svc = this.getService();
      const localPath = await svc.importPickedFileToSandbox(uris[0], 'picked_input.hap');
      this.inputHapPath = localPath;
      const info = await svc.readHapInfo(localPath);
      if (info.ok) {
        this.hapInfoSummary =
          `包名=${info.bundleName} | 构建类型=${info.hapBuildType} | 版本=${info.versionName}(${info.versionCode})`;
      } else {
        this.hapInfoSummary = `解析失败: ${info.error}`;
      }
      this.report = `=== 已导入并解析 .hap ===\n沙箱路径: ${localPath}\n${JSON.stringify(info, null, 2)}`;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.report = `选择或导入 .hap 失败: ${msg}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async runPairKeystore(): Promise<void> {
    if (this.isBusy) return;
    if (this.pairP12Path.trim().length === 0 || this.pairP12Pwd.length === 0) {
      this.report = '请先选择/输入已有的本地 .p12 路径和密码（AGC 不存储私钥与密码，仅提供公钥 .cer 供配对下载）。';
      return;
    }
    this.isBusy = true;
    this.report = '正在比对本地 .p12 公钥指纹与 AGC 云端调试证书...';
    try {
      const res = await this.getService().pairLocalKeystore(
        this.pairP12Path.trim(),
        this.pairP12Pwd,
        this.pairKeyAlias.trim() || 'debugkey'
      );
      this.report = `=== 已有 .p12 与云端 .cer 配对结果 ===\n${JSON.stringify(res, null, 2)}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async runFetchDeviceUdidViaHdc(): Promise<void> {
    if (this.isBusy) return;
    const port = Number(this.portText.trim());
    if (!Number.isFinite(port) || port <= 0 || port > 65535) {
      this.report = '请先在“HDC 底层探针”页或端口框中填入有效无线调试端口。';
      return;
    }
    this.isBusy = true;
    this.report = `正在通过本机 HDC (端口 ${port}) 执行 bm get --udid 读取系统 UDID...`;
    try {
      const dir = this.filesDir || getContext(this).filesDir;
      const client = new HdcClient(dir);
      const res = await client.connectAndExecute(port, 'bm get --udid', (p: string) => {
        this.report = p;
      });
      const udid = extractUdidFromBmOutput(res.output);
      if (udid.length === 64) {
        this.udidText = udid;
        this.report = `已通过本机 HDC 获取系统 64 位 UDID:\n${udid}`;
      } else {
        this.report = `HDC 返回内容中未解析到 64 位 UDID:\n${res.output || res.error}`;
      }
    } finally {
      this.isBusy = false;
    }
  }

  private async runInspectHap(): Promise<void> {
    if (this.isBusy) return;
    const svc = this.getService();
    const trimmed = this.inputHapPath.trim();
    if (!svc.fileExists(trimmed)) {
      this.hapInfoSummary = '待签名 .hap 不存在，请点击右侧「选择 .hap」导入。';
      this.report = `文件不存在: ${trimmed}\n请先点击「选择 .hap」从手机文件管理导入安装包。`;
      return;
    }
    this.isBusy = true;
    this.report = `正在解析 HAP 元信息: ${trimmed} ...`;
    try {
      const info = await svc.readHapInfo(trimmed);
      if (info.ok) {
        this.hapInfoSummary =
          `包名=${info.bundleName} | 构建类型=${info.hapBuildType} | 版本=${info.versionName}(${info.versionCode})`;
      } else {
        this.hapInfoSummary = `解析失败: ${info.error}`;
      }
      this.report = `=== HAP 元信息 ===\n${JSON.stringify(info, null, 2)}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async runAutoSignApp(): Promise<void> {
    if (this.isBusy) return;
    if (!this.hasSession) {
      this.report = '请先完成步骤 1 华为浏览器 OAuth 登录授权。';
      return;
    }
    if (this.udidText.trim().length < 16) {
      this.report = '请先填写或通过 HDC 读取 64 位系统 UDID。';
      return;
    }
    const trimmedInput = this.inputHapPath.trim();
    if (trimmedInput.length === 0) {
      this.report = '请先点击「选择 .hap」导入待签名安装包。';
      return;
    }
    const svc = this.getService();
    if (!svc.fileExists(trimmedInput)) {
      this.report =
        `待签名 .hap 不存在: ${trimmedInput}\n请先点击「选择 .hap」从手机文件管理导入一个 .hap 包（或使用 hdc 推送到应用沙箱）。`;
      return;
    }

    const useCustomP12 = this.pairP12Path.trim().length > 0;
    const outputHapPath = `${svc.getWorkDir()}/signed_output.hap`;

    this.isBusy = true;
    this.report = '正在执行端侧全自动流程：检查/申请调试证书 -> 注册 UDID -> 签发 .p7b -> 零 JVM 重签并验签...';
    try {
      const res = await svc.autoSignApp({
        deviceUdid: this.udidText,
        inputHapPath: trimmedInput,
        outputHapPath,
        newBundleName: this.newBundleName,
        keystoreFile: useCustomP12 ? this.pairP12Path.trim() : '',
        keystorePwd: useCustomP12 && this.pairP12Pwd.length > 0 ? this.pairP12Pwd : 'ArkDockDebug123!',
        keyAlias: useCustomP12 && this.pairKeyAlias.trim().length > 0 ? this.pairKeyAlias.trim() : 'debugkey',
        reuseExistingLocalCert: true,
        deleteRemoteProfileAfterDownload: true
      });
      if (res.ok && res.signedHapPath) {
        this.lastSignedHapPath = res.signedHapPath;
        if (!res.certReused) {
          const refreshed = await svc.listCerts();
          if (refreshed.ok) {
            this.remoteCerts = refreshed.certList;
            this.updateCertQuotaHint();
          }
        }
        const summary =
          `签名成功 (${res.elapsedMs ?? 0}ms, ${res.outputBytes ?? 0} B)\n` +
          `包名: ${res.bundleName ?? ''} (${res.hapBuildType ?? ''}) | 证书: ${res.certName ?? ''} (${res.certReused ? '复用' : '新建'})\n` +
          `输出: ${res.signedHapPath}`;
        this.report = `=== 一键 UDID 自动签名成功 ===\n${summary}\n\n${JSON.stringify(res, null, 2)}`;
      } else {
        this.report = `=== 一键 UDID 自动签名失败 ===\n原因: ${res.error}\n\n${JSON.stringify(res, null, 2)}`;
      }
    } finally {
      this.isBusy = false;
    }
  }

  private async runInstallLastSignedHap(): Promise<void> {
    if (this.isBusy || this.lastSignedHapPath.length === 0) return;
    const port = Number(this.portText.trim());
    if (!Number.isFinite(port) || port <= 0 || port > 65535) {
      this.report = '请先输入有效无线调试端口再执行安装。';
      return;
    }
    this.isBusy = true;
    this.report = `正在通过本机 HDC 推包安装: ${this.lastSignedHapPath} ...`;
    try {
      const dir = this.filesDir || getContext(this).filesDir;
      const client = new HdcClient(dir);
      await client.pushAndInstallHap(
        port,
        this.lastSignedHapPath,
        '/data/local/tmp/arkdock_autosigned.hap',
        false,
        (p: string) => {
          this.report = p;
        }
      );
    } finally {
      this.isBusy = false;
    }
  }

  build() {
    Column({ space: 8 }) {
      // 1. 华为 OAuth 浏览器登录卡片
      Column({ space: 6 }) {
        Text('1. 华为账号 OAuth 授权（本地 127.0.0.1 回环监听）')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .width('100%')

        Text(this.sessionSummary)
          .fontSize(11)
          .fontColor(this.hasSession ? '#047857' : '#6B7280')
          .width('100%')

        Row({ space: 6 }) {
          Button(this.isOAuthListening ? '等待浏览器回调...' : '浏览器登录授权')
            .layoutWeight(2)
            .fontSize(12)
            .backgroundColor('#2563EB')
            .enabled(!this.isBusy)
            .onClick(() => {
              this.runBrowserOAuthLogin();
            })

          if (this.isOAuthListening) {
            Button('取消监听')
              .layoutWeight(1)
              .fontSize(12)
              .backgroundColor('#DC2626')
              .onClick(() => {
                this.cancelOAuthLogin();
              })
          } else {
            Button('刷新 Token')
              .layoutWeight(1)
              .fontSize(12)
              .backgroundColor('#4B5563')
              .enabled(!this.isBusy && this.hasSession)
              .onClick(() => {
                this.runRefreshToken();
              })
          }
        }
        .width('100%')

        if (this.authUrlDisplay.length > 0) {
          Text('提示：若浏览器全屏登录耗时较长，建议将 ArkDock 设为分屏/小窗保持回环监听活跃。长按可复制授权链接：')
            .fontSize(10)
            .fontColor('#B45309')
            .width('100%')
          Text(this.authUrlDisplay)
            .fontSize(10)
            .fontFamily('monospace')
            .maxLines(2)
            .copyOption(CopyOptions.LocalDevice)
            .width('100%')
        }
      }
      .padding(10)
      .backgroundColor('#EFF6FF')
      .borderRadius(8)
      .width('100%')

      // 2. 调试证书池与已有 .p12 配对
      Column({ space: 6 }) {
        Text('2. 调试证书池（AGC 仅存公钥 .cer，复用旧证书须提供原 .p12 + 密码）')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .width('100%')

        Text(this.certQuotaHint)
          .fontSize(11)
          .fontColor('#5B21B6')
          .width('100%')

        Row({ space: 6 }) {
          Button('查看云端证书')
            .layoutWeight(1)
            .fontSize(12)
            .backgroundColor('#0F766E')
            .enabled(!this.isBusy && this.hasSession)
            .onClick(() => {
              this.runListCerts();
            })

          Button(this.showPairForm ? '收起 .p12 配对' : '配对已有 .p12')
            .layoutWeight(1)
            .fontSize(12)
            .backgroundColor('#6D28D9')
            .enabled(!this.isBusy)
            .onClick(() => {
              this.showPairForm = !this.showPairForm;
            })
        }
        .width('100%')

        if (this.showPairForm) {
          Row({ space: 6 }) {
            TextInput({ text: this.pairP12Path, placeholder: '已有 .p12 路径（可点右侧选择文件）' })
              .fontSize(12)
              .layoutWeight(1)
              .onChange((v: string) => {
                this.pairP12Path = v;
              })
            Button('选择 .p12')
              .fontSize(12)
              .backgroundColor('#6D28D9')
              .enabled(!this.isBusy)
              .onClick(() => {
                this.runPickP12File();
              })
          }
          .width('100%')
          Row({ space: 6 }) {
            TextInput({ text: this.pairP12Pwd, placeholder: '.p12 密码' })
              .type(InputType.Password)
              .fontSize(12)
              .layoutWeight(1)
              .onChange((v: string) => {
                this.pairP12Pwd = v;
              })
            TextInput({ text: this.pairKeyAlias, placeholder: 'keyAlias' })
              .fontSize(12)
              .layoutWeight(1)
              .onChange((v: string) => {
                this.pairKeyAlias = v;
              })
          }
          .width('100%')
          Button('执行公钥指纹配对并下载 .cer')
            .fontSize(12)
            .width('100%')
            .backgroundColor('#7C3AED')
            .enabled(!this.isBusy && this.hasSession)
            .onClick(() => {
              this.runPairKeystore();
            })
        }

        if (this.remoteCerts.length > 0) {
          ForEach(this.remoteCerts, (cert: DevEcoCertItem) => {
            Row({ space: 6 }) {
              Text(`[${cert.certType === '1' ? 'Debug' : 'Release'}] ${cert.certName} (${cert.id})`)
                .fontSize(11)
                .layoutWeight(1)
                .maxLines(1)
              Button('删除')
                .fontSize(11)
                .height(26)
                .backgroundColor('#DC2626')
                .enabled(!this.isBusy)
                .onClick(() => {
                  this.runDeleteCert(cert.id);
                })
            }
            .width('100%')
          }, (cert: DevEcoCertItem) => cert.id)
        }
      }
      .padding(10)
      .backgroundColor('#F5F3FF')
      .borderRadius(8)
      .width('100%')

      // 3. 按系统 UDID 签名 Debug / Release HAP
      Column({ space: 6 }) {
        Text('3. 按系统 UUID (UDID) 签发并签名 Debug / Release App')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .width('100%')

        Row({ space: 6 }) {
          TextInput({ text: this.udidText, placeholder: '64 位系统 UDID' })
            .fontSize(12)
            .layoutWeight(1)
            .onChange((v: string) => {
              this.udidText = v;
            })
          Button('HDC 读取')
            .fontSize(12)
            .backgroundColor('#059669')
            .enabled(!this.isBusy)
            .onClick(() => {
              this.runFetchDeviceUdidViaHdc();
            })
        }
        .width('100%')

        Row({ space: 6 }) {
          TextInput({ text: this.inputHapPath, placeholder: '待签名 .hap 路径（点击右侧选择手机内 .hap）' })
            .fontSize(12)
            .layoutWeight(1)
            .onChange((v: string) => {
              this.inputHapPath = v;
            })
          Button('选择 .hap')
            .fontSize(12)
            .backgroundColor('#2563EB')
            .enabled(!this.isBusy)
            .onClick(() => {
              this.runPickHapFile();
            })
        }
        .width('100%')

        TextInput({ text: this.newBundleName, placeholder: '可选：改写目标包名 bundleName（留空沿用原包名）' })
          .fontSize(12)
          .onChange((v: string) => {
            this.newBundleName = v;
          })

        Text(this.hapInfoSummary)
          .fontSize(11)
          .fontColor('#4B5563')
          .width('100%')

        Row({ space: 6 }) {
          Button('检测 HAP 类型')
            .layoutWeight(1)
            .fontSize(12)
            .backgroundColor('#4B5563')
            .enabled(!this.isBusy)
            .onClick(() => {
              this.runInspectHap();
            })

          Button('一键按 UDID 签名')
            .layoutWeight(2)
            .fontSize(12)
            .backgroundColor('#059669')
            .enabled(!this.isBusy && this.hasSession)
            .onClick(() => {
              this.runAutoSignApp();
            })
        }
        .width('100%')

        if (this.lastSignedHapPath.length > 0) {
          Button('通过本机 HDC 安装已签名 HAP')
            .width('100%')
            .fontSize(12)
            .backgroundColor('#D97706')
            .enabled(!this.isBusy)
            .onClick(() => {
              this.runInstallLastSignedHap();
            })
        }
      }
      .padding(10)
      .backgroundColor('#ECFDF5')
      .borderRadius(8)
      .width('100%')
    }
    .width('100%')
  }
}
