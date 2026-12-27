@Component
export struct ArksyncModalView {
  @Link arksyncPath: string;
  @Link arksyncPin: string;
  @Prop busyArksync: boolean = false;

  onPickArksyncFile: () => void = () => {};
  onDecryptArksync: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text('通道 B · 导入 .arksync 凭据包')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Button('关闭', { type: ButtonType.Normal })
            .fontSize(11.5)
            .height(28)
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => this.onClose())
        }.width('100%')

        Text('选择电脑端导出的 .arksync 加密包并输入 6 位同步 PIN 码，使用 PBKDF2-SHA256 + AES-256-GCM 真解密后写入系统 HUKS 保险箱。')
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .width('100%')

        Row({ space: 8 }) {
          TextInput({ text: this.arksyncPath, placeholder: '.arksync 文件路径' })
            .layoutWeight(1)
            .fontColor($r('app.color.text_primary'))
            .placeholderColor($r('app.color.text_muted'))
            .backgroundColor($r('app.color.bg_input'))
            .onChange((v: string) => { this.arksyncPath = v; })
          Button('选择文件', { type: ButtonType.Normal })
            .fontSize(11.5)
            .height(36)
            .borderRadius(10)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .onClick(() => this.onPickArksyncFile())
        }.width('100%')

        TextInput({ text: this.arksyncPin, placeholder: '输入 6 位同步 PIN 码' })
          .type(InputType.Number)
          .maxLength(6)
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_muted'))
          .backgroundColor($r('app.color.bg_input'))
          .onChange((v: string) => { this.arksyncPin = v; })

        Button(this.busyArksync ? 'PBKDF2 解密中…' : '解密并落盘 HUKS', { type: ButtonType.Normal })
          .width('100%')
          .height(38)
          .borderRadius(10)
          .enabled(this.arksyncPin.length === 6 && !this.busyArksync)
          .backgroundColor($r('app.color.brand'))
          .fontColor('#FFFFFF')
          .onClick(() => this.onDecryptArksync())
      }
      .width('92%')
      .constraintSize({ maxWidth: 460 })
      .padding(16)
      .borderRadius(16)
      .backgroundColor($r('app.color.bg_card'))
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
  }
}
