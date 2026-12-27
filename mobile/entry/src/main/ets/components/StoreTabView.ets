import { storeDownloadUrl } from '../store/StoreDownload';
import { StoreApp } from '../model/UiModels';
import { AppIconAvatar } from './AppIconAvatar';
import { StoreAppDataSource } from './StoreAppDataSource';

@Component
struct CategoryPill {
  @Prop label: ResourceStr = '';
  @Prop selected: boolean = false;
  onSelect: () => void = () => {};

  build() {
    Button(this.label, { type: ButtonType.Normal })
      .height(32)
      .borderRadius(8)
      .padding({ left: 12, right: 12 })
      .fontSize(12.5)
      .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.selected ? $r('app.color.brand') : $r('app.color.text_secondary'))
      .backgroundColor(this.selected ? $r('app.color.brand_soft') : $r('app.color.bg_card'))
      .border({ width: 1, radius: 8, color: this.selected ? $r('app.color.brand') : Color.Transparent })
      .accessibilityDescription(this.selected ? $r('app.string.ui_selected') : $r('app.string.ui_not_selected'))
      .onClick(() => { this.onSelect(); })
  }
}

@Component
export struct StoreTabView {
  @Link @Watch('rebuildFilteredData') storeSearch: string;
  @Link @Watch('rebuildFilteredData') categoryFilter: string;
  @Link @Watch('rebuildFilteredData') statusFilter: string;

  @Prop @Watch('reconcileFilters') apps: Array<StoreApp> = [];
  @Prop @Watch('reconcileFilters') hdcdOnline: boolean = false;
  @Prop wideLayout: boolean = false;
  @Prop compactLayout: boolean = false;
  @Prop busyDownloadId: string = '';
  @Prop busyInstallAppId: string = '';
  @Prop busyOnDeviceInstall: boolean = false;
  @State private twoColumns: boolean = false;
  @State private filteredCount: number = 0;
  @State private cachedCategories: Array<string> = [];
  @Prop notice: string = '';
  @Prop busy: boolean = false;
  @StorageProp('navBarBottom') navBarBottom: number = 0;

  private readonly dataSource: StoreAppDataSource = new StoreAppDataSource();

  onCheckUpdates: () => void = () => {};
  onSelectApp: (app: StoreApp) => void = () => {};
  onTriggerInstall: (app: StoreApp) => void = () => {};
  onLaunchApp: (bundleName: string) => void = () => {};
  onOpenRepoModal: () => void = () => {};

  aboutToAppear(): void {
    this.reconcileFilters();
  }

  private computeCategories(): Array<string> {
    const seen = new Set<string>();
    const list: Array<string> = [];
    for (let i = 0; i < this.apps.length; i++) {
      const cat = (this.apps[i].category || '未分类').trim() || '未分类';
      if (!seen.has(cat)) {
        seen.add(cat);
        list.push(cat);
      }
    }
    return list;
  }

  private rebuildFilteredData(): void {
    const kw = this.storeSearch.trim().toLowerCase();
    const filtered = this.apps.filter((a: StoreApp) => {
      const appCat = (a.category || '未分类').trim() || '未分类';
      const okCategory = this.categoryFilter === 'all' || appCat === this.categoryFilter;
      const okStatus = this.statusFilter === 'all'
        ? true
        : this.statusFilter === 'installed'
          ? Boolean(a.installedVersion && a.installedVersion.length > 0)
          : Boolean(a.hasUpdate);
      const okKw = kw.length === 0 ||
        a.name.toLowerCase().includes(kw) ||
        a.bundleName.toLowerCase().includes(kw) ||
        a.summary.toLowerCase().includes(kw) ||
        appCat.toLowerCase().includes(kw);
      return okCategory && okStatus && okKw;
    }).sort((a: StoreApp, b: StoreApp) => Number(Boolean(b.hasUpdate)) - Number(Boolean(a.hasUpdate)));
    this.filteredCount = filtered.length;
    this.dataSource.update(filtered);
  }

  private isMobileDownloadable(app: StoreApp): boolean {
    return storeDownloadUrl(app).length > 0;
  }

  private primaryLabel(app: StoreApp): Resource {
    if (this.busyDownloadId === app.id) return $r('app.string.store_busy');
    if (this.busyInstallAppId === app.id) return $r('app.string.store_signing');
    if (!this.hdcdOnline) return $r('app.string.store_details');
    if (app.hasUpdate) return $r('app.string.store_update');
    if (app.installedVersion) return $r('app.string.store_open');
    return this.isMobileDownloadable(app) ? $r('app.string.store_install') : $r('app.string.store_details');
  }

  private countInstalled(): number {
    return this.apps.filter((a: StoreApp) => Boolean(a.installedVersion)).length;
  }

  private countUpdates(): number {
    return this.apps.filter((a: StoreApp) => Boolean(a.hasUpdate)).length;
  }

  private reconcileFilters(): void {
    const cats = this.computeCategories();
    this.cachedCategories = cats;
    if (this.statusFilter === 'updatable' && (!this.hdcdOnline || !this.countUpdates())) {
      this.statusFilter = 'all';
    }
    if (this.categoryFilter !== 'all' && !cats.includes(this.categoryFilter)) {
      this.categoryFilter = 'all';
    }
    this.rebuildFilteredData();
  }

  private selectPrimary(app: StoreApp): void {
    if (!this.hdcdOnline) {
      this.onSelectApp(app);
    } else if (app.installedVersion && !app.hasUpdate) {
      this.onLaunchApp(app.bundleName);
    } else if (app.hasUpdate || !this.isMobileDownloadable(app)) {
      this.onSelectApp(app);
    } else {
      this.onTriggerInstall(app);
    }
  }

  private appInfo(app: StoreApp): string {
    const parts: Array<string> = [];
    if (app.installedVersion) {
      parts.push(`已装 ${app.installedVersion.replace(/^[vV]/, '')}`);
      if (app.hasUpdate) parts.push(this.hdcdOnline ? `→ ${app.checkedVersion}` : `新版 ${app.checkedVersion}`);
      else if (app.checkNote) parts.push(app.checkNote);
      else if (app.category) parts.push(app.category);
    } else {
      if (app.version && app.version !== 'latest') parts.push(app.version);
      if (app.sizeLabel && app.sizeLabel !== '--') parts.push(app.sizeLabel);
      if (!this.isMobileDownloadable(app)) parts.push(app.downloadUrl?.startsWith('file:') ? '仅电脑端' : '待配源');
      else if (app.category) parts.push(app.category);
    }
    if (app.compat !== 'full') parts.push(app.compat === 'trimmed' ? '已裁剪 ACL' : '手工 ACL');
    return parts.join(app.hasUpdate ? ' ' : ' · ');
  }

  @Builder
  AppRow(app: StoreApp) {
    Row({ space: 8 }) {
      Row({ space: 11 }) {
        AppIconAvatar({
          appId: app.id,
          appName: app.name,
          iconUrl: app.iconUrl || '',
          boxSize: 46,
          radius: 13
        })
        Column({ space: 3 }) {
          Text(app.name)
            .fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.appInfo(app))
            .fontSize(12).fontWeight(this.hdcdOnline && app.hasUpdate ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(this.hdcdOnline && app.hasUpdate ? $r('app.color.brand') : $r('app.color.text_secondary'))
            .maxLines(app.checkNote ? 2 : 1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (app.summary && app.summary !== app.bundleName && !this.compactLayout && !app.checkNote) {
            Text(app.summary)
              .fontSize(12).fontColor($r('app.color.text_muted'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .constraintSize({ minHeight: 54 })
      .accessibilityGroup(true)
      .accessibilityDescription($r('app.string.store_details'))
      .onClick(() => { if (!this.busy) this.onSelectApp(app); })

      Button(this.primaryLabel(app), { type: ButtonType.Normal })
        .height(36).constraintSize({ minWidth: 58, maxWidth: 88 })
        .borderRadius(10)
        .padding({ left: 12, right: 12 })
        .fontSize(13).fontWeight(FontWeight.Bold)
        .fontColor(this.hdcdOnline && app.hasUpdate ? Color.White : $r('app.color.brand'))
        .backgroundColor(this.hdcdOnline && app.hasUpdate ? $r('app.color.primary_fill') : $r('app.color.brand_soft'))
        .enabled(!this.busy && !this.busyDownloadId && !this.busyOnDeviceInstall)
        .onClick(() => { this.selectPrimary(app); })
    }
    .width('100%')
    .padding({ left: 13, right: 12, top: 13, bottom: 13 })
    .backgroundColor($r('app.color.bg_card'))
  }

  @Builder
  StatusTab(value: string) {
    Column() {
      Text(value === 'all' ? $r('app.string.store_all_n', this.apps.length) :
        value === 'installed' ? $r('app.string.store_installed_n', this.countInstalled()) :
          $r('app.string.store_updates_n', this.countUpdates()))
        .fontSize(14).minFontSize(11).maxFontSize(14).maxLines(1)
        .fontWeight(this.statusFilter === value ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.statusFilter === value ? $r('app.color.brand') : $r('app.color.text_secondary'))
        .height(34)
      Row().width(22).height(3).borderRadius(2)
        .backgroundColor(this.statusFilter === value ? $r('app.color.brand') : Color.Transparent)
    }
    .layoutWeight(1)
    .height(40).justifyContent(FlexAlign.Center)
    .accessibilityGroup(true)
    .accessibilityDescription(this.statusFilter === value ? $r('app.string.ui_selected') : $r('app.string.ui_not_selected'))
    .onClick(() => { this.statusFilter = value; })
  }

  @Builder
  CategoryBar() {
    if (this.cachedCategories.length > 1) {
      Scroll() {
        Row({ space: 8 }) {
          CategoryPill({
            label: $r('app.string.store_all'),
            selected: this.categoryFilter === 'all',
            onSelect: () => { this.categoryFilter = 'all'; }
          })
          ForEach(this.cachedCategories, (cat: string) => {
            CategoryPill({
              label: cat,
              selected: this.categoryFilter === cat,
              onSelect: () => { this.categoryFilter = cat; }
            })
          }, (cat: string) => cat)
        }
        .padding({ right: 4 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
  }

  @Builder
  StoreToolbar() {
    Row({ space: 6 }) {
      Row() {
        this.StatusTab('all')
        this.StatusTab('installed')
        if (this.hdcdOnline && this.countUpdates() > 0) {
          this.StatusTab('updatable')
        }
      }.layoutWeight(1).constraintSize({ maxWidth: this.hdcdOnline && this.countUpdates() > 0 ? 236 : 158 })
      Button(this.busy ? $r('app.string.store_checking') : $r('app.string.store_check'), { type: ButtonType.Normal })
        .height(34)
        .borderRadius(8)
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .padding({ left: 10, right: 10 })
        .fontColor($r('app.color.brand'))
        .backgroundColor($r('app.color.brand_soft'))
        .enabled(!this.busy)
        .onClick(() => { this.onCheckUpdates(); })
    }.width('100%').justifyContent(FlexAlign.SpaceBetween).alignItems(VerticalAlign.Center)
  }

  @Builder
  StoreNotice() {
    if (this.notice) {
      Row({ space: 6 }) {
        if (this.busy) {
          LoadingProgress().width(16).height(16).color($r('app.color.brand'))
        }
        Text(this.notice)
          .fontSize(12).lineHeight(18).maxLines(2)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
      }.width('100%').padding({ left: 4, right: 4, bottom: 2 })
    }
  }

  @Builder
  EmptyCard() {
    Column({ space: 10 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.bag'))
          .fontSize(23)
          .fontColor([$r('app.color.brand')])
      }
      .width(48).height(48).borderRadius(16)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.brand_soft'))

      Text(this.apps.length === 0 ? $r('app.string.store_empty') :
        (this.statusFilter === 'installed' && !this.countInstalled() ? $r('app.string.store_none_installed') :
          $r('app.string.store_no_results')))
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .textAlign(TextAlign.Center)
      Text(this.apps.length === 0 ? $r('app.string.store_hint') :
        (this.statusFilter === 'installed' && !this.countInstalled() ? $r('app.string.store_scan_hint') :
          $r('app.string.store_no_result_hint')))
        .fontSize(13)
        .fontColor($r('app.color.text_muted'))
        .textAlign(TextAlign.Center)
      Button(this.apps.length === 0 ? $r('app.string.store_manage') : $r('app.string.store_reset_all'), { type: ButtonType.Normal })
        .height(42)
        .borderRadius(10)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .backgroundColor($r('app.color.brand_soft'))
        .fontColor($r('app.color.brand'))
        .onClick(() => {
          if (this.apps.length === 0) {
            this.onOpenRepoModal();
          } else {
            this.storeSearch = '';
            this.statusFilter = 'all';
            this.categoryFilter = 'all';
          }
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 20, bottom: 20 })
    .borderRadius(18)
    .backgroundColor($r('app.color.bg_card'))
  }

  @Builder
  SearchBar() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(16)
        .fontColor([$r('app.color.text_muted')])
      TextInput({ text: this.storeSearch, placeholder: $r('app.string.store_search') })
        .layoutWeight(1)
        .height(42)
        .fontSize(14)
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_muted'))
        .placeholderFont({ size: 13 })
        .backgroundColor(Color.Transparent)
        .padding({ left: 0, right: 0 })
        .cancelButton({ style: CancelButtonStyle.INPUT })
        .onChange((v: string) => { this.storeSearch = v; })
    }
    .width('100%')
    .padding({ left: 12, right: 4 })
    .borderRadius(14)
    .backgroundColor($r('app.color.bg_card'))
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column({ space: this.compactLayout ? 5 : 8 }) {
      if (this.twoColumns) {
        Row({ space: 12 }) {
          Column() { this.SearchBar() }.layoutWeight(1)
          Column() { this.StoreToolbar() }.width(324)
        }.width('100%')
        this.CategoryBar()
      } else {
        this.SearchBar()
        this.CategoryBar()
        this.StoreToolbar()
      }
      this.StoreNotice()
      if (this.filteredCount === 0) {
        Scroll() {
          Column() { this.EmptyCard() }
            .width('100%')
            .padding({ bottom: this.wideLayout ? 16 : 92 + Math.max(10, this.navBarBottom) })
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      } else {
        List({ space: 1 }) {
          LazyForEach(this.dataSource, (app: StoreApp) => {
            ListItem() { this.AppRow(app) }
          }, (app: StoreApp) => `${app.id}_${app.installedVersion || ''}_${app.hasUpdate ? '1' : '0'}_${app.iconUrl || ''}_${app.checkNote || ''}`)
        }
        .width('100%')
        .cachedCount(6)
        .lanes(this.twoColumns ? 2 : 1, 1)
        .alignListItem(ListItemAlign.Start)
        .scrollBar(BarState.Auto)
        .contentEndOffset(this.wideLayout ? 16 : 92 + Math.max(10, this.navBarBottom))
        .borderRadius({ topLeft: 17, topRight: 17 })
        .clip(true)
        .layoutWeight(1)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .onAreaChange((_oldArea: Area, newArea: Area) => { this.twoColumns = Number(newArea.width) >= 604; })
  }
}
