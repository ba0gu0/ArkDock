import { deviceInfo } from '@kit.BasicServicesKit';
import { display } from '@kit.ArkUI';
import { ManagedApp } from '../model/UiModels';
import { resolveDeviceArt } from '../utils/DeviceArt';

@Component
export struct DashboardTabView {
  @Prop deviceModel: string = '';
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '';
  @Prop huksSynced: boolean = false;
  @Prop pcOnline: boolean = false;
  @Prop pcTransport: string = '';
  @Prop realName: boolean = true;
  @Prop managedApps: Array<ManagedApp> = [];
  @Prop expiringCount: number = 0;
  @Prop queueCount: number = 0;
  @Prop updatableCount: number = 0;
  @Prop busyScanManaged: boolean = false;
  @Prop busyBatchRenew: boolean = false;
  @StorageProp('navBarBottom') navBarBottom: number = 0;
  @StorageProp('isWideLayout') isWideLayout: boolean = false;

  onOpenHdcdConfig: () => void = () => {};
  onOpenRenewSheet: () => void = () => {};
  onOpenDesktopSync: () => void = () => {};
  onQuickScanQr: () => void = () => {};
  onNavigateTab: (tabIdx: number) => void = () => {};
  onNavigateStoreUpdatable: () => void = () => {};
  onQuickPickLocalHap: () => void = () => {};
  onQuickScanInstalled: () => void = () => {};

  private resolveDeviceIcon(): Resource {
    try {
      return resolveDeviceArt(this.deviceModel, deviceInfo.productModel, deviceInfo.deviceType.toLowerCase(),
        display.isFoldable());
    } catch (err) {
      return resolveDeviceArt(this.deviceModel, '', '', false);
    }
  }

  private deviceName(): ResourceStr {
    if (!this.deviceModel.trim()) return $r('app.string.home_device');
    if (this.deviceModel.toLowerCase() === 'emulator') return $r('app.string.home_emulator');
    return this.deviceModel;
  }

  private desktopStatus(): ResourceStr {
    if (!this.pcOnline) {
      return this.huksSynced ? $r('app.string.home_disconnected') : $r('app.string.home_wifi');
    }
    return this.pcTransport === 'usb_rport' ? $r('app.string.home_usb') : $r('app.string.home_lan');
  }

  private debugStatus(): Resource {
    if (!this.hdcdOnline) return $r('app.string.home_debug_off');
    if (this.hdcdPort.length > 0) return $r('app.string.home_debug_port', this.hdcdPort);
    return $r('app.string.home_debug_on');
  }

  @Builder
  DeviceCard() {
    Column({ space: 16 }) {
      Row({ space: 12 }) {
        Image(this.resolveDeviceIcon())
          .width(62).height(52)
          .padding(3)
          .objectFit(ImageFit.Contain)
          .borderRadius(15)
          .backgroundColor($r('app.color.hero_button'))
        Column({ space: 4 }) {
          Text(this.deviceName())
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.huksSynced ? $r('app.string.home_creds') : $r('app.string.home_no_creds'))
            .fontSize(13)
            .fontColor($r('app.color.on_hero'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([Color.White])
      }
      .width('100%')
      .accessibilityGroup(true)
      .onClick(() => { this.onOpenDesktopSync(); })

      Divider().color($r('app.color.hero_divider'))
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text($r('app.string.home_debug'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
          Text(this.debugStatus()).fontSize(13).fontColor($r('app.color.on_hero'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)

        Button(this.hdcdOnline ? $r('app.string.home_manage') : $r('app.string.home_setup'), { type: ButtonType.Normal })
          .height(40)
          .borderRadius(10)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.primary_fill'))
          .backgroundColor(Color.White)
          .onClick(() => { this.onOpenHdcdConfig(); })
      }.width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(18)
    .borderRadius(22)
    .linearGradient({
      angle: 120,
      colors: [[$r('app.color.hero_start'), 0], [$r('app.color.hero_end'), 1]]
    })
  }

  @Builder
  DesktopRow() {
    Row({ space: 10 }) {
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.matebook_and_phone_fill'))
          .fontSize(23)
          .fontColor([this.pcOnline ? $r('app.color.success') : $r('app.color.brand')])
        Column({ space: 4 }) {
          Text($r('app.string.home_desktop'))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text(this.desktopStatus())
            .fontSize(12.5)
            .fontColor($r('app.color.text_muted'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }
      .layoutWeight(1)
      .constraintSize({ minHeight: 44 })
      .accessibilityGroup(true)
      .onClick(() => { this.onOpenDesktopSync(); })

      Button(this.pcOnline ? $r('app.string.home_manage') : $r('app.string.home_scan_qr'), { type: ButtonType.Normal })
        .height(40)
        .borderRadius(10)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .backgroundColor($r('app.color.brand_soft'))
        .fontColor($r('app.color.brand'))
        .onClick(() => {
          if (this.pcOnline) this.onOpenDesktopSync();
          else this.onQuickScanQr();
        })
    }
    .width('100%')
    .padding({ left: 18, right: 14, top: 14, bottom: 14 })
    .borderRadius(18)
    .backgroundColor($r('app.color.bg_card'))
  }

  @Builder
  PendingActions() {
    Column({ space: 8 }) {
      if (this.queueCount > 0 || this.expiringCount > 0) {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            if (this.expiringCount > 0) {
              Text($r('app.string.home_expiring', this.expiringCount))
                .fontColor($r('app.color.warn')).fontSize(14).fontWeight(FontWeight.Medium)
            }
            if (this.queueCount > 0) {
              Text($r('app.string.home_queue', this.queueCount))
                .fontColor($r('app.color.text_primary')).fontSize(14)
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Button(this.busyBatchRenew ? $r('app.string.home_processing') :
            (this.queueCount > 0 ? $r('app.string.home_review') : $r('app.string.home_renew')), { type: ButtonType.Normal })
            .fontSize(13)
            .height(40)
            .borderRadius(10)
            .enabled(!this.busyBatchRenew)
            .backgroundColor($r('app.color.primary_fill'))
            .fontColor(Color.White)
            .onClick(() => { this.onOpenRenewSheet(); })
        }.width('100%')
      }
      if (this.hdcdOnline && this.updatableCount > 0) {
        Row({ space: 8 }) {
          Text($r('app.string.home_updates', this.updatableCount))
            .fontSize(14).fontColor($r('app.color.text_primary')).layoutWeight(1)
          Button($r('app.string.home_show_updates'), { type: ButtonType.Normal })
            .height(40)
            .borderRadius(10)
            .fontSize(13)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .onClick(() => { this.onNavigateStoreUpdatable(); })
        }.width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(18)
    .backgroundColor($r('app.color.bg_card'))
  }

  @Builder
  Shortcut(symbol: Resource, title: Resource, enabled: boolean, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        SymbolGlyph(symbol).fontSize(19).fontColor([$r('app.color.brand')])
        Text(title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.justifyContent(FlexAlign.Center)
    }
    .layoutWeight(1)
    .height(62)
    .padding({ left: 8, right: 8 })
    .borderRadius(12)
    .enabled(enabled)
    .backgroundColor($r('app.color.bg_card'))
    .onClick(() => { action(); })
  }

  @Builder
  EmptyApps() {
    Column({ space: 9 }) {
      Text($r('app.string.home_empty'))
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text($r('app.string.home_empty_hint'))
        .fontSize(13)
        .lineHeight(20)
        .textAlign(TextAlign.Center)
        .fontColor($r('app.color.text_secondary'))
      Button($r('app.string.home_store'), { type: ButtonType.Normal })
        .height(42)
        .borderRadius(10)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .margin({ top: 6 })
        .backgroundColor($r('app.color.brand_soft'))
        .fontColor($r('app.color.brand'))
        .onClick(() => { this.onNavigateTab(1); })
    }
    .width('100%')
    .padding(22)
    .borderRadius(20)
    .backgroundColor($r('app.color.bg_card'))
  }

  private priorityApps(): ManagedApp[] {
    return this.managedApps.slice()
      .sort((a: ManagedApp, b: ManagedApp) => a.daysLeft - b.daysLeft)
      .slice(0, 6);
  }

  private expiryLabel(days: number): Resource {
    if (days <= 0) return $r('app.string.home_expired');
    return $r('app.string.home_days', days);
  }

  private expiryColor(days: number): Resource {
    if (days <= 0) return $r('app.color.danger');
    return days <= 7 ? $r('app.color.warn') : $r('app.color.success');
  }

  @Builder
  AppRow(app: ManagedApp) {
    Row({ space: 12 }) {
      Text((app.name || app.bundleName).slice(0, 1).toUpperCase())
        .width(40).height(40)
        .borderRadius(12)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .textAlign(TextAlign.Center)
        .backgroundColor($r('app.color.brand_soft'))
        .fontColor($r('app.color.brand'))
      Column({ space: 3 }) {
        Text(app.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(app.bundleName)
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.expiryLabel(app.daysLeft))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.expiryColor(app.daysLeft))
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .accessibilityGroup(true)
    .onClick(() => { this.onOpenRenewSheet(); })
  }

  @Builder
  ManagedApps() {
    Row() {
      Text($r('app.string.home_managed'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      Text(this.managedApps.length.toLocaleString())
        .fontSize(14)
        .fontColor($r('app.color.text_muted'))
        .margin({ left: 6 })
      Blank()
      Row({ space: 4 }) {
        Text($r('app.string.home_renew')).fontSize(14).fontColor($r('app.color.brand'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([$r('app.color.brand')])
      }
      .height(44)
      .accessibilityGroup(true)
      .onClick(() => { this.onOpenRenewSheet(); })
    }.width('100%').padding({ left: 2, right: 2 })
    if (this.managedApps.length === 0) {
      this.EmptyApps()
    } else {
      Column() {
        ForEach(this.priorityApps(), (app: ManagedApp, idx: number) => {
          if (idx > 0) {
            Divider().color($r('app.color.border_subtle'))
          }
          this.AppRow(app)
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
      .borderRadius(18)
      .backgroundColor($r('app.color.bg_card'))
    }
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        this.DeviceCard()
        this.DesktopRow()
        if (this.queueCount > 0 || this.expiringCount > 0 || (this.hdcdOnline && this.updatableCount > 0)) {
          this.PendingActions()
        }
        Row({ space: 12 }) {
          this.Shortcut($r('sys.symbol.plus'), $r('app.string.home_import'), true,
            () => { this.onQuickPickLocalHap(); })
          this.Shortcut($r('sys.symbol.magnifyingglass'),
            this.busyScanManaged ? $r('app.string.home_scanning') : $r('app.string.home_scan'),
            !this.busyScanManaged, () => { this.onQuickScanInstalled(); })
        }.width('100%')
        this.ManagedApps()
      }
      .width('100%')
      .constraintSize({ maxWidth: 800 })
      .padding({ left: 16, right: 16, top: 6, bottom: this.isWideLayout ? 16 : 92 + Math.max(10, this.navBarBottom) })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }
}
