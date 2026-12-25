import { storeDownloadUrl } from '../store/StoreDownload';
import { StoreApp } from '../model/UiModels';
import { GithubRepoMeta, openExternalWebUrl, resolveGithubRepo } from '../services/ReadmeService';
import { AppIconAvatar } from './AppIconAvatar';
import { ReadmeViewerModal } from './ReadmeViewerModal';

@Component
export struct StoreAppDetailModal {
  @Prop app: StoreApp;
  @Prop hdcdOnline: boolean = false;
  @Prop busyDownloadId: string = '';
  @Prop busyOnDeviceInstall: boolean = false;
  @StorageProp('sheetBottomInset') sheetBottomInset: number = 0;
  @State showReadme: boolean = false;
  @State zoomShotUrl: string = '';
  onDownloadAndInspect: (app: StoreApp) => void = () => {};
  onTriggerInstall: (app: StoreApp) => void = () => {};
  onOpenHdcdConfig: () => void = () => {};
  onClose: () => void = () => {};

  private isDownloadable(): boolean {
    return storeDownloadUrl(this.app).length > 0;
  }

  private repoMeta(): GithubRepoMeta | null {
    return resolveGithubRepo(this.app.downloadUrl || '');
  }

  private validScreenshots(): Array<string> {
    return (this.app.screenshots || []).filter((u: string) => /^https?:\/\//i.test(u.trim()));
  }

  build() {
    Stack() {
      Column() {
        Blank().onClick(() => { this.onClose(); })

        Column({ space: 12 }) {
          Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

          Row({ space: 12 }) {
            AppIconAvatar({
              appId: this.app.id,
              appName: this.app.name,
              iconUrl: this.app.iconUrl || '',
              boxSize: 52,
              radius: 14
            })

            Column({ space: 3 }) {
              Text(`${this.app.name} ${this.app.hasUpdate ? 'v' + this.app.checkedVersion : this.app.version}`)
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.app.category || '未分类')
                .fontSize(12)
                .fontColor($r('app.color.text_muted'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (this.repoMeta() !== null) {
                Text(`github.com/${this.repoMeta()!.slug} ↗`)
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.brand'))
                  .decoration({ type: TextDecorationType.Underline, color: $r('app.color.brand') })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 1 })
                  .onClick(() => {
                    const meta = this.repoMeta();
                    if (meta) {
                      void openExternalWebUrl(meta.url);
                    }
                  })
              }
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)

            Button('关闭', { type: ButtonType.Normal })
              .fontSize(12.5)
              .height(34)
              .borderRadius(10)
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
              if (this.isDownloadable() && !this.hdcdOnline) {
                Text('未连接本机无线调试：当前仅支持下载并解析安装包，连接无线调试后方可安装或更新。')
                  .fontSize(12.5)
                  .lineHeight(18)
                  .fontColor($r('app.color.warn'))
                  .backgroundColor($r('app.color.warn_soft'))
                  .padding(10)
                  .borderRadius(12)
                  .width('100%')
              }
              if (this.app.summary) {
                Text(this.app.summary).fontSize(14).lineHeight(21)
                  .fontColor($r('app.color.text_primary')).width('100%')
              }
              if (this.validScreenshots().length > 0) {
                Column({ space: 7 }) {
                  Text('界面预览（轻触放大）')
                    .fontSize(12.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                  Scroll() {
                    Row({ space: 8 }) {
                      ForEach(this.validScreenshots(), (shotUrl: string) => {
                        Image(shotUrl)
                          .height(148)
                          .constraintSize({ minWidth: 80, maxWidth: 220 })
                          .objectFit(ImageFit.Cover)
                          .borderRadius(12)
                          .backgroundColor($r('app.color.bg_page'))
                          .onClick(() => { this.zoomShotUrl = shotUrl; })
                      }, (shotUrl: string) => shotUrl)
                    }
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .width('100%')
                }.width('100%')
              }
              if (this.repoMeta() !== null) {
                Row({ space: 10 }) {
                  Row() {
                    SymbolGlyph($r('sys.symbol.doc_text'))
                      .fontSize(17)
                      .fontColor([$r('app.color.brand')])
                  }
                  .width(34)
                  .height(34)
                  .borderRadius(10)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor($r('app.color.brand_soft'))

                  Column({ space: 2 }) {
                    Text('查看项目 README 文档')
                      .fontSize(13.5)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.text_primary'))
                    Text('完整图文与代码高亮 · 打开后自动缓存到本地')
                      .fontSize(11.5)
                      .fontColor($r('app.color.text_muted'))
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                  SymbolGlyph($r('sys.symbol.chevron_right'))
                    .fontSize(13)
                    .fontColor([$r('app.color.text_muted')])
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .borderRadius(14)
                .backgroundColor($r('app.color.bg_page'))
                .alignItems(VerticalAlign.Center)
                .onClick(() => { this.showReadme = true; })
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
          .constraintSize({ maxHeight: '58%' })
          .scrollBar(BarState.Off)

          Row({ space: 10 }) {
            if (this.isDownloadable()) {
              Button(this.busyDownloadId === this.app.id ? '下载中…' : '下载并解析', { type: ButtonType.Normal })
                .layoutWeight(1)
                .height(44)
                .borderRadius(10)
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .enabled(this.busyDownloadId.length === 0 && !this.busyOnDeviceInstall)
                .backgroundColor($r('app.color.bg_surface'))
                .fontColor($r('app.color.text_primary'))
                .onClick(() => { this.onDownloadAndInspect(this.app); })
            }
            Button(!this.isDownloadable()
              ? ((this.app.downloadUrl || '').startsWith('file://') ? '仅支持电脑端本地安装' : '示例模板 · 暂未配置源')
              : (!this.hdcdOnline
                ? '连接无线调试后安装'
                : (this.busyDownloadId === this.app.id ? '下载中…' : (this.app.hasUpdate ? '立即更新' : ((this.app.installedVersion && this.app.installedVersion.length > 0) ? '重新签名并安装' : '下载并安装')))), { type: ButtonType.Normal })
              .layoutWeight(1.2)
              .height(44)
              .borderRadius(10)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .enabled(this.isDownloadable() && this.busyDownloadId.length === 0 && !this.busyOnDeviceInstall)
              .backgroundColor(!this.isDownloadable()
                ? $r('app.color.bg_surface')
                : (this.hdcdOnline ? $r('app.color.brand') : $r('app.color.warn_soft')))
              .fontColor(!this.isDownloadable()
                ? $r('app.color.text_muted')
                : (this.hdcdOnline ? '#FFFFFF' : $r('app.color.warn')))
              .onClick(() => {
                if (!this.hdcdOnline) {
                  this.onOpenHdcdConfig();
                } else {
                  this.onTriggerInstall(this.app);
                }
              })
          }.width('100%').margin({ top: 4 })
        }
        .width('100%')
        .constraintSize({ maxWidth: 600 })
        .padding({ left: 18, right: 18, top: 10, bottom: Math.max(22, this.sheetBottomInset + 10) })
        .borderRadius({ topLeft: 28, topRight: 28 })
        .backgroundColor($r('app.color.bg_card'))
        .onClick(() => {})
      }
      .width('100%').height('100%').alignItems(HorizontalAlign.Center).backgroundColor('rgba(15, 23, 42, 0.45)')

      if (this.zoomShotUrl.length > 0) {
        Column({ space: 14 }) {
          Image(this.zoomShotUrl)
            .width('100%')
            .layoutWeight(1)
            .objectFit(ImageFit.Contain)
            .borderRadius(12)
          Text('轻触任意区域关闭预览')
            .fontSize(12)
            .fontColor('#D0D7E2')
        }
        .width('100%')
        .height('100%')
        .padding({ left: 16, right: 16, top: 48, bottom: Math.max(28, this.sheetBottomInset + 16) })
        .backgroundColor('rgba(9, 13, 20, 0.90)')
        .onClick(() => { this.zoomShotUrl = ''; })
      }

      if (this.showReadme && this.repoMeta() !== null) {
        ReadmeViewerModal({
          appId: this.app.id,
          appName: this.app.name,
          iconUrl: this.app.iconUrl || '',
          repoMeta: this.repoMeta()!,
          onClose: () => { this.showReadme = false; }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
