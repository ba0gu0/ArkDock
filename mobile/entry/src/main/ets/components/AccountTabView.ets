import { AgcDeviceItem, CertSlot } from '../model/UiModels';

@Component
export struct AccountTabView {
  @Prop loggedIn: boolean = false;
  @Prop accountName: string = '未登录';
  @Prop accountUserId: string = '';
  @Prop @Watch('onAvatarUrlChange') accountAvatarUrl: string = '';
  @Prop realName: boolean = true;
  @State avatarLoadFailed: boolean = false;
  @State showCertFingerprint: boolean = false;

  onAvatarUrlChange(): void {
    this.avatarLoadFailed = false;
  }
  @Prop oauthSite: string = 'CN';
  @Prop certSha256: string = '';
  @Prop fullDeviceUdid: string = '';
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '41823';
  @Prop sealedCreds: Array<string> = [];
  @Prop certs: Array<CertSlot> = [];
  @Prop agcDevices: Array<AgcDeviceItem> = [];
  @Prop busyOAuth: boolean = false;
  @Prop busyCertRefresh: boolean = false;
  @Prop busyDeviceRefresh: boolean = false;
  @Prop selfVersionName: string = '2.0.0';
  @Prop selfUpdateLatest: string = '';
  @Prop selfUpdateBusy: boolean = false;
  @Prop themePref: string = 'system';
  @Prop keepOriginalBundle: boolean = true;
  @Prop useInstallCache: boolean = true;
  @Prop cacheTotalLabel: string = '0 KB';
  @Prop repoCount: number = 1;
  @StorageProp('navBarBottom') navBarBottom: number = 0;
  @StorageProp('isWideLayout') isWideLayout: boolean = false;

  onChangeOAuthSite: (site: string) => void = () => {};
  onLoginOAuth: () => void = () => {};
  onCancelOAuth: () => void = () => {};
  onOpenSignOut: () => void = () => {};
  onRefreshCerts: () => void = () => {};
  onRefreshDevices: () => void = () => {};
  onDeleteCert: (cert: CertSlot) => void = () => {};
  onOpenDesktopSync: () => void = () => {};
  onOpenHdcdConfig: () => void = () => {};
  onOpenRepoModal: () => void = () => {};
  onOpenSettingSheet: (sheet: string) => void = () => {};
  onOpenLogConsole: () => void = () => {};
  onOpenOnboarding: () => void = () => {};

  private themeLabel(): string {
    if (this.themePref === 'light') return '浅色模式';
    if (this.themePref === 'dark') return '深色模式';
    return '跟随系统';
  }

  private signPolicyLabel(): string {
    const base = this.keepOriginalBundle ? '保留原包名' : '共存包名';
    return this.useInstallCache ? `${base} · 复用缓存` : base;
  }

  private avatarInitial(): string {
    const trimmed = (this.accountName || '').trim();
    if (!this.loggedIn || trimmed.length === 0) {
      return '?';
    }
    return trimmed.slice(0, 1).toUpperCase();
  }

  private debugCertCount(): number {
    return this.certs.filter((c: CertSlot) => c.certType === '1' || !c.certType).length;
  }

  @Builder
  SettingRow(title: string, value: string, danger: boolean, action: () => void) {
    Row({ space: 8 }) {
      Text(title)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_primary'))
      Blank()
      if (value.length > 0) {
        Text(value)
          .fontSize(12.5)
          .fontColor($r('app.color.text_muted'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(12)
        .fontColor([$r('app.color.text_muted')])
    }
    .width('100%')
    .height(48)
    .alignItems(VerticalAlign.Center)
    .onClick(() => { action(); })
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        // 1. 完整账号信息名片（不脱敏）
        Column({ space: 12 }) {
          Row({ space: 12 }) {
            if (this.loggedIn && this.accountAvatarUrl.length > 0 && !this.avatarLoadFailed) {
              Image(this.accountAvatarUrl)
                .width(48)
                .height(48)
                .borderRadius(24)
                .objectFit(ImageFit.Cover)
                .backgroundColor($r('app.color.bg_surface'))
                .onError(() => { this.avatarLoadFailed = true; })
            } else {
              if (this.loggedIn) {
                Text(this.avatarInitial())
                  .width(48)
                  .height(48)
                  .fontSize(18)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Color.White)
                  .textAlign(TextAlign.Center)
                  .borderRadius(24)
                  .backgroundColor($r('app.color.primary_fill'))
              } else {
                Row() {
                  SymbolGlyph($r('sys.symbol.person_fill')).fontSize(22).fontColor([$r('app.color.brand')])
                }
                .width(48).height(48).borderRadius(16).justifyContent(FlexAlign.Center)
                .backgroundColor($r('app.color.brand_soft'))
              }
            }

            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(this.loggedIn ? this.accountName : $r('app.string.account_name'))
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .flexShrink(1)
                if (this.loggedIn) {
                  Text(this.realName ? $r('app.string.account_verified') : $r('app.string.account_unverified'))
                    .fontSize(10.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.realName ? $r('app.color.success') : $r('app.color.warn'))
                    .backgroundColor(this.realName ? $r('app.color.success_soft') : $r('app.color.warn_soft'))
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(6)
                    .maxLines(1)
                }
              }.width('100%').alignItems(VerticalAlign.Center)
              Text(this.loggedIn && this.accountUserId.length > 0
                ? $r('app.string.account_uid', this.accountUserId)
                : $r('app.string.account_note'))
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .copyOption(CopyOptions.LocalDevice)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)

            if (this.busyOAuth) {
              Button($r('app.string.account_cancel'), { type: ButtonType.Normal })
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .height(34)
                .borderRadius(10)
                .padding({ left: 14, right: 14 })
                .backgroundColor($r('app.color.danger_soft'))
                .fontColor($r('app.color.danger'))
                .onClick(() => { this.onCancelOAuth(); })
            } else if (this.loggedIn) {
              Button($r('app.string.account_again'), { type: ButtonType.Normal })
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .height(34)
                .constraintSize({ minWidth: 56 })
                .borderRadius(10)
                .padding({ left: 14, right: 14 })
                .backgroundColor($r('app.color.brand_soft'))
                .fontColor($r('app.color.brand'))
                .onClick(() => { this.onLoginOAuth(); })
            } else {
              Button($r('app.string.account_signin'), { type: ButtonType.Normal })
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .height(34)
                .constraintSize({ minWidth: 56 })
                .borderRadius(10)
                .padding({ left: 14, right: 14 })
                .backgroundColor($r('app.color.primary_fill'))
                .fontColor('#FFFFFF')
                .onClick(() => { this.onLoginOAuth(); })
            }
          }.width('100%').alignItems(VerticalAlign.Center)

          Divider().color($r('app.color.border_subtle'))

          Row() {
            Text($r('app.string.account_site')).fontSize(13).fontColor($r('app.color.text_secondary'))
            Blank()
            Row({ space: 2 }) {
              ForEach(['CN', 'DE', 'SG', 'RU'], (site: string) => {
                Button(site, { type: ButtonType.Normal })
                  .fontSize(12)
                  .fontWeight(this.oauthSite === site ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.oauthSite === site ? $r('app.color.brand') : $r('app.color.text_muted'))
                  .backgroundColor(this.oauthSite === site ? $r('app.color.bg_card') : Color.Transparent)
                  .padding(0)
                  .width(40)
                  .height(40)
                  .accessibilityDescription(this.oauthSite === site ? $r('app.string.ui_selected') :
                    $r('app.string.ui_not_selected'))
                  .borderRadius(7)
                  .onClick(() => { this.onChangeOAuthSite(site); })
              })
            }
            .padding(3)
            .borderRadius(9)
            .backgroundColor($r('app.color.bg_surface'))
          }.width('100%').alignItems(VerticalAlign.Center)

          Row() {
            Text('HUKS 保险箱').fontSize(13).fontColor($r('app.color.text_secondary'))
            Blank()
            Row({ space: 10 }) {
              ForEach([
                { key: 'debug_keystore_p12', label: '.p12' },
                { key: 'debug_cert_cer', label: '.cer' },
                { key: 'debug_profile_p7b', label: '.p7b' }
              ], (cred: Record<string, string>) => {
                Row({ space: 4 }) {
                  Row()
                    .width(6)
                    .height(6)
                    .borderRadius(3)
                    .backgroundColor(this.sealedCreds.includes(cred['key']) ? $r('app.color.success') : $r('app.color.text_muted'))
                  Text(cred['label'])
                    .fontSize(12)
                    .fontColor(this.sealedCreds.includes(cred['key']) ? $r('app.color.success') : $r('app.color.text_muted'))
                }.alignItems(VerticalAlign.Center)
              })
            }
          }.width('100%').alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding(16)
        .borderRadius(20)
        .backgroundColor($r('app.color.bg_card'))

        // 2. 同步与连接分组
        Column({ space: 0 }) {
          this.SettingRow('电脑端同步', 'USB · Wi-Fi · mDNS', false, () => { this.onOpenDesktopSync(); })
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow('设备与调试连接', this.hdcdOnline ? `在线 :${this.hdcdPort}` : '未连接', false, () => { this.onOpenHdcdConfig(); })
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow('新手引导与系统跳转', '查看指引', false, () => { this.onOpenOnboarding(); })
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
        .borderRadius(20)
        .backgroundColor($r('app.color.bg_card'))


        // 4. 云端证书槽位与设备列表
        Column({ space: 10 }) {
          Row() {
            Text(`云端调试证书 (${this.debugCertCount()} / 3)`)
              .fontSize(14.5)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Blank()
            Text(this.busyCertRefresh ? '刷新中' : '刷新')
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.brand'))
              .onClick(() => {
                if (!this.busyCertRefresh) {
                  this.onRefreshCerts();
                }
              })
          }.width('100%')

          Text('单证书自动托管：同华为账号换调试证书不影响应用数据；满 3 槽且本地无私钥时，签名会自动替换最旧证书。')
            .fontSize(11.5)
            .lineHeight(16)
            .fontColor($r('app.color.text_muted'))
            .width('100%')

          if (this.certs.length === 0) {
            Text('暂无云端证书记录，首次自签安装时将自动创建')
              .fontSize(12)
              .fontColor($r('app.color.text_muted'))
              .width('100%')
          } else {
            ForEach(this.certs, (cert: CertSlot, idx: number) => {
              if (idx > 0) {
                Divider().color($r('app.color.border_subtle'))
              }
              Row({ space: 8 }) {
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Text(cert.name || cert.id)
                      .fontSize(13.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .constraintSize({ maxWidth: '72%' })
                    if (cert.paired || cert.canDirectUse) {
                      Text('当前可用')
                        .fontSize(10.5)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.success'))
                        .backgroundColor($r('app.color.success_soft'))
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(999)
                    }
                  }.alignItems(VerticalAlign.Center)
                  Text(`到期 ${cert.exp || '未知'} · ${cert.paired || cert.canDirectUse ? '本机私钥已托管' : '云端槽位'}`)
                    .fontSize(11.5)
                    .fontColor($r('app.color.text_muted'))
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                if (cert.certType && cert.certType !== '1') {
                  Text('发布 · 只读')
                    .fontSize(11.5)
                    .fontColor($r('app.color.text_muted'))
                } else {
                  Button('删除', { type: ButtonType.Normal })
                    .fontSize(11.5)
                    .height(28)
                    .borderRadius(8)
                    .backgroundColor($r('app.color.danger_soft'))
                    .fontColor($r('app.color.danger'))
                    .onClick(() => { this.onDeleteCert(cert); })
                }
              }.width('100%').padding({ top: 6, bottom: 6 }).alignItems(VerticalAlign.Center)
            })
          }

          if (this.certSha256.length > 0) {
            Divider().color($r('app.color.border_subtle'))
            Row() {
              Text('当前签名证书 SHA-256 指纹')
                .fontSize(12.5)
                .fontColor($r('app.color.text_secondary'))
              Blank()
              Text(this.showCertFingerprint ? '收起' : '查看')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.brand'))
                .onClick(() => { this.showCertFingerprint = !this.showCertFingerprint; })
            }.width('100%')
            if (this.showCertFingerprint) {
              Text(this.certSha256)
                .fontSize(11.5)
                .lineHeight(17)
                .fontColor($r('app.color.text_secondary'))
                .copyOption(CopyOptions.LocalDevice)
                .width('100%')
                .padding(10)
                .borderRadius(10)
                .backgroundColor($r('app.color.bg_page'))
            }
          }

          if (this.agcDevices.length > 0) {
            Divider().color($r('app.color.border_subtle'))
            Row() {
              Text(`AGC 注册设备 (${this.agcDevices.length})`)
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text(this.busyDeviceRefresh ? '同步中' : '刷新设备')
                .fontSize(12)
                .fontColor($r('app.color.brand'))
                .onClick(() => {
                  if (!this.busyDeviceRefresh) {
                    this.onRefreshDevices();
                  }
                })
            }.width('100%')

            Column({ space: 6 }) {
              ForEach(this.agcDevices, (dev: AgcDeviceItem) => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(dev.deviceName || '未命名设备')
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${dev.deviceType || '设备'} · ${dev.shortUdid || dev.udid}`)
                      .fontSize(11)
                      .fontColor($r('app.color.text_muted'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Text('已注册')
                    .fontSize(11)
                    .fontColor($r('app.color.success'))
                }
                .width('100%')
                .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                .borderRadius(10)
                .backgroundColor($r('app.color.bg_page'))
                .alignItems(VerticalAlign.Center)
              }, (dev: AgcDeviceItem) => dev.id || dev.udid)
            }.width('100%')
          }
        }
        .width('100%')
        .padding(15)
        .borderRadius(20)
        .backgroundColor($r('app.color.bg_card'))

        // 5. 应用与偏好分组（每项独立弹出对应单项配置抽屉）
        Column({ space: 0 }) {
          this.SettingRow('软件源配置', `${this.repoCount} 个源`, false, () => { this.onOpenRepoModal(); })
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow('外观主题', this.themeLabel(), false, () => { this.onOpenSettingSheet('theme'); })
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow('签名与安装策略', this.signPolicyLabel(), false, () => { this.onOpenSettingSheet('sign_policy'); })
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow('存储与缓存清理', this.cacheTotalLabel, false, () => { this.onOpenSettingSheet('cache'); })
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow(
            '检查应用更新',
            this.selfUpdateBusy
              ? '检查中…'
              : (this.selfUpdateLatest && this.selfUpdateLatest !== this.selfVersionName
                ? `可更新 v${this.selfUpdateLatest}`
                : `v${this.selfVersionName}`),
            false,
            () => { this.onOpenSettingSheet('update'); }
          )
          Divider().color($r('app.color.border_subtle'))
          this.SettingRow('运行日志与诊断', '', false, () => { this.onOpenLogConsole(); })
          if (this.loggedIn) {
            Divider().color($r('app.color.border_subtle'))
            this.SettingRow('退出 / 注销当前账号', '', true, () => { this.onOpenSignOut(); })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
        .borderRadius(20)
        .backgroundColor($r('app.color.bg_card'))
      }
      .width('100%')
      .padding({ top: 4, bottom: this.isWideLayout ? 16 : 92 + Math.max(10, this.navBarBottom) })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }
}
