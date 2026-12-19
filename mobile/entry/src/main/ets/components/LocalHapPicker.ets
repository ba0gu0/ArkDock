@Component
export struct LocalHapPicker {
  @Prop path: string = '';
  @Prop busy: boolean = false;
  @Prop inspected: boolean = false;
  @State editPath: boolean = false;
  onEdit: (path: string) => void = () => {};
  onPick: () => void = () => {};
  onInspect: () => void = () => {};

  @Builder
  PathInput() {
    Row({ space: 8 }) {
      TextInput({ text: this.path, placeholder: $r('app.string.sign_path') })
        .layoutWeight(1)
        .height(44)
        .fontSize(13)
        .borderRadius(10)
        .enabled(!this.busy)
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_muted'))
        .backgroundColor($r('app.color.bg_input'))
        .onChange((v: string) => { this.onEdit(v); })
        .onSubmit(() => {
          if (this.path.trim().length && !this.busy) this.onInspect();
        })
      Button($r('app.string.sign_parse'), { type: ButtonType.Normal })
        .height(44)
        .fontSize(14)
        .borderRadius(10)
        .backgroundColor($r('app.color.brand_soft'))
        .fontColor($r('app.color.brand'))
        .enabled(this.path.trim().length > 0 && !this.busy)
        .onClick(() => { this.onInspect(); })
    }.width('100%')
  }

  build() {
    Column({ space: 10 }) {
      if (!this.inspected) {
        Image($r('app.media.hap_import'))
          .objectFit(ImageFit.Contain)
          .width(160)
          .height(108)
          .margin({ top: 6 })
        Text($r('app.string.sign_import'))
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text($r('app.string.sign_pick_note'))
          .fontSize(13)
          .lineHeight(20)
          .textAlign(TextAlign.Center)
          .margin({ bottom: 10 })
          .fontColor($r('app.color.text_secondary'))
      }
      Button($r('app.string.sign_pick'), { type: ButtonType.Normal })
        .width('100%')
        .height(46)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .borderRadius(14)
        .backgroundColor($r('app.color.primary_fill'))
        .fontColor(Color.White)
        .enabled(!this.busy)
        .onClick(() => { this.onPick(); })
      if (this.editPath || this.path.length > 0) {
        this.PathInput()
      } else {
        Button($r('app.string.sign_manual'))
          .height(44)
          .fontSize(14)
          .fontColor($r('app.color.brand'))
          .backgroundColor(Color.Transparent)
          .enabled(!this.busy)
          .onClick(() => { this.editPath = true; })
      }
    }.width('100%')
  }
}
