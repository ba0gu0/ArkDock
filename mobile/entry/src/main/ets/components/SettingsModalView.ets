import { SandboxCacheStats } from '../model/UiModels';

interface ThemeOptionItem {
  id: string;
  label: string;
  desc: string;
}

const THEME_OPTIONS: Array<ThemeOptionItem> = [
  { id: 'system', label: '跟随系统', desc: '自动随系统深浅色与状态栏联动' },
  { id: 'light', label: '浅色模式', desc: '始终使用清爽明亮界面' },
  { id: 'dark', label: '深色模式', desc: '低眩光深蓝夜色界面' }
];

@Component
export struct SettingsModalView {
  @Prop sheetType: string = '';
  @Prop themePref: string = 'system';
  @Prop keepOriginalBundle: boolean = true;
  @Prop useInstallCache: boolean = true;
  @Prop cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  @Prop repoCount: number = 0;
  @Prop managedCount: number = 0;
  @Prop historyCount: number = 0;
  @Prop selfVersionName: string = '2.0.0';
  @Prop selfUpdateBusy: boolean = false;
  @Prop selfUpdateState: string = 'idle';
  @Prop selfUpdateLatest: string = '';
  @Prop selfUpdateMessage: string = '';

  @StorageProp('sheetBottomInset') sheetBottomInset: number = 0;

  onChangeTheme: (pref: string) => void = () => {};
  onChangeBundlePolicy: (keepOriginal: boolean) => void = () => {};
  onToggleUseCache: (isOn: boolean) => void = () => {};
  onClearCache: () => void = () => {};
  onCheckSelfUpdate: () => void = () => {};
  onDownloadSelfUpdate: () => void = () => {};
  onClose: () => void = () => {};

  private sheetTitle(): string {
    if (this.sheetType === 'theme') return '外观主题';
    if (this.sheetType === 'sign_policy') return '签名与安装策略';
    if (this.sheetType === 'cache') return '存储与缓存清理';
    if (this.sheetType === 'update') return '检查应用更新';
    return '设置';
  }

  @Builder
  ThemeSheetBody() {
    Column({ space: 8 }) {
      ForEach(THEME_OPTIONS, (opt: ThemeOptionItem) => {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(opt.label)
              .fontSize(14)
              .fontWeight(this.themePref === opt.id ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.themePref === opt.id ? $r('app.color.brand') : $r('app.color.text_primary'))
            Text(opt.desc)
              .fontSize(11.5)
              .fontColor($r('app.color.text_muted'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)

          Row()
            .width(18)
            .height(18)
            .borderRadius(9)
            .backgroundColor(this.themePref === opt.id ? $r('app.color.brand') : Color.Transparent)
            .border({
              width: 1.5,
              radius: 9,
              color: this.themePref === opt.id ? $r('app.color.brand') : $r('app.color.border_subtle')
            })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .borderRadius(14)
        .backgroundColor(this.themePref === opt.id ? $r('app.color.brand_soft') : $r('app.color.bg_page'))
        .border({
          width: 1,
          radius: 14,
          color: this.themePref === opt.id ? $r('app.color.brand') : Color.Transparent
        })
        .onClick(() => { this.onChangeTheme(opt.id); })
      }, (opt: ThemeOptionItem) => opt.id)

      Button('完成', { type: ButtonType.Normal })
        .width('100%')
        .height(44)
        .borderRadius(10)
        .margin({ top: 4 })
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .backgroundColor($r('app.color.bg_surface'))
        .fontColor($r('app.color.text_primary'))
        .onClick(() => { this.onClose(); })
    }.width('100%')
  }

  @Builder
  SignPolicySheetBody() {
    Column({ space: 12 }) {
      Column({ space: 8 }) {
        Text('本地自签默认包名')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Row({ space: 8 }) {
          Button('保留原包名', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(38)
            .borderRadius(8)
            .fontSize(13)
            .fontWeight(this.keepOriginalBundle ? FontWeight.Bold : FontWeight.Medium)
            .backgroundColor(this.keepOriginalBundle ? $r('app.color.brand') : $r('app.color.bg_surface'))
            .fontColor(this.keepOriginalBundle ? '#FFFFFF' : $r('app.color.text_primary'))
            .onClick(() => { this.onChangeBundlePolicy(true); })
          Button('自动共存包名', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(38)
            .borderRadius(8)
            .fontSize(13)
            .fontWeight(!this.keepOriginalBundle ? FontWeight.Bold : FontWeight.Medium)
            .backgroundColor(!this.keepOriginalBundle ? $r('app.color.brand') : $r('app.color.bg_surface'))
            .fontColor(!this.keepOriginalBundle ? '#FFFFFF' : $r('app.color.text_primary'))
            .onClick(() => { this.onChangeBundlePolicy(false); })
        }.width('100%')
        Text('与系统正式版签名冲突时，可切换为等长共存包名双开安装。')
          .fontSize(11.5)
          .lineHeight(17)
          .fontColor($r('app.color.text_muted'))
          .width('100%')
      }
      .width('100%')
      .padding(14)
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_page'))

      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('安装时优先复用本地缓存')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Text('同版本 .hap 已存在沙箱时跳过重复下载')
            .fontSize(11.5)
            .fontColor($r('app.color.text_muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.useInstallCache })
          .onChange((isOn: boolean) => { this.onToggleUseCache(isOn); })
      }
      .width('100%')
      .padding(14)
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_page'))
      .alignItems(VerticalAlign.Center)

      Button('完成', { type: ButtonType.Normal })
        .width('100%')
        .height(44)
        .borderRadius(10)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .backgroundColor($r('app.color.bg_surface'))
        .fontColor($r('app.color.text_primary'))
        .onClick(() => { this.onClose(); })
    }.width('100%')
  }

  @Builder
  CacheSheetBody() {
    Column({ space: 12 }) {
      Column({ space: 6 }) {
        Row() {
          Text('沙箱安装包缓存')
            .fontSize(13.5)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Text(`${this.cacheStats.totalLabel} · ${this.cacheStats.fileCount} 个文件`)
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand'))
        }.width('100%')
        Text('清理仅删除已下载和重签临时 .hap，不会影响 HUKS 私钥、调试证书与华为账号会话。')
          .fontSize(11.5)
          .lineHeight(17)
          .fontColor($r('app.color.text_muted'))
          .width('100%')
      }
      .width('100%')
      .padding(14)
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_page'))

      Column({ space: 4 }) {
        Text('本地数据库概览 (SQLite)')
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Text(`${this.repoCount} 个软件源 · ${this.managedCount} 款托管应用 · ${this.historyCount} 条自签历史`)
          .fontSize(11.5)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      .width('100%')
      .padding(14)
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_page'))

      Row({ space: 10 }) {
        Button('关闭', { type: ButtonType.Normal })
          .layoutWeight(1)
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .backgroundColor($r('app.color.bg_surface'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => { this.onClose(); })
        Button('一键清理缓存', { type: ButtonType.Normal })
          .layoutWeight(1.4)
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .enabled(this.cacheStats.fileCount > 0)
          .backgroundColor($r('app.color.danger_soft'))
          .fontColor($r('app.color.danger'))
          .onClick(() => { this.onClearCache(); })
      }.width('100%')
    }.width('100%')
  }

  @Builder
  UpdateSheetBody() {
    Column({ space: 12 }) {
      Column({ space: 8 }) {
        Row() {
          Text('当前客户端版本')
            .fontSize(13.5)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Text(`v${this.selfVersionName}`)
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.brand'))
            .backgroundColor($r('app.color.brand_soft'))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(6)
        }.width('100%').alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          if (this.selfUpdateBusy) {
            LoadingProgress().width(16).height(16).color($r('app.color.brand'))
          }
          Text(this.selfUpdateMessage || '直连 GitHub (ba0gu0/ArkDock) 检查方舟坞移动端新版本')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(this.selfUpdateState === 'available'
              ? $r('app.color.brand')
              : this.selfUpdateState === 'error'
                ? $r('app.color.danger')
                : $r('app.color.text_secondary'))
            .layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding(14)
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_page'))

      Row({ space: 10 }) {
        Button('关闭', { type: ButtonType.Normal })
          .layoutWeight(1)
          .height(44)
          .borderRadius(10)
          .fontSize(14)
          .backgroundColor($r('app.color.bg_surface'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => { this.onClose(); })

        if (this.selfUpdateState === 'available' && this.selfUpdateLatest.length > 0) {
          Button(`下载 v${this.selfUpdateLatest}`, { type: ButtonType.Normal })
            .layoutWeight(1.5)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .backgroundColor($r('app.color.primary_fill'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onDownloadSelfUpdate(); })
        } else {
          Button(this.selfUpdateBusy ? '检查中…' : '立即检查更新', { type: ButtonType.Normal })
            .layoutWeight(1.5)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .enabled(!this.selfUpdateBusy)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onCheckSelfUpdate(); })
        }
      }.width('100%')
    }.width('100%')
  }

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 14 }) {
        Row()
          .width(38)
          .height(4)
          .borderRadius(2)
          .backgroundColor($r('app.color.bg_surface'))

        Row() {
          Text(this.sheetTitle())
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          if (this.sheetType === 'update' && this.selfUpdateState === 'available') {
            Button(this.selfUpdateBusy ? '检查中…' : '重新检查', { type: ButtonType.Normal })
              .fontSize(12)
              .height(28)
              .borderRadius(8)
              .enabled(!this.selfUpdateBusy)
              .backgroundColor($r('app.color.brand_soft'))
              .fontColor($r('app.color.brand'))
              .onClick(() => { this.onCheckSelfUpdate(); })
          }
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.sheetType === 'theme') {
          this.ThemeSheetBody()
        } else if (this.sheetType === 'sign_policy') {
          this.SignPolicySheetBody()
        } else if (this.sheetType === 'cache') {
          this.CacheSheetBody()
        } else if (this.sheetType === 'update') {
          this.UpdateSheetBody()
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: Math.max(22, this.sheetBottomInset + 10) })
      .borderRadius({ topLeft: 28, topRight: 28 })
      .backgroundColor($r('app.color.bg_card'))
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(15, 23, 42, 0.45)')
  }
}
