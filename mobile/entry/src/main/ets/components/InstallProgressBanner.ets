@Component
export struct InstallProgressOverlay {
  @Prop stageText: string = '';
  @Prop isStoreDownload: boolean = false;
  @Prop isInstalling: boolean = true;
  @Prop downloadPercent: number = -1;
  @Prop downloadSpeedText: string = '';
  @Prop downloadSizeText: string = '';
  @Prop resultState: string = 'idle'; // 'idle' | 'success' | 'error'
  @Prop resultTitle: string = '';
  @Prop resultAppName: string = '';
  @Prop resultBundle: string = '';
  @Prop resultVersion: string = '';
  @Prop resultDetail: string = '';

  onLaunchInstalled: (bundleName: string) => void = () => {};
  onConfirmClose: () => void = () => {};

  private isPcPushTransfer(): boolean {
    const s = this.stageText || '';
    return s.includes('电脑推送') || s.includes('校验电脑包');
  }

  private isTransferOnlyFlow(): boolean {
    return this.isPcPushTransfer() || (this.isStoreDownload && !this.isInstalling);
  }

  private parseStepIndex(): number {
    if (this.resultState === 'success') {
      return 4;
    }
    const s = this.stageText || '';
    if (this.isPcPushTransfer()) {
      if (s.includes('入库') || s.includes('自签列表')) return 3;
      if (s.includes('校验')) return 2;
      return 1;
    }
    const match = s.match(/(\d)\s*\/\s*4/);
    if (match && match[1]) {
      return Number(match[1]);
    }
    if (this.isStoreDownload || s.includes('下载') || s.includes('Release')) {
      return 1;
    }
    if (s.includes('检查本机') || s.includes('校验本机') || s.includes('UDID')) {
      return 2;
    }
    if (s.includes('签名') || s.includes('签发') || s.includes('Token')) {
      return 3;
    }
    if (s.includes('安装') || s.includes('推送') || s.includes('HDC') || s.includes('bm')) {
      return 4;
    }
    return 1;
  }

  private progressPercent(): number {
    if (this.resultState === 'success') {
      return 100;
    }
    const step = this.parseStepIndex();
    if (step === 1) return 22;
    if (step === 2) return 45;
    if (step === 3) return 74;
    if (step === 4) return 92;
    return 35;
  }

  private headerTitle(): string {
    if (this.resultState === 'success') {
      return this.resultTitle || '安装成功';
    }
    if (this.resultState === 'error') {
      return this.resultTitle || '安装未完成';
    }
    const s = this.stageText || '';
    if (this.isPcPushTransfer()) {
      return '正在接收电脑推送';
    }
    if (this.isStoreDownload || s.includes('下载') || s.includes('Release')) {
      return '正在下载安装包';
    }
    if (s.includes('推送') || s.includes('安装至本机')) {
      return '正在推送并安装';
    }
    return '正在签名并安装';
  }

  private stepBadgeText(): string {
    if (this.resultState === 'success') {
      return '已完成';
    }
    if (this.resultState === 'error') {
      return '失败';
    }
    if (this.isTransferOnlyFlow()) {
      if (this.isPcPushTransfer()) {
        return (this.stageText || '').includes('校验') ? '校验中' : '接收中';
      }
      return '下载中';
    }
    const step = this.parseStepIndex();
    return `${step} / 4`;
  }

  private transferProgressText(): string {
    const parts: Array<string> = [];
    if (this.downloadPercent >= 0) {
      parts.push(`${this.downloadPercent}%`);
    }
    if (this.downloadSpeedText.length > 0) {
      parts.push(this.downloadSpeedText);
    }
    if (this.downloadSizeText.length > 0) {
      parts.push(this.downloadSizeText);
    }
    if (parts.length === 0) {
      return '';
    }
    const prefix = this.isPcPushTransfer() ? '传输进度' : '下载进度';
    return `${prefix}：${parts.join(' · ')}`;
  }

  @Builder
  StepPill(idx: number, label: string) {
    Row({ space: 4 }) {
      Row()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(
          this.resultState === 'success'
            ? $r('app.color.success')
            : (this.parseStepIndex() >= idx ? $r('app.color.brand') : $r('app.color.border_subtle'))
        )
      Text(label)
        .fontSize(11)
        .fontWeight(this.resultState === 'idle' && this.parseStepIndex() === idx ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(
          this.resultState === 'success'
            ? $r('app.color.success')
            : (this.parseStepIndex() >= idx ? $r('app.color.brand') : $r('app.color.text_muted'))
        )
    }.alignItems(VerticalAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        Stack({ alignContent: Alignment.Center }) {
          Row()
            .width(62)
            .height(62)
            .borderRadius(31)
            .backgroundColor(
              this.resultState === 'success'
                ? $r('app.color.success_soft')
                : (this.resultState === 'error' ? $r('app.color.danger_soft') : $r('app.color.brand_soft'))
            )
          if (this.resultState === 'success') {
            Text('✓')
              .width(42)
              .height(42)
              .borderRadius(21)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .textAlign(TextAlign.Center)
              .fontColor('#FFFFFF')
              .backgroundColor($r('app.color.success'))
          } else if (this.resultState === 'error') {
            Text('!')
              .width(42)
              .height(42)
              .borderRadius(21)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .textAlign(TextAlign.Center)
              .fontColor('#FFFFFF')
              .backgroundColor($r('app.color.danger'))
          } else {
            LoadingProgress()
              .width(38)
              .height(38)
              .color($r('app.color.brand'))
          }
        }

        Row({ space: 8 }) {
          Text(this.headerTitle())
            .fontSize(17.5)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text(this.stepBadgeText())
            .fontSize(11.5)
            .fontWeight(FontWeight.Bold)
            .fontColor(
              this.resultState === 'success'
                ? $r('app.color.success')
                : (this.resultState === 'error' ? $r('app.color.danger') : $r('app.color.brand'))
            )
            .backgroundColor(
              this.resultState === 'success'
                ? $r('app.color.success_soft')
                : (this.resultState === 'error' ? $r('app.color.danger_soft') : $r('app.color.brand_soft'))
            )
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .borderRadius(999)
        }.alignItems(VerticalAlign.Center)

        if (this.resultState !== 'idle') {
          if (this.resultAppName.length > 0 || this.resultBundle.length > 0) {
            Column({ space: 3 }) {
              Text(this.resultVersion.length > 0
                ? `${this.resultAppName || this.resultBundle} · v${this.resultVersion.replace(/^v/i, '')}`
                : (this.resultAppName || this.resultBundle))
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (this.resultBundle.length > 0) {
                Text(this.resultBundle)
                  .fontSize(11.5)
                  .fontColor($r('app.color.text_muted'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 9, bottom: 9 })
            .borderRadius(12)
            .backgroundColor($r('app.color.bg_page'))
            .alignItems(HorizontalAlign.Center)
          }

          if (this.resultDetail.length > 0) {
            Text(this.resultDetail)
              .fontSize(12.5)
              .lineHeight(18)
              .fontColor(this.resultState === 'error' ? $r('app.color.danger') : $r('app.color.text_secondary'))
              .textAlign(TextAlign.Center)
              .width('100%')
          }
        } else {
          Text(this.stageText || '正在处理中，请稍候…')
            .fontSize(13)
            .lineHeight(19)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.isStoreDownload && this.transferProgressText().length > 0) {
            Text(this.transferProgressText())
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.brand'))
              .textAlign(TextAlign.Center)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }

        if (this.resultState !== 'error' && !this.isTransferOnlyFlow()) {
          Progress({ value: this.progressPercent(), total: 100, type: ProgressType.Linear })
            .width('100%')
            .color(this.resultState === 'success' ? $r('app.color.success') : $r('app.color.brand'))
            .backgroundColor(this.resultState === 'success' ? $r('app.color.success_soft') : $r('app.color.brand_soft'))
            .style({ strokeWidth: 6, enableSmoothEffect: true, enableScanEffect: this.resultState === 'idle' })

          Row() {
            this.StepPill(1, this.isStoreDownload ? '下载' : '准备')
            Blank()
            this.StepPill(2, '连接')
            Blank()
            this.StepPill(3, '签名')
            Blank()
            this.StepPill(4, '安装')
          }
          .width('100%')
          .padding({ left: 4, right: 4 })
        }

        if (this.resultState === 'success') {
          Row({ space: 10 }) {
            if (this.resultBundle.length > 0 && this.resultBundle !== 'dev.arkdock.app') {
              Button('打开应用', { type: ButtonType.Normal })
                .layoutWeight(1)
                .height(42)
                .borderRadius(10)
                .fontSize(13.5)
                .fontWeight(FontWeight.Bold)
                .backgroundColor($r('app.color.brand'))
                .fontColor('#FFFFFF')
                .onClick(() => {
                  const bn = this.resultBundle;
                  this.onConfirmClose();
                  this.onLaunchInstalled(bn);
                })
            }
            Button('完成', { type: ButtonType.Normal })
              .layoutWeight(1)
              .height(42)
              .borderRadius(10)
              .fontSize(13.5)
              .fontWeight(FontWeight.Bold)
              .backgroundColor(this.resultBundle.length > 0 && this.resultBundle !== 'dev.arkdock.app'
                ? $r('app.color.bg_surface')
                : $r('app.color.success'))
              .fontColor(this.resultBundle.length > 0 && this.resultBundle !== 'dev.arkdock.app'
                ? $r('app.color.text_primary')
                : '#FFFFFF')
              .onClick(() => { this.onConfirmClose(); })
          }.width('100%').margin({ top: 2 })
        } else if (this.resultState === 'error') {
          Button('我知道了', { type: ButtonType.Normal })
            .width('100%')
            .height(42)
            .borderRadius(10)
            .fontSize(13.5)
            .fontWeight(FontWeight.Bold)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onConfirmClose(); })
        } else {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
              .fontSize(14)
              .fontColor([$r('app.color.warn')])
            Text('请保持应用在前台运行，尽量不要切换至后台')
              .fontSize(11.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.warn'))
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(10)
          .backgroundColor($r('app.color.warn_soft'))
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('86%')
      .constraintSize({ maxWidth: 360 })
      .padding({ left: 20, right: 20, top: 22, bottom: 18 })
      .borderRadius(24)
      .backgroundColor($r('app.color.bg_card'))
      .shadow({ radius: 28, color: 'rgba(15, 23, 42, 0.22)', offsetX: 0, offsetY: 12 })
      .alignItems(HorizontalAlign.Center)
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(15, 23, 42, 0.52)')
    .hitTestBehavior(HitTestMode.Block)
    .onClick(() => {
      if (this.resultState !== 'idle') {
        this.onConfirmClose();
      }
    })
  }
}
