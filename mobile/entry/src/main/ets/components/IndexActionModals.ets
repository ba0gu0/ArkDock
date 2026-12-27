import { CoreBridge } from '../native/CoreBridge';
import { CertSlot, ManagedApp, QueueItem, SandboxCacheStats } from '../model/UiModels';
import { QueueTabView } from './QueueTabView';

@Component
export struct ConflictModal {
  @Prop conflictBundle: string = '';
  @Prop conflictProvisionType: string = 'debug';
  @Prop conflictExistingVersion: string = '';
  onInstallCoexist: () => void = () => {};
  onRecheckAfterUninstall: () => void = () => {};
  onForceOverwrite: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 12 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Column({ space: 6 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
              .fontSize(20)
              .fontColor([$r('app.color.danger')])
          }
          .width(44)
          .height(44)
          .borderRadius(14)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.danger_soft'))

          Text('检测到签名证书不一致')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))

          Text(`${this.conflictBundle}${this.conflictExistingVersion ? ` (v${this.conflictExistingVersion})` : ''} 与当前证书不同，请选择处理方式`)
            .fontSize(12.5)
            .lineHeight(18)
            .textAlign(TextAlign.Center)
            .fontColor($r('app.color.text_secondary'))
        }.width('100%').alignItems(HorizontalAlign.Center)

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('同长改包共存安装（推荐）')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.brand'))
            Text(`保留原数据 · ${CoreBridge.suggestCoexistBundleName(this.conflictBundle)}`)
              .fontSize(11.5)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)

          Text('安装')
            .fontSize(12.5)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor($r('app.color.brand'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(8)
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.brand_soft'))
        .onClick(() => { this.onInstallCoexist(); })

        if (this.conflictProvisionType === 'release') {
          Button('我已手动卸载原应用，重新检测', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .borderRadius(10)
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.bg_page'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onRecheckAfterUninstall(); })
        } else {
          Button('直接覆盖安装', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .borderRadius(10)
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.bg_page'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onForceOverwrite(); })
        }

        Button('取消', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .backgroundColor($r('app.color.bg_surface'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => { this.onClose(); })
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: 26 })
      .borderRadius({ topLeft: 28, topRight: 28 })
      .backgroundColor($r('app.color.bg_card'))
      .onClick(() => {})
    }
    .width('100%').height('100%').alignItems(HorizontalAlign.Center).backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}

@Component
export struct SignOutModal {
  onKeepLocalKey: () => void = () => {};
  onWipeAccountDir: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 10 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Column({ space: 5 }) {
          Text('退出或注销当前账号')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text('建议保留本地 .p12 私钥，避免云端证书槽位浪费')
            .fontSize(12.5)
            .fontColor($r('app.color.text_secondary'))
          Text('注意：切换为不同华为开发者账号后，appIdentifier 会变化，将无法在本机直接续签当前已安装的 ArkDock 本体（需用原账号或在电脑端卸载重装）。')
            .fontSize(11.5)
            .lineHeight(16)
            .fontColor($r('app.color.warn'))
            .backgroundColor($r('app.color.warn_soft'))
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .borderRadius(10)
            .width('100%')
        }.width('100%').alignItems(HorizontalAlign.Center).margin({ bottom: 4 })

        Button('退出登录并保留私钥（推荐）', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .backgroundColor($r('app.color.brand'))
          .fontColor('#FFFFFF')
          .onClick(() => { this.onKeepLocalKey(); })

        Button('彻底抹除账号目录与私钥', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .backgroundColor($r('app.color.danger_soft'))
          .fontColor($r('app.color.danger'))
          .onClick(() => { this.onWipeAccountDir(); })

        Button('取消', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .backgroundColor($r('app.color.bg_surface'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => { this.onClose(); })
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: 26 })
      .borderRadius({ topLeft: 28, topRight: 28 })
      .backgroundColor($r('app.color.bg_card'))
      .onClick(() => {})
    }
    .width('100%').height('100%').alignItems(HorizontalAlign.Center).backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}

@Component
export struct DeleteCertModal {
  @Prop cert: CertSlot;
  onConfirmDelete: (cert: CertSlot) => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 12 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Column({ space: 6 }) {
          Text('确认删除云端调试证书')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.danger'))
          Text(`即将删除 ${this.cert.name}（到期 ${this.cert.exp}）。同华为账号换调试证书覆盖安装不会清除应用数据；若删除的是当前证书，下次签名会自动新建。`)
            .fontSize(12.5)
            .lineHeight(18)
            .textAlign(TextAlign.Center)
            .fontColor($r('app.color.text_secondary'))
        }.width('100%').alignItems(HorizontalAlign.Center)

        Row({ space: 10 }) {
          Button('取消', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
          Button('确认删除', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .backgroundColor($r('app.color.danger'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onConfirmDelete(this.cert); })
        }.width('100%')
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: 26 })
      .borderRadius({ topLeft: 28, topRight: 28 })
      .backgroundColor($r('app.color.bg_card'))
      .onClick(() => {})
    }
    .width('100%').height('100%').alignItems(HorizontalAlign.Center).backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}

@Component
export struct RenewQueueModal {
  @Link queueSeg: number;
  @Prop queue: Array<QueueItem> = [];
  @Prop managedApps: Array<ManagedApp> = [];
  @Prop cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  @Prop busyOnDeviceInstall: boolean = false;
  @Prop busyScanManaged: boolean = false;
  @Prop onDeviceStageText: string = '';

  onRemoveQueueItem: (bn: string) => void = () => {};
  onExecuteQueueAll: () => void = () => {};
  onScanInstalledApps: () => void = () => {};
  onBatchRenewExpiring: () => void = () => {};
  onManualRenewApp: (m: ManagedApp) => void = () => {};
  onRemoveManagedApp: (bn: string) => void = () => {};
  onToggleAutoRenew: (idx: number, isOn: boolean) => void = () => {};
  onClearCache: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 10 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Row() {
          Text('续签与托管管理')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Button('关闭', { type: ButtonType.Normal })
            .fontSize(12)
            .height(28)
            .borderRadius(8)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
        }.width('100%').padding({ left: 16, right: 16 })

        QueueTabView({
          queueSeg: $queueSeg,
          queue: this.queue,
          managedApps: this.managedApps,
          cacheStats: this.cacheStats,
          busyOnDeviceInstall: this.busyOnDeviceInstall,
          busyScanManaged: this.busyScanManaged,
          onDeviceStageText: this.onDeviceStageText,
          onRemoveQueueItem: (bn: string) => { this.onRemoveQueueItem(bn); },
          onExecuteQueueAll: () => { this.onExecuteQueueAll(); },
          onScanInstalledApps: () => { this.onScanInstalledApps(); },
          onBatchRenewExpiring: () => { this.onBatchRenewExpiring(); },
          onManualRenewApp: (m: ManagedApp) => { this.onManualRenewApp(m); },
          onRemoveManagedApp: (bn: string) => { this.onRemoveManagedApp(bn); },
          onToggleAutoRenew: (idx: number, isOn: boolean) => { this.onToggleAutoRenew(idx, isOn); },
          onClearCache: () => { this.onClearCache(); }
        })
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .height('82%')
      .padding({ top: 10, bottom: 16 })
      .borderRadius({ topLeft: 28, topRight: 28 })
      .backgroundColor($r('app.color.bg_page'))
      .onClick(() => {})
    }
    .width('100%').height('100%').alignItems(HorizontalAlign.Center).backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}
