import { LocalHapPicker } from './LocalHapPicker';
import { HapMetaResult } from '../native/CoreBridge';
import { DbLocalSignRecord } from '../storage/ArkDockDb';

@Component
export struct LocalSignTabView {
  @Prop localHapPath: string = '';
  onEditPath: (path: string) => void = () => {};
  @Link localCoexistBundle: string;
  @Prop lastInspectMeta: HapMetaResult | null = null;
  @Prop localSignHistory: Array<DbLocalSignRecord> = [];
  @Prop installedBundles: Array<string> = [];
  @Prop busyOnDeviceInstall: boolean = false;
  @Prop onDeviceStageText: string = '';
  @Prop keepOriginalBundleDefault: boolean = true;

  @State showPermDetails: boolean = false;
  @State historyFilter: string = 'all';
  @State confirmClearHistory: boolean = false;

  onPickLocalHap: () => void = () => {};
  onInspectLocalPath: () => void = () => {};
  onRewriteCoexist: () => void = () => {};
  onEnqueueLocal: () => void = () => {};
  onSignAndInstallLocal: () => void = () => {};
  onClearHistory: () => void = () => {};
  onLoadHistoryItem: (rec: DbLocalSignRecord) => void = () => {};
  onReinstallHistoryItem: (rec: DbLocalSignRecord) => void = () => {};
  onLaunchBundle: (bundleName: string) => void = () => {};
  onDeleteHistoryItem: (rec: DbLocalSignRecord) => void = () => {};

  private isInstalled(bundleName: string): boolean {
    return this.installedBundles.includes(bundleName);
  }

  private filteredHistory(): Array<DbLocalSignRecord> {
    return this.localSignHistory.filter((rec: DbLocalSignRecord) => {
      if (this.historyFilter === 'installed') {
        return this.isInstalled(rec.signedBundleName);
      }
      if (this.historyFilter === 'uninstalled') {
        return !this.isInstalled(rec.signedBundleName);
      }
      return true;
    });
  }

  private shortPermName(perm: string): string {
    return perm.replace(/^ohos\.permission\./, '');
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        // 1. 本地选包与解析主卡
        Column({ space: 12 }) {
          LocalHapPicker({
            path: this.localHapPath,
            busy: this.busyOnDeviceInstall,
            inspected: this.lastInspectMeta?.ok === true,
            onEdit: this.onEditPath,
            onPick: this.onPickLocalHap,
            onInspect: this.onInspectLocalPath
          })

          if (this.lastInspectMeta && this.lastInspectMeta.ok) {
            Divider().color($r('app.color.border_subtle'))

            Column({ space: 10 }) {
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(this.lastInspectMeta.bundleName)
                    .fontSize(15)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`v${this.lastInspectMeta.versionName} · .so ${this.lastInspectMeta.nativeLibCount} 个 · 权限 ${this.lastInspectMeta.requestPermissions.length} 项`)
                    .fontSize(12)
                    .fontColor($r('app.color.text_muted'))
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                Text(this.lastInspectMeta.aclRiskLevel === 'restricted'
                  ? `受限 ACL (${this.lastInspectMeta.restrictedPermissions.length})`
                  : this.lastInspectMeta.aclRiskLevel === 'auto_acl'
                    ? `自动 ACL (${this.lastInspectMeta.autoAclPermissions.length})`
                    : '权限安全')
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.lastInspectMeta.aclRiskLevel === 'restricted' ? $r('app.color.danger') : $r('app.color.success'))
              }.width('100%').alignItems(VerticalAlign.Center)

              if (this.lastInspectMeta.requestPermissions.length > 0) {
                Row() {
                  Text('查看声明权限')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                  Blank()
                  Text(this.showPermDetails ? '收起' : '展开')
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.brand'))
                    .onClick(() => { this.showPermDetails = !this.showPermDetails; })
                }.width('100%')

                if (this.showPermDetails) {
                  Column({ space: 6 }) {
                    if (this.lastInspectMeta.restrictedPermissions.length > 0) {
                      Text(`受限 ACL：${this.lastInspectMeta.restrictedPermissions.map((p: string) => this.shortPermName(p)).join('、')}`)
                        .fontSize(12)
                        .lineHeight(18)
                        .fontColor($r('app.color.danger'))
                        .width('100%')
                    }
                    if (this.lastInspectMeta.autoAclPermissions.length > 0) {
                      Text(`自动 ACL：${this.lastInspectMeta.autoAclPermissions.map((p: string) => this.shortPermName(p)).join('、')}`)
                        .fontSize(12)
                        .lineHeight(18)
                        .fontColor($r('app.color.brand'))
                        .width('100%')
                    }
                    Text(`全部：${this.lastInspectMeta.requestPermissions.map((p: string) => this.shortPermName(p)).join(' · ')}`)
                      .fontSize(12)
                      .lineHeight(18)
                      .fontColor($r('app.color.text_muted'))
                      .width('100%')
                  }
                  .width('100%')
                  .padding(10)
                  .borderRadius(10)
                  .backgroundColor($r('app.color.bg_surface'))
                }
              }

              // 包名策略分段开关
              Row({ space: 8 }) {
                Row({ space: 2 }) {
                  Text('保留原包名')
                    .fontSize(12)
                    .fontWeight(this.localCoexistBundle === this.lastInspectMeta.bundleName ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.localCoexistBundle === this.lastInspectMeta.bundleName ? $r('app.color.text_primary') : $r('app.color.text_muted'))
                    .backgroundColor(this.localCoexistBundle === this.lastInspectMeta.bundleName ? $r('app.color.bg_card') : Color.Transparent)
                    .textAlign(TextAlign.Center)
                    .height(28)
                    .layoutWeight(1)
                    .borderRadius(8)
                    .onClick(() => {
                      if (this.lastInspectMeta) {
                        this.localCoexistBundle = this.lastInspectMeta.bundleName;
                      }
                    })
                  Text('同长共存包名')
                    .fontSize(12)
                    .fontWeight(this.localCoexistBundle !== this.lastInspectMeta.bundleName ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.localCoexistBundle !== this.lastInspectMeta.bundleName ? $r('app.color.brand') : $r('app.color.text_muted'))
                    .backgroundColor(this.localCoexistBundle !== this.lastInspectMeta.bundleName ? $r('app.color.bg_card') : Color.Transparent)
                    .textAlign(TextAlign.Center)
                    .height(28)
                    .layoutWeight(1)
                    .borderRadius(8)
                    .onClick(() => {
                      if (this.lastInspectMeta) {
                        this.localCoexistBundle = this.lastInspectMeta.suggestedCoexistBundle;
                      }
                    })
                }
                .layoutWeight(1)
                .padding(3)
                .borderRadius(10)
                .backgroundColor($r('app.color.bg_surface'))

                Text(`${this.localCoexistBundle.length}/${this.lastInspectMeta.bundleName.length}`)
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.localCoexistBundle.length === this.lastInspectMeta.bundleName.length ? $r('app.color.success') : $r('app.color.warn'))
              }.width('100%').alignItems(VerticalAlign.Center)

              TextInput({ text: this.localCoexistBundle, placeholder: '目标包名' })
                .height(38)
                .fontSize(13)
                .borderRadius(10)
                .fontColor($r('app.color.text_primary'))
                .placeholderColor($r('app.color.text_muted'))
                .backgroundColor($r('app.color.bg_input'))
                .onChange((v: string) => { this.localCoexistBundle = v; })

              Button({ type: ButtonType.Capsule }) {
                Row({ space: 8 }) {
                  if (this.busyOnDeviceInstall) {
                    LoadingProgress()
                      .width(18)
                      .height(18)
                      .color('#FFFFFF')
                  }
                  Text(this.busyOnDeviceInstall ? (this.onDeviceStageText || '签名安装中…') : '立即签名并安装')
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(VerticalAlign.Center)
                .justifyContent(FlexAlign.Center)
                .padding({ left: 12, right: 12 })
              }
                .width('100%')
                .height(44)
                .enabled(!this.busyOnDeviceInstall)
                .backgroundColor($r('app.color.primary_fill'))
                .onClick(() => this.onSignAndInstallLocal())

              Button('加入续签队列', { type: ButtonType.Capsule })
                .width('100%')
                .height(38)
                .fontSize(13)
                .backgroundColor($r('app.color.brand_soft'))
                .fontColor($r('app.color.brand'))
                .onClick(() => this.onEnqueueLocal())
            }.width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(16)
        .borderRadius(18)
        .backgroundColor($r('app.color.bg_card'))

        // 2. 本地自签历史卡片
        if (this.localSignHistory.length > 0) {
          Column({ space: 10 }) {
            Row() {
              Text(`自签历史 (${this.localSignHistory.length})`)
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text(this.confirmClearHistory ? '再次点击确认清空' : '清空')
                .fontSize(12)
                .fontWeight(this.confirmClearHistory ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.confirmClearHistory ? $r('app.color.danger') : $r('app.color.text_muted'))
                .onClick(() => {
                  if (this.confirmClearHistory) {
                    this.confirmClearHistory = false;
                    this.onClearHistory();
                  } else {
                    this.confirmClearHistory = true;
                  }
                })
            }.width('100%')

            Row({ space: 2 }) {
              ForEach([
                { id: 'all', label: '全部' },
                { id: 'installed', label: '已装' },
                { id: 'uninstalled', label: '未装' }
              ], (f: Record<string, string>) => {
                Text(f['label'])
                  .fontSize(12)
                  .fontWeight(this.historyFilter === f['id'] ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.historyFilter === f['id'] ? $r('app.color.text_primary') : $r('app.color.text_muted'))
                  .backgroundColor(this.historyFilter === f['id'] ? $r('app.color.bg_card') : Color.Transparent)
                  .textAlign(TextAlign.Center)
                  .height(28)
                  .layoutWeight(1)
                  .borderRadius(8)
                  .onClick(() => { this.historyFilter = f['id']; })
              })
            }
            .width('100%')
            .padding(3)
            .borderRadius(10)
            .backgroundColor($r('app.color.bg_surface'))

            if (this.filteredHistory().length === 0) {
              Text($r('app.string.sign_no_match'))
                .fontColor($r('app.color.text_secondary')).fontSize(14)
            }
            ForEach(this.filteredHistory(), (rec: DbLocalSignRecord, idx: number) => {
              Column({ space: 8 }) {
                if (idx > 0) {
                  Divider().color($r('app.color.border_subtle'))
                }
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(`${rec.signedBundleName} · v${rec.version}`)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`原包 ${rec.originalBundleName} · ${rec.status}`)
                      .fontSize(12)
                      .fontColor($r('app.color.text_muted'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  if (this.isInstalled(rec.signedBundleName)) {
                    Text('已装')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.success'))
                  }
                }.width('100%')

                Row({ space: 8 }) {
                  if (this.isInstalled(rec.signedBundleName)) {
                    Button('打开', { type: ButtonType.Normal })
                      .fontSize(12)
                      .height(30)
                      .borderRadius(15)
                      .backgroundColor($r('app.color.success_soft'))
                      .fontColor($r('app.color.success'))
                      .onClick(() => this.onLaunchBundle(rec.signedBundleName))
                  }
                  Button('重装', { type: ButtonType.Normal })
                    .fontSize(12)
                    .height(30)
                    .borderRadius(15)
                    .enabled(!this.busyOnDeviceInstall)
                    .backgroundColor($r('app.color.brand_soft'))
                    .fontColor($r('app.color.brand'))
                    .onClick(() => this.onReinstallHistoryItem(rec))
                  Button('载入', { type: ButtonType.Normal })
                    .fontSize(12)
                    .height(30)
                    .borderRadius(15)
                    .backgroundColor($r('app.color.bg_surface'))
                    .fontColor($r('app.color.text_primary'))
                    .onClick(() => this.onLoadHistoryItem(rec))
                  Blank()
                  Text('删除')
                    .fontSize(12)
                    .fontColor($r('app.color.danger'))
                    .onClick(() => this.onDeleteHistoryItem(rec))
                }.width('100%').alignItems(VerticalAlign.Center)
              }
              .width('100%')
              .padding({ top: idx > 0 ? 8 : 2, bottom: 2 })
            }, (rec: DbLocalSignRecord) => `${rec.id}_${rec.signedAt}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(18)
          .backgroundColor($r('app.color.bg_card'))
        } else {
          Column({ space: 6 }) {
            Text($r('app.string.sign_history'))
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.text_primary'))
            Text($r('app.string.sign_history_hint'))
              .fontSize(14).lineHeight(21).fontColor($r('app.color.text_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .padding({ top: 10, left: 4, right: 4 })
        }
      }
      .width('100%')
      .padding({ bottom: 12 })
      .constraintSize({ maxWidth: 680 })
      .alignItems(HorizontalAlign.Start)
    }
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
    .width('100%')
    .layoutWeight(1)
  }
}
