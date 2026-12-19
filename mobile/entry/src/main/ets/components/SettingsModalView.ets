import { SandboxCacheStats } from '../model/UiModels';

@Component
export struct SettingsModalView {
  @Prop themePref: string = 'system';
  @Prop keepOriginalBundle: boolean = true;
  @Prop useInstallCache: boolean = true;
  @Prop cacheStats: SandboxCacheStats = { fileCount: 0, totalBytes: 0, totalLabel: '0 KB' };
  @Prop repoCount: number = 0;
  @Prop managedCount: number = 0;
  @Prop historyCount: number = 0;

  onChangeTheme: (pref: string) => void = () => {};
  onChangeBundlePolicy: (keepOriginal: boolean) => void = () => {};
  onToggleUseCache: (isOn: boolean) => void = () => {};
  onClearCache: () => void = () => {};
  onCopyDiagForXiaoyi: () => void = () => {};
  onExportDiagFile: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Column({ space: 12 }) {
        Row() {
          Text('偏好设置与存储管理')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Button('关闭')
            .fontSize(12)
            .height(28)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => this.onClose())
        }.width('100%')

        Scroll() {
          Column({ space: 12 }) {
        // 外观主题
        Column({ space: 6 }) {
          Text('外观主题')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Row({ space: 6 }) {
            ForEach([
              { id: 'system', label: '跟随系统' },
              { id: 'light', label: '浅色' },
              { id: 'dark', label: '深色' }
            ], (opt: Record<string, string>) => {
              Button(opt['label'])
                .layoutWeight(1)
                .height(32)
                .fontSize(12)
                .backgroundColor(this.themePref === opt['id'] ? $r('app.color.brand') : $r('app.color.bg_surface'))
                .fontColor(this.themePref === opt['id'] ? '#FFFFFF' : $r('app.color.text_primary'))
                .onClick(() => this.onChangeTheme(opt['id']))
            })
          }.width('100%')
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_page'))

        // 签名与安装策略
        Column({ space: 10 }) {
          Text('签名与安装策略')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .width('100%')

          Column({ space: 6 }) {
            Text('本地自签默认包名')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
            Row({ space: 6 }) {
              Button('保留原包名')
                .layoutWeight(1)
                .height(30)
                .fontSize(11.5)
                .backgroundColor(this.keepOriginalBundle ? $r('app.color.brand') : $r('app.color.bg_surface'))
                .fontColor(this.keepOriginalBundle ? '#FFFFFF' : $r('app.color.text_primary'))
                .onClick(() => this.onChangeBundlePolicy(true))
              Button('自动共存包名')
                .layoutWeight(1)
                .height(30)
                .fontSize(11.5)
                .backgroundColor(!this.keepOriginalBundle ? $r('app.color.brand') : $r('app.color.bg_surface'))
                .fontColor(!this.keepOriginalBundle ? '#FFFFFF' : $r('app.color.text_primary'))
                .onClick(() => this.onChangeBundlePolicy(false))
            }.width('100%')
          }.width('100%')

          Row() {
            Column({ space: 2 }) {
              Text('安装时优先复用本地缓存')
                .fontSize(12.5)
                .fontColor($r('app.color.text_primary'))
              Text('同版本 .hap 已在沙箱时跳过重复下载')
                .fontSize(10.5)
                .fontColor($r('app.color.text_muted'))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.useInstallCache })
              .onChange((isOn: boolean) => this.onToggleUseCache(isOn))
          }.width('100%')
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_page'))

        // 沙箱缓存与数据库统计
        Column({ space: 8 }) {
          Text('存储与数据库')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Row() {
            Column({ space: 2 }) {
              Text(`安装包缓存：${this.cacheStats.totalLabel} (${this.cacheStats.fileCount} 个文件)`)
                .fontSize(12)
                .fontColor($r('app.color.text_primary'))
              Text('清理不会影响 HUKS 私钥、证书与账号会话')
                .fontSize(10.5)
                .fontColor($r('app.color.text_muted'))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Button('一键清理')
              .fontSize(11)
              .height(28)
              .enabled(this.cacheStats.fileCount > 0)
              .backgroundColor($r('app.color.danger_soft'))
              .fontColor($r('app.color.danger'))
              .onClick(() => this.onClearCache())
          }.width('100%')
          Text(`SQLite (arkdock_mobile.db) · ${this.repoCount} 软件源 / ${this.managedCount} 托管应用 / ${this.historyCount} 自签历史`)
            .fontSize(11)
            .fontColor($r('app.color.text_muted'))
            .width('100%')
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_page'))

        // 问题诊断与小艺排错
        Column({ space: 8 }) {
          Text('小艺排错与使用帮助')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .width('100%')
          Text('打包完整使用帮助手册与脱敏运行日志，支持长按卡片原生拖给小艺、系统分享或用小艺直接打开文档')
            .fontSize(10.5)
            .fontColor($r('app.color.text_muted'))
            .width('100%')
          Row({ space: 8 }) {
            Button('问小艺排错与帮助')
              .layoutWeight(1)
              .height(32)
              .fontSize(12)
              .backgroundColor($r('app.color.brand'))
              .fontColor('#FFFFFF')
              .onClick(() => this.onCopyDiagForXiaoyi())
            Button('导出诊断 (.md)')
              .layoutWeight(1)
              .height(32)
              .fontSize(12)
              .backgroundColor($r('app.color.bg_surface'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => this.onExportDiagFile())
          }.width('100%')
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_page'))
          }.width('100%')
        }
        .constraintSize({ maxHeight: '76%' })
        .scrollBar(BarState.Off)
      }
      .width('92%')
      .constraintSize({ maxWidth: 460 })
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
