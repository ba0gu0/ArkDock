import { common } from '@kit.AbilityKit';
import { AppLogEntry } from '../model/UiModels';
import { DiagnosticReportService, XiaoyiSceneInfo } from '../services/DiagnosticReportService';

@Component
export struct XiaoyiDiagModal {
  @Prop activeTab: number = 0;
  @Prop reportText: string = '';
  @Prop logs: Array<AppLogEntry> = [];
  onToast: (msg: string) => void = () => {};
  onClose: () => void = () => {};

  @StorageProp('sheetBottomInset') sheetBottomInset: number = 0;
  @State isDragging: boolean = false;
  @State busyShare: boolean = false;
  @State statusTip: string = '';

  private currentScene(): XiaoyiSceneInfo {
    return DiagnosticReportService.getSceneInfo(this.activeTab);
  }

  private errorCount(): number {
    let n = 0;
    for (let i = 0; i < this.logs.length; i++) {
      const lv = this.logs[i].level;
      if (lv === 'err' || lv === 'warn') {
        n++;
      }
    }
    return n;
  }

  private compactMetaLine(): string {
    const errNum = this.errorCount();
    const len = `${this.reportText.length} 字`;
    return errNum > 0
      ? `${this.currentScene().cardSubtitle} · ${errNum} 条异常 · ${len}`
      : `${this.currentScene().cardSubtitle} · ${len}`;
  }

  @Builder
  DragGripDots() {
    Row({ space: 3 }) {
      Column({ space: 3.5 }) {
        ForEach([0, 1, 2], (_: number) => {
          Row()
            .width(3.5)
            .height(3.5)
            .borderRadius(2)
            .backgroundColor(this.isDragging ? $r('app.color.brand') : $r('app.color.text_muted'))
            .opacity(this.isDragging ? 1 : 0.6)
        })
      }
      Column({ space: 3.5 }) {
        ForEach([0, 1, 2], (_: number) => {
          Row()
            .width(3.5)
            .height(3.5)
            .borderRadius(2)
            .backgroundColor(this.isDragging ? $r('app.color.brand') : $r('app.color.text_muted'))
            .opacity(this.isDragging ? 1 : 0.6)
        })
      }
    }
    .padding({ left: 2, right: 2 })
  }

  @Builder
  DragPreviewBadge() {
    Row({ space: 8 }) {
      Image($r('app.media.xiaoyi_logo'))
        .width(22)
        .height(22)
        .objectFit(ImageFit.Contain)
      Column({ space: 1 }) {
        Text(`问小艺 · ${this.currentScene().badge}`)
          .fontSize(12.5)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        Text('松手直接发送排查提问')
          .fontSize(10.5)
          .fontColor('rgba(255,255,255,0.86)')
      }.alignItems(HorizontalAlign.Start)
    }
    .padding({ left: 12, right: 14, top: 8, bottom: 8 })
    .borderRadius(14)
    .backgroundColor($r('app.color.brand'))
    .shadow({ radius: 14, color: 'rgba(15, 23, 42, 0.24)', offsetX: 0, offsetY: 5 })
  }

  private async triggerSystemShare(): Promise<void> {
    if (this.busyShare) {
      return;
    }
    this.busyShare = true;
    this.statusTip = '';
    try {
      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      const res = await DiagnosticReportService.shareToXiaoyiViaSystemShare(ctx, this.reportText);
      this.statusTip = res.message;
    } finally {
      this.busyShare = false;
    }
  }

  private triggerCopyAll(): void {
    if (DiagnosticReportService.copyToClipboard(this.reportText)) {
      this.statusTip = '已一键复制脱敏提问，可直接粘贴发送给小艺';
      this.onToast('已一键复制，可直接粘贴给小艺');
    } else {
      this.onToast('写入剪贴板失败');
    }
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

        Row({ space: 8 }) {
          Text('小艺排错与帮助')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text(this.currentScene().badge)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand'))
            .backgroundColor($r('app.color.brand_soft'))
            .padding({ left: 7, right: 7, top: 2.5, bottom: 2.5 })
            .borderRadius(6)
          if (this.errorCount() > 0) {
            Text(`${this.errorCount()} 异常`)
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.warn'))
              .backgroundColor($r('app.color.warn_soft'))
              .padding({ left: 7, right: 7, top: 2.5, bottom: 2.5 })
              .borderRadius(6)
          }
          Blank()
          Button('关闭', { type: ButtonType.Normal })
            .fontSize(12)
            .height(28)
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => { this.onClose(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        // 精致紧凑的原生可拖拽提问卡片：6点抓手 + 虚线描边 + 拖拽徽章
        Row({ space: 10 }) {
          this.DragGripDots()

          Image($r('app.media.xiaoyi_logo'))
            .width(32)
            .height(32)
            .objectFit(ImageFit.Contain)

          Column({ space: 2 }) {
            Text(this.isDragging ? '松手投喂给底部小艺…' : '长按此卡片，拖给底部小艺')
              .fontSize(13.5)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.compactMetaLine())
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(this.isDragging ? '拖动中' : '长按拖动')
            .fontSize(10.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand'))
            .backgroundColor($r('app.color.brand_soft'))
            .padding({ left: 7, right: 7, top: 4, bottom: 4 })
            .borderRadius(7)
        }
        .width('100%')
        .padding({ left: 10, right: 11, top: 11, bottom: 11 })
        .borderRadius(14)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.isDragging ? $r('app.color.brand_soft') : $r('app.color.bg_page'))
        .border({
          width: 1.2,
          radius: 14,
          style: BorderStyle.Dashed,
          color: $r('app.color.brand')
        })
        .shadow({ radius: 10, color: 'rgba(15, 23, 42, 0.08)', offsetX: 0, offsetY: 3 })
        .draggable(true)
        .onDragStart((event: DragEvent): DragItemInfo => {
          this.isDragging = true;
          this.statusTip = '已起拖：移到屏幕底部「小艺导航条」松手即可提问';
          const udata = DiagnosticReportService.buildDragUnifiedData(
            this.reportText,
            this.currentScene().title
          );
          event.setData(udata);
          const dragInfo: DragItemInfo = {
            builder: () => {
              this.DragPreviewBadge();
            },
            extraInfo: 'ArkDock Xiaoyi Question'
          };
          return dragInfo;
        })
        .onDragEnd((_event: DragEvent) => {
          this.isDragging = false;
        })

        Text('按当前页面自动生成已脱敏提问；长按卡片浮起即可拖给底部小艺，或点下方分享 / 复制。')
          .fontSize(11)
          .lineHeight(16)
          .fontColor($r('app.color.text_muted'))
          .width('100%')

        Row({ space: 8 }) {
          Button(this.busyShare ? '正在拉起…' : '系统分享给小艺', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(40)
            .borderRadius(10)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .enabled(!this.busyShare)
            .onClick(() => { void this.triggerSystemShare(); })
          Button('一键复制', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(40)
            .borderRadius(10)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .onClick(() => { this.triggerCopyAll(); })
        }.width('100%')

        if (this.statusTip.length > 0) {
          Text(this.statusTip)
            .fontSize(11.5)
            .lineHeight(17)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: Math.max(22, this.sheetBottomInset + 10) })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius({ topLeft: 28, topRight: 28 })
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}
