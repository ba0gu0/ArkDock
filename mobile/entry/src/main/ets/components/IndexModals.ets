import { storeDownloadUrl } from '../store/StoreDownload';
import { RepoItem, StoreApp } from '../model/UiModels';

@Component
export struct StoreAppDetailModal {
  @Prop app: StoreApp;
  @Prop busyDownloadId: string = '';
  @Prop busyOnDeviceInstall: boolean = false;
  onDownloadAndInspect: (app: StoreApp) => void = () => {};
  onTriggerInstall: (app: StoreApp) => void = () => {};
  onClose: () => void = () => {};

  private isDownloadable(): boolean {
    return storeDownloadUrl(this.app).length > 0;
  }

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 12 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(`${this.app.name} ${this.app.hasUpdate ? 'v' + this.app.checkedVersion : this.app.version}`)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text(this.app.category || '未分类')
              .fontSize(12)
              .fontColor($r('app.color.text_muted'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)

          Button('关闭', { type: ButtonType.Capsule })
            .fontSize(12)
            .height(40)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 12 }) {
            if (this.app.installedVersion) {
              Text(`已安装 ${this.app.installedVersion}${this.app.checkNote ? ' · ' + this.app.checkNote : ''}`)
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.brand')).width('100%')
            }
            if (this.app.summary) {
              Text(this.app.summary).fontSize(14).lineHeight(21)
                .fontColor($r('app.color.text_primary')).width('100%')
            }
            if (this.app.aclNote.length > 0) {
              Text(this.app.aclNote)
                .fontSize(12.5)
                .lineHeight(18)
                .fontColor($r('app.color.brand'))
                .backgroundColor($r('app.color.brand_soft'))
                .padding(12)
                .borderRadius(14)
                .width('100%')
            }

            if (this.app.changelog.length > 0) {
              Text(this.app.changelog)
                .fontSize(13)
                .lineHeight(19)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
            }

            if (this.app.sha256.length > 0) {
              Text(`SHA-256: ${this.app.sha256}`)
                .fontSize(11)
                .fontColor($r('app.color.text_muted'))
                .copyOption(CopyOptions.LocalDevice)
                .width('100%')
            }
          }.width('100%')
        }
        .constraintSize({ maxHeight: '55%' })
        .scrollBar(BarState.Off)

        Row({ space: 10 }) {
          if (this.isDownloadable()) {
            Button(this.busyDownloadId === this.app.id ? '下载中…' : '下载并解析', { type: ButtonType.Capsule })
              .layoutWeight(1)
              .height(44)
              .fontSize(13.5)
              .fontWeight(FontWeight.Medium)
              .enabled(this.busyDownloadId.length === 0 && !this.busyOnDeviceInstall)
              .backgroundColor($r('app.color.bg_surface'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => { this.onDownloadAndInspect(this.app); })
          }
          Button(!this.isDownloadable()
            ? ((this.app.downloadUrl || '').startsWith('file://') ? '仅支持电脑端本地安装' : '示例模板 · 暂未配置源')
            : (this.busyDownloadId === this.app.id ? '下载中…' : (this.app.hasUpdate ? '立即更新' : ((this.app.installedVersion && this.app.installedVersion.length > 0) ? '重新签名并安装' : '下载并安装'))), { type: ButtonType.Capsule })
            .layoutWeight(1.2)
            .height(44)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .enabled(this.isDownloadable() && this.busyDownloadId.length === 0 && !this.busyOnDeviceInstall)
            .backgroundColor(this.isDownloadable() ? $r('app.color.brand') : $r('app.color.bg_surface'))
            .fontColor(this.isDownloadable() ? '#FFFFFF' : $r('app.color.text_muted'))
            .onClick(() => { this.onTriggerInstall(this.app); })
        }.width('100%').margin({ top: 4 })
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
export struct HdcdProbeModal {
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '';
  @Prop scanHint: string = '';
  @Prop busyDiscoverHdcd: boolean = false;
  @Prop hdcdDiscoverProgress: number = 0;
  @Prop hdcdDiscoverStage: string = '';
  @Prop fullDeviceUdid: string = '';
  @Link manualPortInput: string;
  @State showTroubleshoot: boolean = false;
  onOpenSystemAbout: () => void = () => {};
  onOpenDevOptions: () => void = () => {};
  onAutoDiscover: () => void = () => {};
  onHandshakeAndSave: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => {
        if (!this.busyDiscoverHdcd) {
          this.onClose();
        }
      })

      Column({ space: 12 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Row({ space: 8 }) {
          Text('本机无线调试通道')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Row({ space: 5 }) {
            Row()
              .width(6)
              .height(6)
              .borderRadius(3)
              .backgroundColor(this.hdcdOnline ? $r('app.color.success') : $r('app.color.warn'))
            Text(this.hdcdOnline ? `:${this.hdcdPort || '41823'}` : '未连接')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.hdcdOnline ? $r('app.color.success') : $r('app.color.warn'))
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(999)
          .backgroundColor(this.hdcdOnline ? $r('app.color.success_soft') : $r('app.color.warn_soft'))
          Blank()
          Button('关闭', { type: ButtonType.Capsule })
            .fontSize(12)
            .height(28)
            .enabled(!this.busyDiscoverHdcd)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 12 }) {
            if (this.busyDiscoverHdcd || (this.hdcdDiscoverProgress > 0 && this.hdcdDiscoverStage.length > 0)) {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  if (this.busyDiscoverHdcd) {
                    LoadingProgress()
                      .width(20)
                      .height(20)
                      .color($r('app.color.brand'))
                  } else {
                    Row()
                      .width(8)
                      .height(8)
                      .borderRadius(4)
                      .backgroundColor(this.hdcdOnline ? $r('app.color.success') : $r('app.color.warn'))
                  }
                  Text(this.hdcdDiscoverStage || '正在探测本机无线调试…')
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.busyDiscoverHdcd
                      ? $r('app.color.text_primary')
                      : (this.hdcdOnline ? $r('app.color.success') : $r('app.color.warn')))
                    .layoutWeight(1)
                  Text(`${Math.round(this.hdcdDiscoverProgress)}%`)
                    .fontSize(11.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.busyDiscoverHdcd
                      ? $r('app.color.brand')
                      : (this.hdcdOnline ? $r('app.color.success') : $r('app.color.warn')))
                }.width('100%').alignItems(VerticalAlign.Center)

                Progress({ value: this.hdcdDiscoverProgress, total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .height(6)
                  .color(this.busyDiscoverHdcd
                    ? $r('app.color.brand')
                    : (this.hdcdOnline ? $r('app.color.success') : $r('app.color.warn')))
                  .backgroundColor($r('app.color.bg_card'))

                if (this.scanHint.length > 0) {
                  Text(this.scanHint)
                    .fontSize(11.5)
                    .lineHeight(17)
                    .fontColor($r('app.color.text_muted'))
                    .width('100%')
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }
              .width('100%')
              .padding(12)
              .borderRadius(14)
              .backgroundColor(this.busyDiscoverHdcd
                ? $r('app.color.brand_soft')
                : (this.hdcdOnline ? $r('app.color.success_soft') : $r('app.color.warn_soft')))
            } else {
              Text(this.scanHint)
                .fontSize(12.5)
                .lineHeight(18)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
            }

            if (this.fullDeviceUdid.length > 0) {
              Column({ space: 3 }) {
                Text('完整设备 UDID').fontSize(11.5).fontColor($r('app.color.text_muted'))
                Text(this.fullDeviceUdid)
                  .fontSize(11.5)
                  .fontColor($r('app.color.text_primary'))
                  .copyOption(CopyOptions.LocalDevice)
                  .width('100%')
                  .padding(10)
                  .borderRadius(10)
                  .backgroundColor($r('app.color.bg_page'))
              }.alignItems(HorizontalAlign.Start).width('100%')
            }

            Button(this.busyDiscoverHdcd ? '正在自动探测本机无线调试…' : '自动发现并连接本机无线调试', { type: ButtonType.Capsule })
              .width('100%')
              .height(44)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .enabled(!this.busyDiscoverHdcd)
              .backgroundColor($r('app.color.brand'))
              .fontColor('#FFFFFF')
              .onClick(() => { this.onAutoDiscover(); })

            Row() {
              Text(this.showTroubleshoot ? '收起排查与手动设置 ▲' : '遇到问题？查看开启引导或手动输入端口 ▼')
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.brand'))
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ top: 4, bottom: 2 })
            .onClick(() => { this.showTroubleshoot = !this.showTroubleshoot; })

            if (this.showTroubleshoot || (!this.hdcdOnline && this.scanHint.includes('未探测'))) {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  Button('系统信息（关于本机）', { type: ButtonType.Capsule })
                    .layoutWeight(1)
                    .height(38)
                    .fontSize(12)
                    .backgroundColor($r('app.color.bg_surface'))
                    .fontColor($r('app.color.text_primary'))
                    .onClick(() => { this.onOpenSystemAbout(); })
                  Button('直达开发者选项', { type: ButtonType.Capsule })
                    .layoutWeight(1)
                    .height(38)
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .backgroundColor($r('app.color.brand_soft'))
                    .fontColor($r('app.color.brand'))
                    .onClick(() => { this.onOpenDevOptions(); })
                }.width('100%')

                Row({ space: 8 }) {
                  TextInput({ text: this.manualPortInput, placeholder: '手动输入无线调试端口' })
                    .type(InputType.Number)
                    .layoutWeight(1)
                    .height(40)
                    .fontSize(13)
                    .borderRadius(12)
                    .fontColor($r('app.color.text_primary'))
                    .placeholderColor($r('app.color.text_muted'))
                    .backgroundColor($r('app.color.bg_input'))
                    .onChange((v: string) => { this.manualPortInput = v; })
                  Button('握手保存', { type: ButtonType.Normal })
                    .height(40)
                    .width(88)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .borderRadius(12)
                    .backgroundColor($r('app.color.brand_soft'))
                    .fontColor($r('app.color.brand'))
                    .onClick(() => { this.onHandshakeAndSave(); })
                }.width('100%')
              }
              .width('100%')
              .padding(12)
              .borderRadius(14)
              .backgroundColor($r('app.color.bg_page'))
            }
          }.width('100%')
        }
        .constraintSize({ maxHeight: '72%' })
        .scrollBar(BarState.Off)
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
export struct RepoManagerModal {
  @Prop repos: RepoItem[] = [];
  @Prop repoRefreshing: boolean = false;
  @Link newRepoName: string;
  @Link newRepoUrl: string;
  onRemoveRepo: (repo: RepoItem) => void = () => {};
  onImportLocalJson: () => void = () => {};
  onAddAndFetch: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => { this.onClose(); })

      Column({ space: 12 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Row() {
          Text('软件源')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Button('导入 .json', { type: ButtonType.Capsule })
            .fontSize(12)
            .height(30)
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .enabled(!this.repoRefreshing)
            .onClick(() => { this.onImportLocalJson(); })
        }.width('100%')

        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.repos, (r: RepoItem) => {
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(`${r.name} · ${r.appCount || 0} 个应用`).fontSize(13.5).fontWeight(FontWeight.Bold).fontColor($r('app.color.text_primary'))
                  Text(r.builtin ? '内置目录 · GitHub 稳定版' : r.url).fontSize(11.5).fontColor($r('app.color.text_muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                if (!r.builtin) {
                  Button('移除', { type: ButtonType.Capsule })
                    .fontSize(11.5)
                    .height(40)
                    .backgroundColor($r('app.color.danger_soft'))
                    .fontColor($r('app.color.danger'))
                    .enabled(!this.repoRefreshing)
                    .onClick(() => { this.onRemoveRepo(r); })
                }
              }.width('100%').padding(12).backgroundColor($r('app.color.bg_page')).borderRadius(14)
            })

            TextInput({ text: this.newRepoName, placeholder: '软件源名称' })
              .height(42)
              .fontSize(13)
              .borderRadius(12)
              .fontColor($r('app.color.text_primary'))
              .placeholderColor($r('app.color.text_muted'))
              .backgroundColor($r('app.color.bg_input'))
              .onChange((v: string) => { this.newRepoName = v; })

            TextInput({ text: this.newRepoUrl, placeholder: 'source.json 或 GitHub 仓库地址' })
              .height(42)
              .fontSize(13)
              .borderRadius(12)
              .fontColor($r('app.color.text_primary'))
              .placeholderColor($r('app.color.text_muted'))
              .backgroundColor($r('app.color.bg_input'))
              .onChange((v: string) => { this.newRepoUrl = v; })
          }.width('100%')
        }
        .constraintSize({ maxHeight: '62%' })
        .scrollBar(BarState.Off)

        Row({ space: 10 }) {
          Button('关闭', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(44)
            .fontSize(14)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
          Button(this.repoRefreshing ? '拉取中…' : '添加并拉取', { type: ButtonType.Capsule })
            .layoutWeight(1.5)
            .height(44)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .enabled(!this.repoRefreshing)
            .backgroundColor($r('app.color.brand'))
            .fontColor('#FFFFFF')
            .onClick(() => { this.onAddAndFetch(); })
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
