export function tabGlyph(idx: number, active: boolean): Resource {
  if (idx === 0) {
    return active ? $r('sys.symbol.house_fill') : $r('sys.symbol.house');
  }
  if (idx === 1) {
    return active ? $r('sys.symbol.bag_fill') : $r('sys.symbol.bag');
  }
  if (idx === 2) {
    return $r('sys.symbol.square_and_pencil');
  }
  return active ? $r('sys.symbol.person_fill') : $r('sys.symbol.person');
}

function tabLabel(idx: number): Resource {
  if (idx === 0) return $r('app.string.nav_home');
  if (idx === 1) return $r('app.string.nav_store');
  if (idx === 2) return $r('app.string.nav_sign');
  return $r('app.string.nav_account');
}

export function tabTitle(tabIdx: number): Resource {
  if (tabIdx === 0) return $r('app.string.EntryAbility_label');
  if (tabIdx === 1) return $r('app.string.nav_store_title');
  if (tabIdx === 2) return $r('app.string.nav_sign_title');
  return $r('app.string.nav_account');
}

@Component
struct TabButton {
  @Prop idx: number;
  @Prop active: boolean;
  @Prop count: number = 0;
  @Prop rail: boolean = false;
  @Prop compact: boolean = false;
  onSelect: () => void = () => {};

  build() {
    Column() {
      Column({ space: 2 }) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Row() {
            SymbolGlyph(tabGlyph(this.idx, this.active))
              .fontSize(21)
              .fontColor([this.active ? $r('app.color.brand') : $r('app.color.text_secondary')])
          }
          .width(this.rail ? 48 : 34)
          .height(this.rail ? (this.compact ? 26 : 30) : 24)
          .justifyContent(FlexAlign.Center)
          .borderRadius(15)
          .backgroundColor(this.rail && this.active ? $r('app.color.brand_soft') : Color.Transparent)
          if (this.idx === 0 && this.count > 0) {
            Text(this.count > 99 ? '99+' : this.count.toLocaleString())
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
              .backgroundColor($r('app.color.danger'))
              .constraintSize({ minWidth: 16 })
              .height(16)
              .padding({ left: 4, right: 4 })
              .borderRadius(8)
              .textAlign(TextAlign.Center)
              .margin({ right: -7, top: -3 })
          }
        }
        Text(tabLabel(this.idx))
          .fontSize(11.5)
          .fontWeight(this.active ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.active ? $r('app.color.brand') : $r('app.color.text_secondary'))
      }
      .width(this.rail ? 70 : '94%')
      .height(this.rail ? (this.compact ? 47 : 60) : 52)
      .justifyContent(FlexAlign.Center)
      .borderRadius(this.rail ? 14 : 26)
      .backgroundColor(!this.rail && this.active ? $r('app.color.glass_active_bg') : Color.Transparent)
      .border(!this.rail && this.active
        ? { width: 1, radius: 26, color: $r('app.color.glass_active_border') }
        : { width: 0, radius: 26, color: Color.Transparent })
      .shadow(!this.rail && this.active
        ? { radius: 12, color: $r('app.color.glass_active_shadow'), offsetX: 0, offsetY: 2 }
        : { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 })
      .animation({ duration: 220, curve: Curve.FastOutSlowIn })
    }
    .width(this.rail ? 70 : '100%')
    .height(this.rail ? (this.compact ? 47 : 60) : 60)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityGroup(true)
    .accessibilityText(tabLabel(this.idx))
    .accessibilityDescription(this.active ? $r('app.string.ui_selected') : $r('app.string.ui_not_selected'))
    .onClick(() => { this.onSelect(); })
  }
}

@Component
export struct SideRailView {
  @Link currentTab: number;
  @Prop queueBadgeCount: number = 0;
  @Prop compact: boolean = false;
  @StorageProp('statusBarTop') statusBarTop: number = 0;
  @StorageProp('navBarBottom') navBarBottom: number = 0;

  build() {
    Column({ space: this.compact ? 3 : 6 }) {
      Image($r('app.media.icon'))
        .objectFit(ImageFit.Contain)
        .width(this.compact ? 30 : 40)
        .height(this.compact ? 30 : 40)
        .margin({ top: this.compact ? 6 : 16, bottom: this.compact ? 4 : 12 })
      ForEach([0, 1, 2, 3], (idx: number) => {
        TabButton({
          idx: idx, active: this.currentTab === idx, rail: true, compact: this.compact,
          count: this.queueBadgeCount,
          onSelect: () => { this.currentTab = idx; }
        })
      })
      Blank()
    }
    .width(78)
    .height('100%')
    .padding({ top: this.statusBarTop, bottom: Math.max(8, this.navBarBottom) })
    .backgroundColor($r('app.color.bg_card'))
    .border({ width: { right: 1 }, color: $r('app.color.border_subtle') })
    .alignItems(HorizontalAlign.Center)
  }
}

@Component
export struct WorkspaceTopBar {
  @Prop rail: boolean = false;
  @Prop currentTab: number = 0;
  onOpenXiaoyiHelp: () => void = () => {};

  build() {
    Row() {
      if (this.currentTab === 0 && !this.rail) {
        Image($r('app.media.icon')).objectFit(ImageFit.Contain).width(30).height(30).margin({ right: 10 })
      }
      Text(tabTitle(this.currentTab))
        .fontSize(22)
        .minFontSize(17).maxFontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Row() {
        Image($r('app.media.xiaoyi_logo'))
          .width(30)
          .height(30)
          .objectFit(ImageFit.Contain)
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .backgroundColor(Color.Transparent)
      .accessibilityGroup(true)
      .accessibilityText('小艺排错与帮助')
      .onClick(() => { this.onOpenXiaoyiHelp(); })
    }
    .width('100%')
    .height(56)
    .padding({ left: 18, right: 16 })
    .alignItems(VerticalAlign.Center)
  }
}

@Component
export struct BottomNavBar {
  @Link currentTab: number;
  @Prop queueBadgeCount: number = 0;
  @StorageProp('navBarBottom') navBarBottom: number = 0;

  build() {
    Row() {
      Row() {
        ForEach([0, 1, 2, 3], (idx: number) => {
          TabButton({
            idx: idx, active: this.currentTab === idx, count: this.queueBadgeCount,
            onSelect: () => { this.currentTab = idx; }
          }).layoutWeight(1)
        })
      }
      .width('92%')
      .constraintSize({ maxWidth: 420 })
      .height(66)
      .padding({ left: 7, right: 7 })
      .borderRadius(33)
      .clip(true)
      .backgroundEffect({
        radius: 36,
        saturation: 1.45,
        brightness: 1.03,
        color: $r('app.color.glass_dock_bg')
      })
      .linearGradient({
        angle: 180,
        colors: [
          [$r('app.color.glass_dock_sheen_top'), 0.0],
          [$r('app.color.glass_dock_sheen_mid'), 0.48],
          [$r('app.color.glass_dock_sheen_bottom'), 1.0]
        ]
      })
      .border({ width: 1, radius: 33, color: $r('app.color.glass_dock_border') })
      .shadow({ radius: 28, color: $r('app.color.glass_dock_shadow'), offsetX: 0, offsetY: 10 })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 4, bottom: Math.max(10, this.navBarBottom) })
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
