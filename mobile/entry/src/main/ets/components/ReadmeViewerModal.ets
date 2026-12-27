import { componentUtils } from '@kit.ArkUI';
import { Markdown, MarkdownController, MdCallback } from '@luvi/lv-markdown-in';
import {
  copyTextToClipboard,
  fetchRepoReadme,
  GithubRepoMeta,
  openExternalWebUrl,
  resolveRawAssetUrl,
  resolveRepoLinkUrl
} from '../services/ReadmeService';
import { AppIconAvatar } from './AppIconAvatar';

@Component
export struct ReadmeViewerModal {
  @Prop appId: string = '';
  @Prop appName: string = '';
  @Prop iconUrl: string = '';
  @Prop repoMeta: GithubRepoMeta;
  onClose: () => void = () => {};

  @StorageProp('sheetBottomInset') sheetBottomInset: number = 0;
  @StorageProp('isDarkMode') @Watch('onDarkModeChange') isDarkMode: boolean = false;
  @State loading: boolean = true;
  @State filename: string = 'README.md';
  @State fromCache: boolean = false;
  @State errorText: string = '';
  @State rawMarkdown: string = '';
  @State previewImageUrl: string = '';
  @State copyNotice: string = '';

  private mdController: MarkdownController = new MarkdownController();
  private scroller: Scroller = new Scroller();
  private noticeTimer: number = -1;

  private readonly mdCallback: MdCallback = {
    complete: () => {},
    fail: (code: number, message: string) => {
      if (!this.errorText) {
        this.errorText = `Markdown 渲染异常（${code}）：${message}`;
      }
    }
  };

  aboutToAppear(): void {
    this.configureController();
    void this.loadReadme(false);
  }

  aboutToDisappear(): void {
    if (this.noticeTimer >= 0) {
      clearTimeout(this.noticeTimer);
      this.noticeTimer = -1;
    }
    this.mdController.clearTextSelection();
  }

  private onDarkModeChange(): void {
    const theme = this.isDarkMode ? 'dark' : 'light';
    this.mdController
      .setCodeBlockTheme(theme)
      .setMermaidTheme(theme);
  }

  private flashNotice(msg: string): void {
    this.copyNotice = msg;
    if (this.noticeTimer >= 0) {
      clearTimeout(this.noticeTimer);
    }
    this.noticeTimer = setTimeout(() => {
      this.copyNotice = '';
      this.noticeTimer = -1;
    }, 1800);
  }

  private configureController(): void {
    const theme = this.isDarkMode ? 'dark' : 'light';
    this.mdController
      .setTitleColor($r('app.color.text_primary'))
      .setTitleSize([20, 17, 15, 14, 13.5, 13])
      .setTextColor($r('app.color.text_secondary'))
      .setTextSize(14)
      .setTextLineHeight(22)
      .setInlineCodeColor($r('app.color.brand'))
      .setInlineCodeBackgroundColor($r('app.color.brand_soft'))
      .setInlineCodeBackgroundRadius(5)
      .setQuoteTextColor($r('app.color.text_secondary'))
      .setQuoteBorderColor($r('app.color.brand'))
      .setQuoteBorderWidth(3)
      .setQuoteBackgroundColor($r('app.color.bg_page'))
      .setQuoteBorderRadius(8)
      .setCodeBlockTheme(theme)
      .setCodeBlockBorderRadius(10)
      .setCodeBlockAutoCollapseEnable(false)
      .setCodeCopyListener((code: string) => {
        if (copyTextToClipboard(code)) {
          this.flashNotice('已复制代码块');
        }
      })
      .setImageMaxWidth('100%')
      .setImageBorderRadius(10)
      .setImageLoadProxy((src: string) => {
        const resolved = resolveRawAssetUrl(src, this.repoMeta.rawBase);
        return resolved || src;
      })
      .setImageClickListener((src: string) => {
        const resolved = resolveRawAssetUrl(src, this.repoMeta.rawBase);
        if (resolved.length > 0) {
          this.previewImageUrl = resolved;
          return true;
        }
        return false;
      })
      .setHyperlinkTextColor($r('app.color.brand'))
      .setHyperlinkUnderlineState(false)
      .setHyperlinkClickListener((_title: string, src: string, anchorInfo?: componentUtils.ComponentInfo) => {
        if (anchorInfo) {
          const offsetY = Math.max(0, this.getUIContext().px2vp(anchorInfo.screenOffset.y) - 120);
          this.scroller.scrollTo({ xOffset: 0, yOffset: offsetY, animation: { duration: 220 } });
          return true;
        }
        const resolved = resolveRepoLinkUrl(src, this.repoMeta.url);
        if (resolved.length > 0) {
          void openExternalWebUrl(resolved);
          return true;
        }
        return false;
      })
      .setTableBackgroundColor($r('app.color.bg_card'))
      .setTableTitleBackgroundColor($r('app.color.bg_surface'))
      .setTableTitleTextColor($r('app.color.text_primary'))
      .setTableInterleaveBackgroundColor($r('app.color.bg_page'))
      .setTableOuterBorderColor($r('app.color.border_subtle'))
      .setTableInnerBorderColor($r('app.color.border_subtle'))
      .setTableBorderRadius(10)
      .setTableCopyClickListener((rawTableMd: string) => {
        if (copyTextToClipboard(rawTableMd)) {
          this.flashNotice('已复制表格');
        }
      })
      .setTableDownloadClickListener(undefined)
      .setTableExpandClickListener(undefined)
      .setUlPointColor($r('app.color.brand'))
      .setTodoSelectedColor($r('app.color.brand'))
      .setFootnoteTextColor($r('app.color.text_muted'))
      .setLineColor($r('app.color.border_subtle'))
      .setMermaidEnable(true)
      .setMermaidTheme(theme)
      .setMermaidSecurityLevel('strict')
      .setSetextHeadingEnable(true)
      .setThreadRenderEnable(true)
      .setTextSelectionEnable(true)
      .setTextSelectionCopyListener((selected: string) => {
        if (copyTextToClipboard(selected)) {
          this.flashNotice('已复制选中内容');
        }
      });

    this.mdController.setTableNormalTextColor($r('app.color.text_secondary'));
    this.mdController.setTableInterleaveTextColor($r('app.color.text_secondary'));
    this.mdController.setBlockSpacing(10);
  }

  private async loadReadme(force: boolean): Promise<void> {
    this.loading = true;
    this.errorText = '';
    const res = await fetchRepoReadme(this.repoMeta, force);
    this.loading = false;
    if (res.ok) {
      this.filename = res.filename || 'README.md';
      this.fromCache = res.fromCache;
      this.rawMarkdown = res.rawContent;
      if (force) {
        this.flashNotice('已刷新并更新本地缓存');
      }
    } else if (!this.rawMarkdown) {
      this.errorText = res.error;
    } else {
      this.flashNotice('刷新失败，已保留本地缓存');
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        Blank().onClick(() => { this.onClose(); })

        Column({ space: 10 }) {
          Row().width(38).height(4).borderRadius(2).backgroundColor($r('app.color.bg_surface'))

          Row({ space: 10 }) {
            AppIconAvatar({
              appId: this.appId || this.repoMeta.slug,
              appName: this.appName || this.repoMeta.slug,
              iconUrl: this.iconUrl,
              boxSize: 40,
              radius: 11
            })
            Column({ space: 3 }) {
              Row({ space: 6 }) {
                Text(this.appName || this.repoMeta.slug)
                  .fontSize(16.5)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .flexShrink(1)
                Text(this.filename)
                  .fontSize(10.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_muted'))
                  .backgroundColor($r('app.color.bg_surface'))
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(6)
                if (!this.loading && this.rawMarkdown.length > 0) {
                  Text(this.fromCache ? '本地缓存' : '已缓存')
                    .fontSize(10.5)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.success'))
                    .backgroundColor($r('app.color.success_soft'))
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(6)
                }
              }.alignItems(VerticalAlign.Center)

              Text(`github.com/${this.repoMeta.slug} ↗`)
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.brand'))
                .decoration({ type: TextDecorationType.Underline, color: $r('app.color.brand') })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .onClick(() => { void openExternalWebUrl(this.repoMeta.url); })
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)

            Button('刷新', { type: ButtonType.Normal })
              .fontSize(12)
              .height(34)
              .borderRadius(10)
              .padding({ left: 10, right: 10 })
              .backgroundColor($r('app.color.brand_soft'))
              .fontColor($r('app.color.brand'))
              .enabled(!this.loading)
              .onClick(() => { void this.loadReadme(true); })

            Button('关闭', { type: ButtonType.Normal })
              .fontSize(12)
              .height(34)
              .borderRadius(10)
              .padding({ left: 10, right: 10 })
              .backgroundColor($r('app.color.bg_surface'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => { this.onClose(); })
          }.width('100%').alignItems(VerticalAlign.Center)

          Divider().color($r('app.color.border_subtle'))

          if (this.loading) {
            Column({ space: 10 }) {
              LoadingProgress().width(32).height(32).color($r('app.color.brand'))
              Text(`正在拉取 ${this.repoMeta.slug} 的 README…`)
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          } else if (this.errorText.length > 0 || this.rawMarkdown.length === 0) {
            Column({ space: 12 }) {
              Text(this.errorText || '该项目 README 文档为空')
                .fontSize(13.5)
                .lineHeight(20)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
              Row({ space: 10 }) {
                Button('重试加载', { type: ButtonType.Normal })
                  .height(38)
                  .borderRadius(10)
                  .fontSize(13)
                  .backgroundColor($r('app.color.brand_soft'))
                  .fontColor($r('app.color.brand'))
                  .onClick(() => { void this.loadReadme(true); })
                Button('在浏览器打开 GitHub', { type: ButtonType.Normal })
                  .height(38)
                  .borderRadius(10)
                  .fontSize(13)
                  .backgroundColor($r('app.color.primary_fill'))
                  .fontColor('#FFFFFF')
                  .onClick(() => { void openExternalWebUrl(this.repoMeta.url); })
              }
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          } else {
            Scroll(this.scroller) {
              Column() {
                Markdown({
                  controller: this.mdController,
                  text: this.rawMarkdown,
                  mode: 'text',
                  callback: this.mdCallback
                })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ top: 4, bottom: 24 })
            }
            .width('100%')
            .layoutWeight(1)
            .align(Alignment.TopStart)
            .scrollBar(BarState.Auto)
          }
        }
        .width('100%')
        .height('90%')
        .constraintSize({ maxWidth: 640 })
        .padding({ left: 18, right: 18, top: 10, bottom: Math.max(18, this.sheetBottomInset + 8) })
        .borderRadius({ topLeft: 28, topRight: 28 })
        .backgroundColor($r('app.color.bg_card'))
        .onClick(() => {})
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Center)
      .backgroundColor('rgba(15, 23, 42, 0.50)')

      if (this.copyNotice.length > 0) {
        Text(this.copyNotice)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.toast_text'))
          .backgroundColor($r('app.color.toast_bg'))
          .border({ width: 1, radius: 10, color: $r('app.color.toast_border') })
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .borderRadius(10)
          .margin({ bottom: Math.max(32, this.sheetBottomInset + 20) })
          .shadow({ radius: 14, color: 'rgba(15, 23, 42, 0.16)', offsetX: 0, offsetY: 4 })
      }

      if (this.previewImageUrl.length > 0) {
        Column({ space: 14 }) {
          Image(this.previewImageUrl)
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
        .onClick(() => { this.previewImageUrl = ''; })
      }
    }
    .width('100%')
    .height('100%')
  }
}
