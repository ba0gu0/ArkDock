@Component
export struct LanPairPinOverlay {
  @Prop pin6: string = '';
  onCancel: () => void = () => {};

  build() {
    Column() {
      Column({ space: 14 }) {
        Text('局域网安全配对码')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))

        Text('电脑端正在请求建立加密同步通道，请在电脑端输入下方 6 位数字配对码（60 秒内有效）：')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
          .lineHeight(19)

        Text(this.pin6.length === 6 ? `${this.pin6.slice(0, 3)} ${this.pin6.slice(3)}` : this.pin6)
          .fontSize(34)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.brand'))
          .letterSpacing(4)
          .padding({ left: 22, right: 22, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.bg_surface'))
          .borderRadius(14)

        Text('配对完成后将自动协商专属密钥，后续支持端到端加密同步（含账号凭据）。')
          .fontSize(11.5)
          .fontColor($r('app.color.text_muted'))
          .textAlign(TextAlign.Center)

        Button('取消配对', { type: ButtonType.Normal })
          .width('100%')
          .height(40)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.bg_surface'))
          .borderRadius(10)
          .onClick(() => {
            this.onCancel();
          })
      }
      .width('86%')
      .constraintSize({ maxWidth: 340 })
      .padding(22)
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius(20)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#80000000')
  }
}
