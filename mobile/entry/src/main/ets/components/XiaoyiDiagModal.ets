import { common } from '@kit.AbilityKit';
import { AppLogEntry } from '../model/UiModels';
import { DiagnosticReportService } from '../services/DiagnosticReportService';

@Component
export struct XiaoyiDiagModal {
  @Prop reportText: string = '';
  @Prop filesDir: string = '';
  @Prop logs: Array<AppLogEntry> = [];
  onToast: (msg: string) => void = () => {};
  onClose: () => void = () => {};

  @State dragMode: string = 'text';
  @State isDragging: boolean = false;
  @State showPreview: boolean = false;
  @State busyShare: boolean = false;
  @State statusTip: string = '';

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

  private reportSizeLabel(): string {
    const chars = this.reportText.length;
    if (chars < 1000) {
      return `${chars} 字`;
    }
    return `${(chars / 1000).toFixed(1)}k 字`;
  }

  @Builder
  DragPreviewBadge() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.doc_text'))
        .fontSize(18)
        .fontColor(['#FFFFFF'])
      Column({ space: 2 }) {
        Text('方舟坞帮助与排错报告')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        Text(this.dragMode === 'file' ? '松手投喂给小艺 · .txt 附件' : '松手投喂给小艺 · 完整帮助+日志')
          .fontSize(10.5)
          .fontColor('rgba(255,255,255,0.85)')
      }.alignItems(HorizontalAlign.Start)
    }
    .padding({ left: 14, right: 16, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor($r('app.color.brand'))
    .shadow({ radius: 16, color: 'rgba(15, 23, 42, 0.24)', offsetX: 0, offsetY: 6 })
  }

  private async triggerSystemShare(): Promise<void> {
    if (this.busyShare) {
      return;
    }
    this.busyShare = true;
    this.statusTip = '';
    try {
      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      const res = await DiagnosticReportService.shareToXiaoyiViaSystemShare(ctx, this.reportText, this.filesDir);
      if (!res.ok) {
        this.statusTip = res.message;
      }
    } finally {
      this.busyShare = false;
    }
  }

  private async triggerOpenWithXiaoyi(): Promise<void> {
    if (this.busyShare) {
      return;
    }
    this.busyShare = true;
    this.statusTip = '';
    try {
      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      const res = await DiagnosticReportService.openTxtWithXiaoyiFileOpen(ctx, this.reportText, this.filesDir);
      if (!res.ok) {
        this.statusTip = res.message;
      }
    } finally {
      this.busyShare = false;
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
          Text('小艺排错与使用帮助')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text(this.errorCount() > 0 ? `含 ${this.errorCount()} 条异常` : '完整帮助手册')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.errorCount() > 0 ? $r('app.color.warn') : $r('app.color.brand'))
            .backgroundColor(this.errorCount() > 0 ? $r('app.color.warn_soft') : $r('app.color.brand_soft'))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(999)
          Blank()
          Button('关闭')
            .fontSize(12)
            .height(28)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => { this.onClose(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        // 原生可拖拽卡片：长按后直接拖到屏幕底部小艺导航条松手
        Column({ space: 10 }) {
          Row({ space: 12 }) {
            Column() {
              SymbolGlyph($r('sys.symbol.doc_text'))
                .fontSize(22)
                .fontColor(['#FFFFFF'])
            }
            .width(44)
            .height(44)
            .borderRadius(14)
            .backgroundColor($r('app.color.brand'))
            .justifyContent(FlexAlign.Center)

            Column({ space: 3 }) {
              Text(this.isDragging ? '正在拖动… 请拖到底部小艺导航条松手' : '长按此卡片，拖给底部小艺')
                .fontSize(14.5)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
              Text(`已打包：完整使用帮助 + 排错表 + 脱敏日志（${this.reportSizeLabel()}）`)
                .fontSize(11.5)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(2)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          }.width('100%').alignItems(VerticalAlign.Center)

          Row({ space: 6 }) {
            Text('原生拖拽体验：长按约 0.5 秒卡片浮起后，向下拖至屏幕底部「小艺导航条」松手即可直接问答')
              .fontSize(11)
              .lineHeight(16)
              .fontColor($r('app.color.brand'))
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 7, bottom: 7 })
          .borderRadius(10)
          .backgroundColor($r('app.color.brand_soft'))
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor(this.isDragging ? $r('app.color.brand_soft') : $r('app.color.bg_page'))
        .border({ width: 1.5, color: this.isDragging ? $r('app.color.brand') : $r('app.color.border_subtle') })
        .draggable(true)
        .onDragStart((event: DragEvent): DragItemInfo => {
          this.isDragging = true;
          this.statusTip = '已起拖：直接移向屏幕底部小艺导航条松手即可';
          const udata = DiagnosticReportService.buildDragUnifiedData(
            this.reportText,
            this.filesDir,
            this.dragMode === 'file'
          );
          event.setData(udata);
          const dragInfo: DragItemInfo = {
            builder: () => {
              this.DragPreviewBadge();
            },
            extraInfo: 'ArkDock Xiaoyi Help & Diagnostics'
          };
          return dragInfo;
        })
        .onDragEnd((_event: DragEvent) => {
          this.isDragging = false;
        })

        // 拖拽数据类型切换（纯文本 vs .txt 文档）
        Row({ space: 6 }) {
          Text('拖拽格式')
            .fontSize(11.5)
            .fontColor($r('app.color.text_muted'))
          Blank()
          Row({ space: 4 }) {
            Text('文本卡片（推荐）')
              .fontSize(11.5)
              .fontWeight(this.dragMode === 'text' ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.dragMode === 'text' ? $r('app.color.brand') : $r('app.color.text_muted'))
              .backgroundColor(this.dragMode === 'text' ? $r('app.color.bg_card') : Color.Transparent)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(8)
              .onClick(() => { this.dragMode = 'text'; })
            Text('.txt 文档附件')
              .fontSize(11.5)
              .fontWeight(this.dragMode === 'file' ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.dragMode === 'file' ? $r('app.color.brand') : $r('app.color.text_muted'))
              .backgroundColor(this.dragMode === 'file' ? $r('app.color.bg_card') : Color.Transparent)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(8)
              .onClick(() => { this.dragMode = 'file'; })
          }
          .padding(3)
          .borderRadius(10)
          .backgroundColor($r('app.color.bg_surface'))
        }.width('100%').alignItems(VerticalAlign.Center)

        // 直达系统通道（ShareKit 分享 + FileOpen 用小艺打开文档）
        Row({ space: 8 }) {
          Button(this.busyShare ? '正在拉起…' : '系统分享给小艺', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(42)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .enabled(!this.busyShare)
            .onClick(() => { void this.triggerSystemShare(); })
          Button('用小艺打开文档', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(42)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .enabled(!this.busyShare)
            .onClick(() => { void this.triggerOpenWithXiaoyi(); })
        }.width('100%')

        if (this.statusTip.length > 0) {
          Text(this.statusTip)
            .fontSize(11.5)
            .lineHeight(17)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
        }

        Row({ space: 10 }) {
          Text(this.showPreview ? '收起内容预览 ▲' : '查看将发送的帮助与日志 ▼')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand'))
            .onClick(() => { this.showPreview = !this.showPreview; })
          Blank()
          Text('仅复制全文')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => {
              if (DiagnosticReportService.copyToClipboard(this.reportText)) {
                this.statusTip = '已复制到系统剪贴板（所有 Token/密码/UDID 均已脱敏）';
              } else {
                this.onToast('写入剪贴板失败');
              }
            })
        }.width('100%').padding({ top: 2 })

        if (this.showPreview) {
          Scroll() {
            Text(this.reportText)
              .fontSize(11)
              .lineHeight(17)
              .fontColor($r('app.color.text_secondary'))
              .copyOption(CopyOptions.LocalDevice)
              .width('100%')
          }
          .width('100%')
          .height(190)
          .padding(10)
          .borderRadius(12)
          .backgroundColor($r('app.color.bg_page'))
        }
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
