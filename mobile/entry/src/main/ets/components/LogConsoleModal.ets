import { AppLogEntry } from '../model/UiModels';

@Component
export struct LogConsoleModal {
  @Prop logs: Array<AppLogEntry> = [];
  onCopyForXiaoyi: () => void = () => {};
  onClearLogs: () => void = () => {};
  onClose: () => void = () => {};

  private levelColor(level: string): Resource {
    if (level === 'ok') {
      return $r('app.color.success');
    }
    if (level === 'warn') {
      return $r('app.color.warn');
    }
    if (level === 'err') {
      return $r('app.color.danger');
    }
    return $r('app.color.brand');
  }

  private levelBg(level: string): Resource {
    if (level === 'ok') {
      return $r('app.color.success_soft');
    }
    if (level === 'warn') {
      return $r('app.color.warn_soft');
    }
    if (level === 'err') {
      return $r('app.color.danger_soft');
    }
    return $r('app.color.brand_soft');
  }

  build() {
    Column() {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text(`实时运行日志 (${this.logs.length})`)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Button('问小艺排错')
            .fontSize(11)
            .height(26)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => this.onCopyForXiaoyi())
          Button('清空')
            .fontSize(11)
            .height(26)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => this.onClearLogs())
          Button('关闭')
            .fontSize(11)
            .height(26)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .onClick(() => this.onClose())
        }.width('100%')

        if (this.logs.length === 0) {
          Text('暂无运行日志')
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
            .padding(24)
            .width('100%')
            .textAlign(TextAlign.Center)
        } else {
          List({ space: 6 }) {
            ForEach(this.logs, (item: AppLogEntry) => {
              ListItem() {
                Row({ space: 8 }) {
                  Text(item.time)
                    .fontSize(10.5)
                    .fontColor(this.levelColor(item.level))
                    .backgroundColor(this.levelBg(item.level))
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(4)
                  Text(item.message)
                    .fontSize(11.5)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                }
                .width('100%')
                .padding(8)
                .borderRadius(8)
                .backgroundColor($r('app.color.bg_surface'))
              }
            }, (item: AppLogEntry) => `${item.id}`)
          }
          .height(320)
          .width('100%')
        }
      }
      .width('92%')
      .constraintSize({ maxWidth: 500 })
      .padding(16)
      .borderRadius(16)
      .backgroundColor($r('app.color.bg_card'))
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
    .onClick(() => this.onClose())
  }
}
