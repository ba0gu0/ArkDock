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
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        Row() {
          SymbolGlyph(tabGlyph(this.idx, this.active))
            .fontSize(21)
            .fontColor([this.active ? $r('app.color.brand') : $r('app.color.text_secondary')])
        }
        .width(48).height(this.compact ? 26 : 30)
        .justifyContent(FlexAlign.Center)
        .borderRadius(15)
        .backgroundColor(this.active ? $r('app.color.brand_soft') : Color.Transparent)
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
            .margin({ right: -5 })
        }
      }
      Text(tabLabel(this.idx))
        .fontSize(12)
        .fontWeight(this.active ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.active ? $r('app.color.brand') : $r('app.color.text_secondary'))
    }
    .width(this.rail ? 70 : '100%')
    .height(this.compact ? 47 : 60)
    .justifyContent(FlexAlign.Center)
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
  onOpenSettings: () => void = () => {};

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
      Column({ space: 3 }) {
        SymbolGlyph($r('sys.symbol.gearshape'))
          .fontSize(19)
          .fontColor([$r('app.color.text_muted')])
        Text($r('app.string.nav_settings'))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
      }
      .width(64)
      .height(48)
      .justifyContent(FlexAlign.Center)
      .borderRadius(12)
      .onClick(() => { this.onOpenSettings(); })
      Blank().height(this.compact ? 4 : 12)
    }
    .width(78)
    .height('100%')
    .backgroundColor($r('app.color.bg_card'))
    .border({ width: { right: 1 }, color: $r('app.color.border_subtle') })
    .alignItems(HorizontalAlign.Center)
  }
}

@Component
export struct WorkspaceTopBar {
  @Prop rail: boolean = false;
  @Prop currentTab: number = 0;
  @Prop repoRefreshing: boolean = false;
  @Prop repoCount: number = 0;
  onOpenLogModal: () => void = () => {};
  onCheckUpdates: () => void = () => {};
  onOpenRepoModal: () => void = () => {};
  onOpenSettings: () => void = () => {};

  build() {
    Row() {
      if (this.currentTab === 0 && !this.rail) {
        Image($r('app.media.icon')).objectFit(ImageFit.Contain).width(32).height(32).margin({ right: 10 })
      }
      Text(tabTitle(this.currentTab))
        .fontSize(23)
        .minFontSize(17).maxFontSize(23)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Row({ space: 8 }) {
        if (this.currentTab === 0) {
          Row() {
            SymbolGlyph($r('sys.symbol.doc_text'))
              .fontSize(17)
              .fontColor([$r('app.color.text_primary')])
          }
          .width(44)
          .height(44)
          .borderRadius(22)
          .accessibilityGroup(true)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.bg_card'))
          .border({ width: 1, color: $r('app.color.border_subtle') })
          .accessibilityText($r('app.string.nav_logs'))
          .onClick(() => { this.onOpenLogModal(); })
        }
        if (this.currentTab === 1) {
          Button($r('app.string.nav_sources', this.repoCount))
            .fontSize(13)
            .height(42)
            .padding({ left: 10, right: 10 })
            .backgroundColor(Color.Transparent)
            .fontColor($r('app.color.brand'))
            .enabled(!this.repoRefreshing)
            .onClick(() => { this.onOpenRepoModal(); })
          Button($r('app.string.store_check'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .height(42)
            .padding({ left: 14, right: 14 })
            .enabled(!this.repoRefreshing)
            .backgroundColor($r('app.color.primary_fill'))
            .fontColor(Color.White)
            .onClick(() => { this.onCheckUpdates(); })
        }
        if (this.currentTab === 3) {
          Row() {
            SymbolGlyph($r('sys.symbol.gearshape'))
              .fontSize(17)
              .fontColor([$r('app.color.text_primary')])
          }
          .width(44)
          .height(44)
          .borderRadius(22)
          .accessibilityGroup(true)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.bg_card'))
          .border({ width: 1, color: $r('app.color.border_subtle') })
          .accessibilityText($r('app.string.nav_settings'))
          .onClick(() => { this.onOpenSettings(); })
        }
      }
    }
    .width('100%')
    .height(68)
    .padding({ left: 18, right: 16 })
    .alignItems(VerticalAlign.Center)
  }
}

@Component
export struct BottomNavBar {
  @Link currentTab: number;
  @Prop queueBadgeCount: number = 0;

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
      .height(68)
      .padding({ left: 8, right: 8 })
      .borderRadius(34)
      .backgroundColor($r('app.color.bg_card'))
      .border({ width: 1, color: $r('app.color.border_subtle') })
      .shadow({ radius: 24, color: 'rgba(15, 23, 42, 0.12)', offsetX: 0, offsetY: 8 })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 7, bottom: 12 })
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
