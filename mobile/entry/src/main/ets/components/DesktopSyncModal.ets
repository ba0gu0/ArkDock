import { DesktopPeerInfo } from '../sync/SyncClient';

@Component
export struct DesktopSyncModal {
  @Prop hdcdOnline: boolean = false;
  @Prop hdcdPort: string = '41823';
  @Prop lanPort: number = 18997;
  @Prop lastSyncSummary: string = '';
  @Prop discoveredDesktops: Array<DesktopPeerInfo> = [];
  @Prop busyConnectLan: boolean = false;
  @Prop lanPaired: boolean = false;
  @Prop selfVersionName: string = '2.0.0';
  @Prop pcOnline: boolean = false;
  @Prop pcActiveLabel: string = '';
  @Prop pcTransport: string = '';
  @Prop pcConnectState: string = 'idle';
  @Prop pcConnectProgress: number = 0;
  @Prop pcConnectStage: string = '';
  @Prop pcConnectDetail: string = '';

  onRefreshMdns: () => void = () => {};
  onScanQrPair: () => void = () => {};
  onRegisterDesktopPeer: (peer: DesktopPeerInfo) => void = () => {};
  onResetLanPairKey: () => void = () => {};
  onClose: () => void = () => {};

  build() {
    Column() {
      Blank().onClick(() => {
        if (!this.busyConnectLan) {
          this.onClose();
        }
      })

      Column({ space: 12 }) {
        Row()
          .width(38)
          .height(4)
          .borderRadius(2)
          .backgroundColor($r('app.color.bg_surface'))

        Row({ space: 8 }) {
          Text('电脑端连接与同步')
            .fontSize(17.5)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Row({ space: 5 }) {
            Row()
              .width(6)
              .height(6)
              .borderRadius(3)
              .backgroundColor(this.pcOnline ? $r('app.color.success') : $r('app.color.text_muted'))
            Text(this.pcOnline ? '已连接' : '未连接')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.pcOnline ? $r('app.color.success') : $r('app.color.text_muted'))
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(999)
          .backgroundColor(this.pcOnline ? $r('app.color.success_soft') : $r('app.color.bg_surface'))

          Blank()

          Button('关闭', { type: ButtonType.Normal })
            .fontSize(12)
            .height(28)
            .borderRadius(8)
            .enabled(!this.busyConnectLan)
            .backgroundColor($r('app.color.bg_surface'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => { this.onClose(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.pcOnline && this.pcActiveLabel.length > 0) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.matebook_and_phone_fill'))
              .fontSize(13)
              .fontColor([$r('app.color.success')])
            Text(`当前在线：${this.pcTransport === 'usb_rport' ? this.pcActiveLabel : `局域网 · ${this.pcActiveLabel}`}`)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.success'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .borderRadius(12)
          .backgroundColor($r('app.color.success_soft'))
        }

        Scroll() {
          Column({ space: 12 }) {
            // 0. 扫码/建连实时动画状态卡片
            if (this.pcConnectState === 'connecting') {
              Column({ space: 10 }) {
                Row({ space: 12 }) {
                  LoadingProgress()
                    .width(32)
                    .height(32)
                    .color($r('app.color.brand'))
                  Column({ space: 2 }) {
                    Text(this.pcConnectStage || '正在连接电脑端…')
                      .fontSize(14.5)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.text_primary'))
                    Text(this.pcConnectDetail || '正在探测局域网地址并验证安全令牌')
                      .fontSize(11.5)
                      .fontColor($r('app.color.text_secondary'))
                      .maxLines(2)
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Text(`${Math.round(this.pcConnectProgress)}%`)
                    .fontSize(12)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.brand'))
                }.width('100%').alignItems(VerticalAlign.Center)

                Progress({ value: this.pcConnectProgress, total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .height(6)
                  .color($r('app.color.brand'))
                  .backgroundColor($r('app.color.bg_card'))
              }
              .width('100%')
              .padding(14)
              .borderRadius(18)
              .backgroundColor($r('app.color.brand_soft'))
            } else if (this.pcConnectState === 'success') {
              Row({ space: 10 }) {
                Text('✓')
                  .width(30)
                  .height(30)
                  .borderRadius(15)
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .textAlign(TextAlign.Center)
                  .fontColor('#FFFFFF')
                  .backgroundColor($r('app.color.success'))
                Column({ space: 2 }) {
                  Text(this.pcConnectStage || '已成功连接电脑端')
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.success'))
                  Text(this.pcConnectDetail)
                    .fontSize(11.5)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(2)
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              }
              .width('100%')
              .padding(14)
              .borderRadius(18)
              .backgroundColor($r('app.color.success_soft'))
              .alignItems(VerticalAlign.Center)
            } else if (this.pcConnectState === 'error') {
              Row({ space: 10 }) {
                Text('!')
                  .width(26)
                  .height(26)
                  .borderRadius(13)
                  .fontSize(13.5)
                  .fontWeight(FontWeight.Bold)
                  .textAlign(TextAlign.Center)
                  .fontColor('#FFFFFF')
                  .backgroundColor($r('app.color.danger'))
                Column({ space: 2 }) {
                  Text(this.pcConnectStage || '连接电脑端未成功')
                    .fontSize(13.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.danger'))
                  Text(this.pcConnectDetail)
                    .fontSize(11.5)
                    .lineHeight(17)
                    .fontColor($r('app.color.text_secondary'))
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              }
              .width('100%')
              .padding(13)
              .borderRadius(16)
              .backgroundColor($r('app.color.danger_soft'))
              .alignItems(VerticalAlign.Top)
            }

            // 1. 扫码安全连接电脑（一次性安全令牌）
            Column({ space: 10 }) {
              Row({ space: 10 }) {
                Row() {
                  SymbolGlyph($r('sys.symbol.qrcode'))
                    .fontSize(20)
                    .fontColor([$r('app.color.brand')])
                }
                .width(40)
                .height(40)
                .borderRadius(12)
                .justifyContent(FlexAlign.Center)
                .backgroundColor($r('app.color.bg_card'))

                Column({ space: 2 }) {
                  Text('扫码安全连接电脑（一次性令牌）')
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary'))
                  Text(`扫描电脑端「扫码连接」二维码，自动校验令牌并上报 v${this.selfVersionName}`)
                    .fontSize(11.5)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(2)
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              }.width('100%').alignItems(VerticalAlign.Center)

              Button(this.busyConnectLan ? '正在连接电脑端…' : '打开相机扫码连接', { type: ButtonType.Normal })
                .width('100%')
                .height(40)
                .borderRadius(10)
                .fontSize(13.5)
                .fontWeight(FontWeight.Bold)
                .enabled(!this.busyConnectLan)
                .backgroundColor($r('app.color.brand'))
                .fontColor('#FFFFFF')
                .onClick(() => { this.onScanQrPair(); })
            }
            .width('100%')
            .padding(14)
            .borderRadius(18)
            .backgroundColor($r('app.color.brand_soft'))

            // 2. 在线电脑端列表（实时心跳检测）
            Column({ space: 8 }) {
              Row({ space: 8 }) {
                Text(`在线电脑端 (${this.discoveredDesktops.length})`)
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                Button('刷新探测', { type: ButtonType.Normal })
                  .fontSize(11.5)
                  .height(26)
                  .borderRadius(8)
                  .enabled(!this.busyConnectLan)
                  .backgroundColor($r('app.color.bg_surface'))
                  .fontColor($r('app.color.text_primary'))
                  .onClick(() => { this.onRefreshMdns(); })
              }.width('100%').alignItems(VerticalAlign.Center)

              if (this.discoveredDesktops.length === 0) {
                Text('当前未探测到在线电脑端。请确认电脑端 ArkDock 已启动并与手机在同一 Wi-Fi，或直接点击上方「打开相机扫码连接」。')
                  .fontSize(11.5)
                  .lineHeight(17)
                  .fontColor($r('app.color.text_muted'))
                  .width('100%')
                  .padding(12)
                  .borderRadius(14)
                  .backgroundColor($r('app.color.bg_page'))
              } else {
                ForEach(this.discoveredDesktops, (peer: DesktopPeerInfo) => {
                  Row({ space: 10 }) {
                    Row()
                      .width(8)
                      .height(8)
                      .borderRadius(4)
                      .backgroundColor($r('app.color.success'))

                    Column({ space: 2 }) {
                      Text(`${peer.lanIp === '127.0.0.1' ? '调试转发通道' : 'ArkDock 电脑端'} · ${peer.lanIp}:${peer.lanPort}`)
                        .fontSize(12.5)
                        .fontWeight(FontWeight.Bold)
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(this.lanPaired ? '实时在线 · lanPairKey 已绑定' : '实时在线 · 点击上报后可在电脑端配对同步')
                        .fontSize(11)
                        .fontColor($r('app.color.text_muted'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                    Button(this.busyConnectLan ? '连接中…' : '立即上报', { type: ButtonType.Normal })
                      .fontSize(12)
                      .height(30)
                      .borderRadius(8)
                      .enabled(!this.busyConnectLan)
                      .backgroundColor($r('app.color.brand_soft'))
                      .fontColor($r('app.color.brand'))
                      .onClick(() => { this.onRegisterDesktopPeer(peer); })
                  }
                  .width('100%')
                  .padding(12)
                  .borderRadius(14)
                  .backgroundColor($r('app.color.bg_page'))
                  .alignItems(VerticalAlign.Center)
                }, (peer: DesktopPeerInfo) => `${peer.lanIp}:${peer.lanPort}`)
              }
            }.width('100%')

            Divider().color($r('app.color.border_subtle'))

            // 3. 本机版本与配对状态底栏
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(`本机版本 v${this.selfVersionName} · 监听端口 :${this.lanPort}`)
                  .fontSize(11.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                Text(this.lanPaired
                  ? 'lanPairKey 已绑定 · 日常同步不含账号与证书'
                  : '未绑定 lanPairKey · 首次同步将自动协商配对')
                  .fontSize(11)
                  .fontColor($r('app.color.text_muted'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)

              if (this.lanPaired) {
                Button('重置配对', { type: ButtonType.Normal })
                  .fontSize(11.5)
                  .height(28)
                  .borderRadius(8)
                  .backgroundColor($r('app.color.danger_soft'))
                  .fontColor($r('app.color.danger'))
                  .onClick(() => { this.onResetLanPairKey(); })
              }
            }.width('100%').alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .padding({ bottom: 8 })
        }
        .constraintSize({ maxHeight: '78%' })
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 18, right: 18, top: 10, bottom: 24 })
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
