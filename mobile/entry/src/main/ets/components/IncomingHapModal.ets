import { IncomingHapGuide } from '../services/LanHapPullService';

@Component
export struct IncomingHapModal {
  @Prop guide: IncomingHapGuide = {
    localPath: '',
    displayName: '',
    bundleName: '',
    targetBundleName: '',
    versionName: '',
    sizeLabel: '',
    isSelfUpdate: false,
    sourceLabel: '电脑端局域网推送'
  };
  @Prop hdcdOnline: boolean = false;
  @Prop busyInstall: boolean = false;

  onInstallNow: () => void = () => {};
  onOpenLocalSign: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Column({ space: 14 }) {
        Row({ space: 10 }) {
          Row() {
            SymbolGlyph(this.guide.isSelfUpdate ? $r('sys.symbol.arrow_clockwise') : $r('sys.symbol.arrow_down_circle'))
              .fontSize(21)
              .fontColor([$r('app.color.brand')])
          }
          .width(44)
          .height(44)
          .borderRadius(14)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.brand_soft'))

          Column({ space: 4 }) {
            Text(this.guide.isSelfUpdate ? '收到 ArkDock 新版本安装包' : '收到电脑推送的安装包')
              .fontSize(16.5)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.guide.sourceLabel)
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.brand'))
              .backgroundColor($r('app.color.brand_soft'))
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .borderRadius(999)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)

        Column({ space: 6 }) {
          Row() {
            Text('应用名称')
              .fontSize(12.5)
              .fontColor($r('app.color.text_muted'))
            Blank()
            Text(this.guide.displayName || this.guide.bundleName)
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%')

          Row() {
            Text('包名 / 版本')
              .fontSize(12.5)
              .fontColor($r('app.color.text_muted'))
            Blank()
            Text(`${this.guide.targetBundleName || this.guide.bundleName} · v${this.guide.versionName}`)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%')

          if (this.guide.sizeLabel.length > 0) {
            Row() {
              Text('安装包体积')
                .fontSize(12.5)
                .fontColor($r('app.color.text_muted'))
              Blank()
              Text(this.guide.sizeLabel)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
            }.width('100%')
          }
        }
        .width('100%')
        .padding(12)
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_page'))

        Text(this.hdcdOnline
          ? (this.guide.isSelfUpdate
            ? '安装包已校验并加入「本地自签」列表，点击下方即可在本机自动重签并覆盖更新 ArkDock（保留全部本地数据）。'
            : '安装包已校验并加入「本地自签」列表，点击下方即可直接在本机签名并安装。')
          : '安装包已保存在「本地自签」列表中。当前未连接本机无线调试，请先连接无线调试后再点击安装。')
          .fontSize(12)
          .lineHeight(18)
          .fontColor(this.hdcdOnline ? $r('app.color.text_secondary') : $r('app.color.warn'))
          .backgroundColor(this.hdcdOnline ? $r('app.color.bg_surface') : $r('app.color.warn_soft'))
          .padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .borderRadius(12)
          .width('100%')

        Button(this.busyInstall ? '正在安装…' : (this.hdcdOnline ? '立即签名并安装' : '连接无线调试并安装'), {
          type: ButtonType.Normal
        })
          .width('100%')
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .enabled(!this.busyInstall)
          .backgroundColor($r('app.color.primary_fill'))
          .fontColor('#FFFFFF')
          .onClick(() => { this.onInstallNow(); })

        Row({ space: 8 }) {
          Button('前往本地自签', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(38)
            .borderRadius(10)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .onClick(() => { this.onOpenLocalSign(); })

          Button('稍后安装', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(38)
            .borderRadius(10)
            .fontSize(13)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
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
  }
}
