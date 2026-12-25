import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { DevEcoOAuthService } from '../provision/DevEcoOAuthService';
import { ArkDockDb } from '../storage/ArkDockDb';

export interface PairP12MatchedInfo {
  msg: string;
  certId: string;
  certName: string;
  pubKeySha256: string;
}

@Component
export struct PairP12Dialog {
  @Link visible: boolean;
  @Prop filesDir: string = '';
  onPaired: (info: PairP12MatchedInfo) => void = () => {};
  onToast: (msg: string) => void = () => {};

  @State p12Path: string = '';
  @State p12Pwd: string = '';
  @State keyAlias: string = 'debugkey';
  @State busy: boolean = false;
  @State statusMsg: string = '';

  private async pickP12(): Promise<void> {
    if (this.busy || !this.filesDir) {
      return;
    }
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (!ctx) {
      this.onToast('上下文未就绪');
      return;
    }
    this.busy = true;
    try {
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.selectMode = picker.DocumentSelectMode.FILE;
      const uris: Array<string> = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        return;
      }
      const svc = new DevEcoOAuthService(this.filesDir);
      const localPath = await svc.importPickedFileToSandbox(uris[0], 'creds/imported.p12');
      this.p12Path = localPath;
      this.statusMsg = '已导入 .p12，可输入密码或留空自动尝试默认口令（storePassword == keyPassword）';
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.statusMsg = `导入失败: ${msg}`;
    } finally {
      this.busy = false;
    }
  }

  private async buildPasswordCandidates(): Promise<Array<string>> {
    if (this.p12Pwd.length > 0) {
      return [this.p12Pwd];
    }
    const list: Array<string> = [];
    if (ArkDockDb.isReady()) {
      const saved = await ArkDockDb.getSetting('syncedKeystorePwd', '');
      if (saved.length > 0) {
        list.push(saved);
      }
    }
    const defaults: Array<string> = ['123456', '000000', '123456Abc', 'arkdock_debug_2026'];
    for (let i = 0; i < defaults.length; i++) {
      if (!list.includes(defaults[i])) {
        list.push(defaults[i]);
      }
    }
    return list;
  }

  private buildAliasCandidates(): Array<string> {
    const trimmed = this.keyAlias.trim();
    const list: Array<string> = trimmed.length > 0 ? [trimmed] : [];
    const defaults: Array<string> = ['debugkey', 'debugKey'];
    for (let i = 0; i < defaults.length; i++) {
      if (!list.includes(defaults[i])) {
        list.push(defaults[i]);
      }
    }
    return list;
  }

  private async runPair(): Promise<void> {
    if (this.busy || !this.filesDir) {
      return;
    }
    if (!this.p12Path.trim()) {
      this.onToast('请先选择本地 .p12 私钥文件');
      return;
    }
    this.busy = true;
    this.statusMsg = this.p12Pwd.length > 0
      ? '正在比对公钥指纹并匹配 AGC 云端调试证书…'
      : '口令留空，正在按 storePassword == keyPassword 自动尝试默认口令…';
    try {
      const svc = new DevEcoOAuthService(this.filesDir);
      const pwds = await this.buildPasswordCandidates();
      const aliases = this.buildAliasCandidates();
      let lastErr = '';
      for (let i = 0; i < pwds.length; i++) {
        const pwd = pwds[i];
        for (let j = 0; j < aliases.length; j++) {
          const alias = aliases[j];
          const res = await svc.pairLocalKeystore(this.p12Path.trim(), pwd, alias, pwd);
          if (res.ok && res.matched) {
            const targetP12 = `${svc.getWorkDir()}/arkdock_debug.p12`;
            if (this.p12Path.trim() !== targetP12) {
              try {
                fs.copyFileSync(this.p12Path.trim(), targetP12);
              } catch {
                // 保留原路径继续
              }
            }
            if (ArkDockDb.isReady()) {
              await ArkDockDb.setSetting('syncedKeystorePwd', pwd);
              await ArkDockDb.setSetting('syncedKeyAlias', alias);
            }
            const msg = `已配对云端证书 ${res.certName || res.certId}（别名 ${alias}）`;
            this.visible = false;
            this.onPaired({
              msg,
              certId: res.certId || '',
              certName: res.certName || '',
              pubKeySha256: res.pubKeySha256 || ''
            });
            return;
          }
          lastErr = res.error || '';
        }
      }
      this.statusMsg = lastErr || '未在 AGC 云端找到匹配该公钥指纹的调试证书（请核对密码后重试）';
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.statusMsg = `配对异常: ${msg}`;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      Blank().onClick(() => { if (!this.busy) { this.visible = false; } })

      Column({ space: 12 }) {
        Row()
          .width(38)
          .height(4)
          .borderRadius(2)
          .backgroundColor($r('app.color.bg_surface'))

        Column({ space: 4 }) {
          Text('导入 .p12 配对云端证书')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text('云端 3 张调试证书已满时，按公钥指纹自动拉回对应 .cer 复用')
            .fontSize(12.5)
            .fontColor($r('app.color.text_secondary'))
        }.alignItems(HorizontalAlign.Start).width('100%')

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 5 }) {
              Text('私钥文件').fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_secondary'))
              Row({ space: 8 }) {
                TextInput({ placeholder: '已导入的 .p12 沙箱路径', text: this.p12Path })
                  .layoutWeight(1)
                  .height(42)
                  .fontSize(13)
                  .borderRadius(12)
                  .fontColor($r('app.color.text_primary'))
                  .backgroundColor($r('app.color.bg_input'))
                  .onChange((v: string) => { this.p12Path = v; })
                Button('选择文件', { type: ButtonType.Normal })
                  .fontSize(12.5)
                  .height(42)
                  .borderRadius(10)
                  .enabled(!this.busy)
                  .backgroundColor($r('app.color.brand_soft'))
                  .fontColor($r('app.color.brand'))
                  .onClick(() => { void this.pickP12(); })
              }.width('100%')
            }.alignItems(HorizontalAlign.Start).width('100%')

            Column({ space: 5 }) {
              Text('密钥库密码').fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_secondary'))
              TextInput({ placeholder: '输入密钥库密码', text: this.p12Pwd })
                .type(InputType.Password)
                .height(42)
                .fontSize(13)
                .borderRadius(12)
                .fontColor($r('app.color.text_primary'))
                .backgroundColor($r('app.color.bg_input'))
                .onChange((v: string) => { this.p12Pwd = v; })
            }.alignItems(HorizontalAlign.Start).width('100%')

            Column({ space: 5 }) {
              Text('密钥别名').fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_secondary'))
              TextInput({ placeholder: '默认 debugkey', text: this.keyAlias })
                .height(42)
                .fontSize(13)
                .borderRadius(12)
                .fontColor($r('app.color.text_primary'))
                .backgroundColor($r('app.color.bg_input'))
                .onChange((v: string) => { this.keyAlias = v; })
            }.alignItems(HorizontalAlign.Start).width('100%')

            if (this.statusMsg.length > 0) {
              Text(this.statusMsg)
                .fontSize(12)
                .fontColor($r('app.color.brand'))
                .width('100%')
            }
          }.width('100%')
        }
        .constraintSize({ maxHeight: '62%' })
        .scrollBar(BarState.Off)

        Row({ space: 10 }) {
          Button('取消', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.visible = false; })
          Button(this.busy ? '配对中…' : '执行指纹配对', { type: ButtonType.Normal })
            .layoutWeight(1.5)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => { void this.runPair(); })
        }.width('100%').margin({ top: 4 })
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: 26 })
      .borderRadius({ topLeft: 28, topRight: 28 })
      .backgroundColor($r('app.color.bg_card'))
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}
