import { RepoItem } from '../model/UiModels';
export { StoreAppDetailModal } from './StoreAppDetailModal';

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
          Button('关闭', { type: ButtonType.Normal })
            .fontSize(12)
            .height(28)
            .borderRadius(8)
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

            Button(this.busyDiscoverHdcd ? '正在自动探测本机无线调试…' : '自动发现并连接本机无线调试', { type: ButtonType.Normal })
              .width('100%')
              .height(44)
              .borderRadius(10)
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
                  Button('系统信息（关于本机）', { type: ButtonType.Normal })
                    .layoutWeight(1)
                    .height(38)
                    .borderRadius(10)
                    .fontSize(12)
                    .backgroundColor($r('app.color.bg_surface'))
                    .fontColor($r('app.color.text_primary'))
                    .onClick(() => { this.onOpenSystemAbout(); })
                  Button('直达开发者选项', { type: ButtonType.Normal })
                    .layoutWeight(1)
                    .height(38)
                    .borderRadius(10)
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
                    .borderRadius(10)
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
  @Prop refreshingRepoId: string = '';
  @Prop repoSyncNotice: string = '';
  @Prop repoSyncFailed: boolean = false;
  @Link newRepoName: string;
  @Link newRepoUrl: string;
  onRefreshAllRepos: () => void = () => {};
  onRefreshSingleRepo: (repo: RepoItem) => void = () => {};
  onRemoveRepo: (repo: RepoItem) => void = () => {};
  onImportLocalJson: () => void = () => {};
  onAddAndFetch: () => void = () => {};
  onClose: () => void = () => {};

  private formatSyncTime(ts?: number): string {
    if (!ts || ts <= 0) return '';
    const d = new Date(ts);
    const pad = (n: number): string => String(n).padStart(2, '0');
    return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  build() {
    Column() {
      Blank().onClick(() => {
        if (!this.repoRefreshing) this.onClose();
      })

      Column({ space: 12 }) {
        Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

        Row({ space: 8 }) {
          Text('软件源配置')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Button(this.repoRefreshing && this.refreshingRepoId === '__all__' ? '更新中…' : '更新全部', { type: ButtonType.Normal })
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .height(30)
            .borderRadius(8)
            .padding({ left: 10, right: 10 })
            .backgroundColor($r('app.color.brand_soft'))
            .fontColor($r('app.color.brand'))
            .enabled(!this.repoRefreshing)
            .onClick(() => { this.onRefreshAllRepos(); })
          Button('导入 .json', { type: ButtonType.Normal })
            .fontSize(12)
            .height(30)
            .borderRadius(8)
            .padding({ left: 10, right: 10 })
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .enabled(!this.repoRefreshing)
            .onClick(() => { this.onImportLocalJson(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.repoSyncNotice.length > 0 || this.repoRefreshing) {
          Row({ space: 8 }) {
            if (this.repoRefreshing) {
              LoadingProgress().width(16).height(16).color($r('app.color.brand'))
            }
            Text(this.repoSyncNotice || '正在更新软件源…')
              .fontSize(12)
              .lineHeight(17)
              .fontColor(this.repoSyncFailed ? $r('app.color.warn') : $r('app.color.text_secondary'))
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .borderRadius(10)
          .backgroundColor(this.repoSyncFailed ? $r('app.color.warn_soft') : $r('app.color.brand_soft'))
        }

        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.repos, (r: RepoItem) => {
              Row({ space: 8 }) {
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Text(r.name)
                      .fontSize(13.5)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .flexShrink(1)
                    Text(r.builtin ? '官方源' : '自定义')
                      .fontSize(10.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(r.builtin ? $r('app.color.brand') : $r('app.color.text_secondary'))
                      .backgroundColor(r.builtin ? $r('app.color.brand_soft') : $r('app.color.bg_surface'))
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .borderRadius(6)
                  }.width('100%').alignItems(VerticalAlign.Center)
                  Text(`${r.appCount || 0} 个应用${this.formatSyncTime(r.lastSyncedAt) ? ` · 更新于 ${this.formatSyncTime(r.lastSyncedAt)}` : ''}`)
                    .fontSize(11.5)
                    .fontColor($r('app.color.text_secondary'))
                  Text(r.url)
                    .fontSize(11)
                    .fontColor($r('app.color.text_muted'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                Row({ space: 6 }) {
                  Button(this.repoRefreshing && this.refreshingRepoId === (r.id || r.url) ? '更新中' : '更新', { type: ButtonType.Normal })
                    .fontSize(11.5)
                    .fontWeight(FontWeight.Medium)
                    .height(34)
                    .borderRadius(8)
                    .padding({ left: 10, right: 10 })
                    .backgroundColor($r('app.color.brand_soft'))
                    .fontColor($r('app.color.brand'))
                    .enabled(!this.repoRefreshing)
                    .onClick(() => { this.onRefreshSingleRepo(r); })
                  if (!r.builtin) {
                    Button('移除', { type: ButtonType.Normal })
                      .fontSize(11.5)
                      .height(34)
                      .borderRadius(8)
                      .padding({ left: 10, right: 10 })
                      .backgroundColor($r('app.color.danger_soft'))
                      .fontColor($r('app.color.danger'))
                      .enabled(!this.repoRefreshing)
                      .onClick(() => { this.onRemoveRepo(r); })
                  }
                }
              }.width('100%').padding(12).backgroundColor($r('app.color.bg_page')).borderRadius(14).alignItems(VerticalAlign.Center)
            }, (r: RepoItem) => `${r.id || r.url}_${r.appCount || 0}_${r.lastSyncedAt || 0}`)

            Text('添加自定义源（更新失败时自动保留原有历史目录）')
              .fontSize(11.5)
              .fontColor($r('app.color.text_muted'))
              .width('100%')
              .padding({ top: 4 })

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
          Button('关闭', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(44)
            .borderRadius(10)
            .fontSize(14)
            .enabled(!this.repoRefreshing)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
          Button(this.repoRefreshing ? '拉取中…' : '添加并拉取', { type: ButtonType.Normal })
            .layoutWeight(1.5)
            .height(44)
            .borderRadius(10)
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

