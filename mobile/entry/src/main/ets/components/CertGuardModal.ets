@Component
export struct CertGuardModal {
  @Prop debugCertCount: number = 0;
  @Prop targetBundle: string = '';
  onConfirmCreate: () => void = () => {};
  onGoCertManager: () => void = () => {};
  onOpenDesktopSync: () => void = () => {};
  onOpenPairP12: () => void = () => {};
  onClose: () => void = () => {};

  private isQuotaFull(): boolean {
    return this.debugCertCount >= 3;
  }

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 12 }) {
        Row()
          .width(38)
          .height(4)
          .borderRadius(2)
          .backgroundColor($r('app.color.bg_surface'))

        Column() {
          SymbolGlyph(this.isQuotaFull()
            ? $r('sys.symbol.exclamationmark_triangle')
            : $r('sys.symbol.checkmark_shield'))
            .fontSize(26)
            .fontColor([this.isQuotaFull() ? $r('app.color.danger') : $r('app.color.brand')])
        }
        .width(50)
        .height(50)
        .borderRadius(15)
        .backgroundColor(this.isQuotaFull() ? $r('app.color.danger_soft') : $r('app.color.brand_soft'))
        .justifyContent(FlexAlign.Center)

        Text(this.isQuotaFull() ? '云端调试证书已达上限（3/3）' : '确认创建新的调试证书')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))

        Text(this.isQuotaFull()
          ? `未检测到与云端配对的本机 .p12 私钥，且当前账号 AGC 调试证书已满（${this.debugCertCount}/3），无法自动创建新证书。请先管理旧证书或同步/导入已有 .p12。`
          : `当前本机暂无已配对的可用签名证书。继续签名${this.targetBundle ? ` ${this.targetBundle}` : ''} 将向华为 AGC 申请创建 1 张新调试证书（当前已用 ${this.debugCertCount}/3），是否确认继续？`)
          .fontSize(12.5)
          .lineHeight(18)
          .textAlign(TextAlign.Center)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 6, right: 6 })

        if (!this.isQuotaFull()) {
          Button('确认创建新证书并继续签名', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .borderRadius(10)
            .backgroundColor($r('app.color.brand'))
            .fontColor(Color.White)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .onClick(() => { this.onConfirmCreate(); })
        }

        Button(this.isQuotaFull() ? '前往账号证书管理（删除旧证书）' : '查看账号云端证书（' + this.debugCertCount + '/3）', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .borderRadius(10)
          .backgroundColor(this.isQuotaFull() ? $r('app.color.brand') : $r('app.color.brand_soft'))
          .fontColor(this.isQuotaFull() ? Color.White : $r('app.color.brand'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .onClick(() => { this.onGoCertManager(); })

        Row({ space: 8 }) {
          Button('电脑端同步 .p12', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(42)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .onClick(() => { this.onOpenDesktopSync(); })
          Button('导入 .p12 配对', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(42)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .onClick(() => { this.onOpenPairP12(); })
        }.width('100%')

        Button('取消', { type: ButtonType.Normal })
          .width('100%')
          .height(42)
          .borderRadius(10)
          .backgroundColor($r('app.color.bg_surface'))
          .fontColor($r('app.color.text_secondary'))
          .fontSize(14)
          .onClick(() => { this.onClose(); })
      }
      .width('100%')
      .padding({ left: 18, right: 18, top: 10, bottom: 26 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius({ topLeft: 24, topRight: 24 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#66000000')
    .justifyContent(FlexAlign.End)
  }
}
