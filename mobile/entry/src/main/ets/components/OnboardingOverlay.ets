@Component
export struct OnboardingOverlay {
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '41823';
  @Prop busyDiscoverHdcd: boolean = false;
  @Prop hdcdDiscoverProgress: number = 0;
  @Prop hdcdDiscoverStage: string = '';
  @State step: number = 0;
  @State devModeReady: boolean = false;
  @StorageProp('statusBarTop') statusBarTop: number = 0;
  @StorageProp('sheetBottomInset') sheetBottomInset: number = 0;

  onOpenSystemAbout: () => void = () => {};
  onOpenDevOptions: () => void = () => {};
  onAutoDiscoverHdcd: () => void = () => {};
  onOpenDesktopSync: () => void = () => {};
  onLoginHuawei: () => void = () => {};
  onFinish: () => void = () => {};

  private isDevReady(): boolean {
    return this.hdcdOnline || this.devModeReady;
  }

  @Builder
  StepBadge(text: string, done: boolean) {
    Text(text)
      .width(24)
      .height(24)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .textAlign(TextAlign.Center)
      .borderRadius(12)
      .backgroundColor(done ? $r('app.color.success_soft') : $r('app.color.brand_soft'))
      .fontColor(done ? $r('app.color.success') : $r('app.color.brand'))
  }

  @Builder
  StepWelcome() {
    Column({ space: 18 }) {
      Blank()
      Image($r('app.media.icon'))
        .objectFit(ImageFit.Contain)
        .width(96)
        .height(96)

      Column({ space: 8 }) {
        Text($r('app.string.welcome_title'))
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text($r('app.string.welcome_summary'))
          .fontSize(14)
          .lineHeight(22)
          .textAlign(TextAlign.Center)
          .fontColor($r('app.color.text_secondary'))
      }

      Row({ space: 6 }) {
        Row().width(22).height(7).borderRadius(4).backgroundColor($r('app.color.primary_fill'))
        Row().width(7).height(7).borderRadius(4).backgroundColor($r('app.color.bg_surface'))
        Row().width(7).height(7).borderRadius(4).backgroundColor($r('app.color.bg_surface'))
      }
      Blank()

      Button($r('app.string.welcome_start'), { type: ButtonType.Normal })
        .width('100%')
        .height(46)
        .borderRadius(10)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .backgroundColor($r('app.color.primary_fill'))
        .fontColor('#FFFFFF')
        .onClick(() => { this.step = 1; })
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  StepDebugGuide() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(this.isDevReady() ? '开启无线调试' : '第一步：开启开发者模式')
          .fontSize(21)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text(this.isDevReady()
          ? '检测到开发者模式已就绪，可直接跳转开发者选项开启无线调试'
          : '点击下方按钮直达系统信息页，连点「软件版本」7 次即可开启')
          .fontSize(13)
          .lineHeight(20)
          .textAlign(TextAlign.Center)
          .fontColor($r('app.color.text_secondary'))
      }.width('100%').margin({ top: 10 })

      Column({ space: 10 }) {
        Row({ space: 10 }) {
          this.StepBadge(this.isDevReady() ? '✓' : '1', this.isDevReady())
          Column({ space: 3 }) {
            Text(this.isDevReady() ? '开发者模式已激活' : '前往「系统设置 → 关于本机」')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text(this.isDevReady()
              ? '可直接点击下方按钮直达开发者模式界面'
              : '连续点击「软件版本」7 次开启开发者选项')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.bg_card'))

        Row({ space: 10 }) {
          this.StepBadge(this.hdcdOnline ? '✓' : '2', this.hdcdOnline)
          Column({ space: 3 }) {
            Text(this.hdcdOnline ? `无线调试已在线 (:${this.hdcdPort})` : '开启「无线调试」并允许当前网络')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text('返回方舟坞后会自动探测本机回环调试端口')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.bg_card'))
      }.width('100%')

      Column({ space: 10 }) {
        if (!this.isDevReady()) {
          Button('前往系统信息（关于本机）', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .backgroundColor($r('app.color.primary_fill'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onOpenSystemAbout(); })

          Button('我已开启开发者模式，切换直达', { type: ButtonType.Normal })
            .width('100%')
            .height(42)
            .borderRadius(10)
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.devModeReady = true; })
        } else {
          Button('直达开发者选项 / 无线调试', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .backgroundColor($r('app.color.primary_fill'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onOpenDevOptions(); })

          if (this.busyDiscoverHdcd) {
            Column({ space: 6 }) {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color($r('app.color.brand'))
                Text(this.hdcdDiscoverStage || '正在自动探测本机端口…')
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                Text(`${Math.round(this.hdcdDiscoverProgress)}%`)
                  .fontSize(11.5)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.brand'))
              }.width('100%').alignItems(VerticalAlign.Center)
              Progress({ value: this.hdcdDiscoverProgress, total: 100, type: ProgressType.Linear })
                .width('100%')
                .height(6)
                .color($r('app.color.brand'))
                .backgroundColor($r('app.color.brand_soft'))
            }
            .width('100%')
            .padding(12)
            .borderRadius(14)
            .backgroundColor($r('app.color.bg_card'))
          }

          Button(this.busyDiscoverHdcd ? '正在自动探测本机端口…' : '立即自动探测本机端口', { type: ButtonType.Normal })
            .width('100%')
            .height(42)
            .borderRadius(10)
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .enabled(!this.busyDiscoverHdcd)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onAutoDiscoverHdcd(); })
        }

        Button('下一步：同步凭据', { type: ButtonType.Normal })
          .width('100%')
          .height(42)
          .borderRadius(10)
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .backgroundColor($r('app.color.brand_soft'))
          .fontColor($r('app.color.brand'))
          .onClick(() => { this.step = 2; })
      }.width('100%')
    }
    .width('100%')
    .padding({ bottom: 4 })
  }

  @Builder
  StepSyncGuide() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text('同步账号与签名证书')
          .fontSize(21)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text('同一页面内支持 USB 直连、mDNS 自动发现、Wi-Fi 配对码扫码与离线包')
          .fontSize(13)
          .lineHeight(20)
          .textAlign(TextAlign.Center)
          .fontColor($r('app.color.text_secondary'))
      }.width('100%').margin({ top: 10 })

      Column({ space: 10 }) {
        Row({ space: 10 }) {
          this.StepBadge('1', false)
          Column({ space: 3 }) {
            Text('电脑端一站式同步（推荐）')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.brand'))
            Text('支持 USB、mDNS、Wi-Fi 扫码/配对码与 .arksync')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([$r('app.color.brand')])
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.brand_soft'))
        .onClick(() => {
          this.onFinish();
          this.onOpenDesktopSync();
        })

        Row({ space: 10 }) {
          this.StepBadge('2', false)
          Column({ space: 3 }) {
            Text('手机端直接登录华为账号')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text('支持 CN / DE / SG / RU 站点与 .p12 指纹配对')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([$r('app.color.text_muted')])
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.bg_card'))
        .onClick(() => {
          this.onFinish();
          this.onLoginHuawei();
        })
      }.width('100%')

      Button('进入方舟坞', { type: ButtonType.Normal })
        .width('100%')
        .height(46)
        .borderRadius(10)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .backgroundColor($r('app.color.primary_fill'))
        .fontColor('#FFFFFF')
        .onClick(() => { this.onFinish(); })
    }
    .width('100%')
    .padding({ bottom: 4 })
  }

  build() {
    Column() {
      Row() {
        Text(this.step === 0 ? '' : `${this.step + 1} / 3`)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_muted'))
        Blank()
        Button($r('app.string.welcome_skip'), { type: ButtonType.Normal })
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor(Color.Transparent)
          .onClick(() => { this.onFinish(); })
      }.width('100%').margin({ top: 8, bottom: 8 })

      if (this.step === 0) {
        this.StepWelcome()
      } else {
        Scroll() {
          if (this.step === 1) {
            this.StepDebugGuide()
          } else {
            this.StepSyncGuide()
          }
        }
        .align(Alignment.Top)
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .constraintSize({ maxWidth: 480 })
    .height('100%')
    .padding({ left: 20, right: 20, top: this.statusBarTop + 12, bottom: Math.max(24, this.sheetBottomInset + 12) })
    .alignSelf(ItemAlign.Center)
    .backgroundColor($r('app.color.bg_page'))
  }
}
