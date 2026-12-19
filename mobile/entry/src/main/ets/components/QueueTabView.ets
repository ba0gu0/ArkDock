import { ManagedApp, QueueItem, SandboxCacheStats } from '../model/UiModels';

@Component
export struct QueueTabView {
  @Link queueSeg: number;
  @Prop queue: Array<QueueItem> = [];
  @Prop managedApps: Array<ManagedApp> = [];
  @Prop cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  @Prop busyOnDeviceInstall: boolean = false;
  @Prop busyScanManaged: boolean = false;
  @Prop onDeviceStageText: string = '';

  onRemoveQueueItem: (bundleName: string) => void = () => {};
  onExecuteQueueAll: () => void = () => {};
  onScanInstalledApps: () => void = () => {};
  onBatchRenewExpiring: () => void = () => {};
  onManualRenewApp: (app: ManagedApp) => void = () => {};
  onRemoveManagedApp: (bundleName: string) => void = () => {};
  onToggleAutoRenew: (index: number, isOn: boolean) => void = () => {};
  onClearCache: () => void = () => {};

  private soonCount(): number {
    return this.managedApps.filter((m: ManagedApp) => m.daysLeft > 0 && m.daysLeft <= 7).length;
  }

  private expiredCount(): number {
    return this.managedApps.filter((m: ManagedApp) => m.daysLeft <= 0).length;
  }

  build() {
    Column({ space: 10 }) {
      // 1. 分段控制器
      Row({ space: 3 }) {
        Text(`已装与续签 (${this.managedApps.length})`)
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .fontWeight(this.queueSeg === 1 ? FontWeight.Bold : FontWeight.Normal)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.queueSeg === 1 ? $r('app.color.bg_card') : Color.Transparent)
          .fontColor(this.queueSeg === 1 ? $r('app.color.text_primary') : $r('app.color.text_muted'))
          .onClick(() => { this.queueSeg = 1; })
        Text(`安装队列 (${this.queue.length})`)
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .fontWeight(this.queueSeg === 0 ? FontWeight.Bold : FontWeight.Normal)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.queueSeg === 0 ? $r('app.color.bg_card') : Color.Transparent)
          .fontColor(this.queueSeg === 0 ? $r('app.color.text_primary') : $r('app.color.text_muted'))
          .onClick(() => { this.queueSeg = 0; })
      }
      .width('100%')
      .padding(3)
      .borderRadius(13)
      .backgroundColor($r('app.color.bg_surface'))

      // 2. 轻量摘要行
      Row() {
        Text(`7天临期 ${this.soonCount()} · 已过期 ${this.expiredCount()} · 缓存 ${this.cacheStats.totalLabel}`)
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .layoutWeight(1)
        Text('清理缓存')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.brand'))
          .onClick(() => this.onClearCache())
      }
      .width('100%')
      .padding({ left: 4, right: 4 })

      if (this.busyOnDeviceInstall && this.onDeviceStageText.length > 0) {
        Text(`执行中：${this.onDeviceStageText}`)
          .fontSize(13)
          .fontColor($r('app.color.brand'))
          .backgroundColor($r('app.color.brand_soft'))
          .padding(12)
          .borderRadius(12)
          .width('100%')
      }

      if (this.queueSeg === 0) {
        if (this.queue.length === 0) {
          Column({ space: 8 }) {
            Text('当前待安装队列为空')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text('在商店下载或本地自签加入队列后，可在此一键按序重签安装。')
              .fontSize(13)
              .lineHeight(19)
              .fontColor($r('app.color.text_muted'))
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding(28)
          .borderRadius(18)
          .backgroundColor($r('app.color.bg_card'))
        } else {
          List({ space: 8 }) {
            ForEach(this.queue, (item: QueueItem, idx: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  Text(`${idx + 1}`)
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(item.isSelf ? $r('app.color.brand') : $r('app.color.text_muted'))
                    .width(22)
                    .textAlign(TextAlign.Center)
                  Column({ space: 3 }) {
                    Text(item.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.text_primary'))
                    Text(`${item.reason}${item.hapPath ? ' · 已就绪' : ' · 缺本地包'}`)
                      .fontSize(12)
                      .fontColor($r('app.color.text_muted'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  if (item.isSelf) {
                    Text('置底')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.brand'))
                  } else {
                    Text('移除')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.danger'))
                      .opacity(this.busyOnDeviceInstall ? 0.45 : 1)
                      .onClick(() => {
                        if (!this.busyOnDeviceInstall) {
                          this.onRemoveQueueItem(item.bundleName);
                        }
                      })
                  }
                }
                .width('100%')
                .padding(14)
                .borderRadius(16)
                .backgroundColor($r('app.color.bg_card'))
                .alignItems(VerticalAlign.Center)
              }
            })
          }
          .contentEndOffset(92)
          .scrollBar(BarState.Off)
          .layoutWeight(1)

          Button(this.busyOnDeviceInstall ? '正在重签安装…' : `执行安装队列 (${this.queue.length})`, { type: ButtonType.Normal })
            .width('100%')
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .borderRadius(14)
            .margin({ bottom: 78 })
            .enabled(!this.busyOnDeviceInstall)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => this.onExecuteQueueAll())
        }
      } else {
        Row({ space: 8 }) {
          Button(this.busyScanManaged ? '扫描中…' : '扫描本机', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .borderRadius(12)
            .enabled(!this.busyScanManaged && !this.busyOnDeviceInstall)
            .backgroundColor($r('app.color.bg_card'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => this.onScanInstalledApps())
          Button(this.soonCount() + this.expiredCount() > 0
            ? `一键续签 (${this.soonCount() + this.expiredCount()})`
            : '一键续签临期', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .borderRadius(12)
            .enabled(!this.busyOnDeviceInstall && this.managedApps.length > 0)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => this.onBatchRenewExpiring())
        }.width('100%')

        if (this.managedApps.length === 0) {
          Column({ space: 8 }) {
            Text('暂未记录已装调试应用')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text('点击上方「扫描本机」即可识别当前设备的调试签名应用。')
              .fontSize(13)
              .lineHeight(19)
              .fontColor($r('app.color.text_muted'))
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding(28)
          .borderRadius(18)
          .backgroundColor($r('app.color.bg_card'))
        } else {
          List({ space: 8 }) {
            ForEach(this.managedApps, (m: ManagedApp, idx: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  Column({ space: 3 }) {
                    Text(m.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`v${m.version} · ${m.daysLeft <= 0 ? '已过期(可复活)' : `剩 ${m.daysLeft} 天`}`)
                      .fontSize(12)
                      .fontColor(m.daysLeft <= 0 ? $r('app.color.danger') : m.daysLeft <= 7 ? $r('app.color.warn') : $r('app.color.text_muted'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Button(m.isSelf ? '续签本体' : '续签', { type: ButtonType.Normal })
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .height(30)
                    .borderRadius(15)
                    .enabled(!this.busyOnDeviceInstall)
                    .backgroundColor($r('app.color.brand_soft'))
                    .fontColor($r('app.color.brand'))
                    .onClick(() => this.onManualRenewApp(m))
                  if (!m.isSelf) {
                    Text('移除')
                      .fontSize(11.5)
                      .fontColor($r('app.color.danger'))
                      .padding({ left: 4, right: 2, top: 4, bottom: 4 })
                      .onClick(() => this.onRemoveManagedApp(m.bundleName))
                  }
                  Toggle({ type: ToggleType.Switch, isOn: m.autoRenew })
                    .onChange((isOn: boolean) => this.onToggleAutoRenew(idx, isOn))
                }
                .width('100%')
                .padding(14)
                .borderRadius(16)
                .backgroundColor($r('app.color.bg_card'))
                .alignItems(VerticalAlign.Center)
              }
            })
          }
          .contentEndOffset(92)
          .scrollBar(BarState.Off)
          .layoutWeight(1)
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
  }
}
