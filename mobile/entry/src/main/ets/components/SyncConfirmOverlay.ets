import { SyncPreviewInfo } from '../sync/SyncCoordinator';

@Component
export struct SyncConfirmOverlay {
  @Prop preview: SyncPreviewInfo = {
    taskId: '',
    channelLabel: 'HDC 同步信封',
    userName: '华为开发者账号',
    hasCreds: false,
    repoCount: 0,
    storeAppCount: 0,
    managedAppCount: 0,
    decodeWarning: ''
  };
  @Prop busy: boolean = false;
  onConfirm: () => void = () => {};
  onReject: () => void = () => {};

  build() {
    Column() {
      Column({ space: 14 }) {
        Row({ space: 10 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.link'))
              .fontSize(20)
              .fontColor([$r('app.color.brand')])
          }
          .width(42)
          .height(42)
          .borderRadius(14)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.brand_soft'))

          Column({ space: 4 }) {
            Text(this.preview.hasCreds ? '首次配对 · 凭据同步确认' : '电脑局域网同步确认')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 6 }) {
              Text(this.preview.hasCreds ? '含账号与证书' : '不含账号与证书')
                .fontSize(10.5)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.preview.hasCreds ? $r('app.color.warn') : $r('app.color.success'))
                .backgroundColor(this.preview.hasCreds ? $r('app.color.warn_soft') : $r('app.color.success_soft'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .borderRadius(999)
              Text(`${this.preview.channelLabel}`)
                .fontSize(11.5)
                .fontColor($r('app.color.text_muted'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }.width('100%').alignItems(VerticalAlign.Center)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.preview.decodeWarning.length > 0) {
          Text(this.preview.decodeWarning)
            .fontSize(12)
            .fontColor($r('app.color.danger'))
            .backgroundColor($r('app.color.danger_soft'))
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(12)
            .width('100%')
        } else {
          if (!this.preview.hasCreds) {
            Text('安全隔离：本次日常同步不会覆盖手机当前登录的华为账号、OAuth 会话或本地签名证书。')
              .fontSize(11.5)
              .lineHeight(17)
              .fontColor($r('app.color.success'))
              .backgroundColor($r('app.color.success_soft'))
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(12)
              .width('100%')
          }

          Column({ space: 8 }) {
            if (this.preview.hasCreds) {
              this.InfoRow('开发者账号', this.preview.userName || '华为开发者账号')
              this.InfoRow('签名凭据', '含 .p12/.cer/.p7b → HUKS')
            } else {
              this.InfoRow('同步通道', this.preview.channelLabel)
            }
            this.InfoRow('软件源 / 商店', `${this.preview.repoCount} 个源 · ${this.preview.storeAppCount} 款应用`)
            this.InfoRow('托管应用清单', `${this.preview.managedAppCount} 款`)
          }
          .width('100%')
          .padding(12)
          .borderRadius(14)
          .backgroundColor($r('app.color.bg_page'))
        }

        if (this.busy) {
          Row({ space: 8 }) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color($r('app.color.brand'))
            Text(this.preview.hasCreds ? '正在写入本地数据库与 HUKS 并回传确认包…' : '正在同步应用与软件源并回传确认包…')
              .fontSize(12.5)
              .fontColor($r('app.color.brand'))
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 4, bottom: 4 })
        }

        Row({ space: 10 }) {
          Button('拒绝', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(42)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onReject(); })

          Button(this.busy ? '处理中…' : (this.preview.hasCreds ? '确认并写入 HUKS' : '确认同步'), { type: ButtonType.Normal })
            .layoutWeight(1.5)
            .height(42)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .enabled(!this.busy && this.preview.decodeWarning.length === 0)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onConfirm(); })
        }.width('100%')
      }
      .width('88%')
      .constraintSize({ maxWidth: 400 })
      .padding(20)
      .borderRadius(24)
      .backgroundColor($r('app.color.bg_card'))
      .shadow({ radius: 28, color: 'rgba(15, 23, 42, 0.22)', offsetX: 0, offsetY: 12 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(15, 23, 42, 0.48)')
    .onClick(() => {})
    .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  InfoRow(label: string, value: string) {
    Row({ space: 10 }) {
      Text(label)
        .fontSize(12.5)
        .fontColor($r('app.color.text_muted'))
      Text(value)
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .textAlign(TextAlign.End)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Center)
  }
}
