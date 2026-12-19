import { storeDownloadUrl } from '../store/StoreDownload';
import { LengthMetrics } from '@kit.ArkUI';
import { RepoItem, StoreApp } from '../model/UiModels';

@Component
struct StoreFilterChip {
  @Prop label: ResourceStr = '';
  @Prop selected: boolean = false;
  onSelect: () => void = () => {};

  build() {
    Button(this.label, { type: ButtonType.Capsule })
      .height(40)
      .padding({ left: 12, right: 12 })
      .fontSize(13)
      .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.selected ? $r('app.color.brand') : $r('app.color.text_secondary'))
      .backgroundColor(this.selected ? $r('app.color.brand_soft') : $r('app.color.bg_surface'))
      .border({ width: 1, color: this.selected ? $r('app.color.brand') : Color.Transparent })
      .accessibilityDescription(this.selected ? $r('app.string.ui_selected') : $r('app.string.ui_not_selected'))
      .onClick(() => { this.onSelect(); })
  }
}

@Component
export struct StoreTabView {
  @Link storeSearch: string;
  @Link compatFilter: string;
  @Link categoryFilter: string;
  @Link statusFilter: string;
  @Link selectedRepoId: string;

  @Prop @Watch('reconcileFilters') apps: Array<StoreApp> = [];
  @Prop repos: Array<RepoItem> = [];
  @Prop wideLayout: boolean = false;
  @Prop compactLayout: boolean = false;
  @Prop busyDownloadId: string = '';
  @Prop busyInstallAppId: string = '';
  @Prop busyOnDeviceInstall: boolean = false;
  @Link filtersOpen: boolean;
  @State private twoColumns: boolean = false;
  @Prop notice: string = '';
  @Prop busy: boolean = false;

  onRefreshRepos: () => void = () => {};

  onSelectApp: (app: StoreApp) => void = () => {};
  onTriggerInstall: (app: StoreApp) => void = () => {};
  onLaunchApp: (bundleName: string) => void = () => {};
  onOpenRepoModal: () => void = () => {};

  private appIconColor(id: string): string {
    const palette: Array<string> = [
      '#1D4ED8',
      '#0F766E',
      '#4338CA',
      '#047857',
      '#B45309',
      '#6D28D9',
      '#0369A1',
      '#334155'
    ];
    let hash = 0;
    for (let i = 0; i < id.length; i++) {
      hash = (hash * 31 + id.charCodeAt(i)) % 997;
    }
    return palette[Math.abs(hash) % palette.length];
  }

  private detectedCategories(): Array<string> {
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

  private filteredApps(): Array<StoreApp> {
    const kw = this.storeSearch.trim().toLowerCase();
    return this.apps.filter((a: StoreApp) => {
      const appCat = (a.category || '未分类').trim() || '未分类';
      const okCompat = this.compatFilter === 'all' || a.compat === this.compatFilter;
      const okCategory = this.categoryFilter === 'all' || appCat === this.categoryFilter;
      const okRepo = this.selectedRepoId === 'all' || (a.repoId || '') === this.selectedRepoId;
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
      return okCompat && okCategory && okRepo && okStatus && okKw;
    }).sort((a: StoreApp, b: StoreApp) => Number(Boolean(b.hasUpdate)) - Number(Boolean(a.hasUpdate)));
  }

  private extraFilterCount(): number {
    return Number(this.compatFilter !== 'all') + Number(this.categoryFilter !== 'all') +
      Number(this.selectedRepoId !== 'all');
  }

  private clearExtraFilters(): void {
    this.compatFilter = 'all';
    this.categoryFilter = 'all';
    this.selectedRepoId = 'all';
  }

  private isMobileDownloadable(app: StoreApp): boolean {
    return storeDownloadUrl(app).length > 0;
  }

  @Builder
  FilterTitle(title: Resource) {
    Text(title)
      .width('100%')
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_secondary'))
  }

  @Builder
  FilterPanel() {
    Column({ space: 6 }) {
      Scroll() {
        Column({ space: 8 }) {
          if (this.apps.some((a: StoreApp) => a.compat !== 'full')) {
            this.FilterTitle($r('app.string.store_compat'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
              StoreFilterChip({ label: $r('app.string.store_all'), selected: this.compatFilter === 'all',
                onSelect: () => { this.compatFilter = 'all'; } })
              StoreFilterChip({ label: $r('app.string.store_full'), selected: this.compatFilter === 'full',
                onSelect: () => { this.compatFilter = 'full'; } })
              StoreFilterChip({ label: $r('app.string.store_trim'), selected: this.compatFilter === 'trimmed',
                onSelect: () => { this.compatFilter = 'trimmed'; } })
              StoreFilterChip({ label: $r('app.string.store_manual'), selected: this.compatFilter === 'manual_acl',
                onSelect: () => { this.compatFilter = 'manual_acl'; } })
            }
          }
          if (this.apps.length > 0) {
            this.FilterTitle($r('app.string.store_category'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
              StoreFilterChip({ label: $r('app.string.store_all'), selected: this.categoryFilter === 'all',
              onSelect: () => { this.categoryFilter = 'all'; } })
              ForEach(this.detectedCategories(), (cat: string) => {
                StoreFilterChip({ label: cat, selected: this.categoryFilter === cat,
              onSelect: () => { this.categoryFilter = cat; } })
              }, (cat: string) => cat)
            }
          }
          if (this.repos.length > 1) {
            this.FilterTitle($r('app.string.store_repo'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
              StoreFilterChip({ label: $r('app.string.store_all'), selected: this.selectedRepoId === 'all',
              onSelect: () => { this.selectedRepoId = 'all'; } })
              ForEach(this.repos, (repo: RepoItem) => {
                StoreFilterChip({ label: repo.name, selected: this.selectedRepoId === (repo.id || repo.url),
              onSelect: () => { this.selectedRepoId = repo.id || repo.url; } })
              }, (repo: RepoItem) => repo.id || repo.url)
            }
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.TopStart)
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)

      Row({ space: 8 }) {
        Blank()
        Button($r('app.string.store_reset'), { type: ButtonType.Capsule })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.bg_surface'))
            .onClick(() => { this.clearExtraFilters(); })
        Button($r('app.string.store_close'), { type: ButtonType.Capsule })
          .height(40)
          .fontSize(13)
          .backgroundColor($r('app.color.primary_fill'))
          .fontColor(Color.White)
          .onClick(() => { this.filtersOpen = false; })
      }.width('100%')
    }
    .width('100%')
    .layoutWeight(1)
    .padding(12)
    .borderRadius(16)
    .backgroundColor($r('app.color.bg_card'))
  }

  private primaryLabel(app: StoreApp): Resource {
    if (this.busyDownloadId === app.id) return $r('app.string.store_busy');
    if (this.busyInstallAppId === app.id) return $r('app.string.store_signing');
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
    if (this.apps.length === 0) this.filtersOpen = false;
    if (this.compatFilter !== 'all' && !this.apps.some((a: StoreApp) => a.compat === this.compatFilter)) {
      this.compatFilter = 'all';
    }
    if (this.statusFilter === 'updatable' && !this.countUpdates()) this.statusFilter = 'all';
    if (this.categoryFilter !== 'all' && !this.detectedCategories().includes(this.categoryFilter)) {
      this.categoryFilter = 'all';
    }
    if (this.selectedRepoId !== 'all' && !this.apps.some((a: StoreApp) => a.repoId === this.selectedRepoId)) {
      this.selectedRepoId = 'all';
    }
  }

  private selectPrimary(app: StoreApp): void {
    if (app.installedVersion && !app.hasUpdate) {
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
      if (app.hasUpdate) parts.push(`→ ${app.checkedVersion}`);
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
        Text(app.name.slice(0, 2).toUpperCase())
          .width(46).height(46).fontSize(15).fontWeight(FontWeight.Bold)
          .fontColor(Color.White).textAlign(TextAlign.Center)
          .borderRadius(13).backgroundColor(this.appIconColor(app.id))
        Column({ space: 3 }) {
          Text(app.name)
            .fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.appInfo(app))
            .fontSize(12).fontWeight(app.hasUpdate ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(app.hasUpdate ? $r('app.color.brand') : $r('app.color.text_secondary'))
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

      Button(this.primaryLabel(app), { type: ButtonType.Capsule })
        .height(40).constraintSize({ minWidth: 60, maxWidth: 88 })
        .padding({ left: 12, right: 12 })
        .fontSize(13).fontWeight(FontWeight.Bold)
        .fontColor(app.hasUpdate ? Color.White : $r('app.color.brand'))
        .backgroundColor(app.hasUpdate ? $r('app.color.primary_fill') : $r('app.color.brand_soft'))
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
        .height(36)
      Row().width(22).height(3).borderRadius(2)
        .backgroundColor(this.statusFilter === value ? $r('app.color.brand') : Color.Transparent)
    }
    .layoutWeight(1)
    .height(42).justifyContent(FlexAlign.Center)
    .accessibilityGroup(true)
    .accessibilityDescription(this.statusFilter === value ? $r('app.string.ui_selected') : $r('app.string.ui_not_selected'))
    .onClick(() => { this.statusFilter = value; this.filtersOpen = false; })
  }

  @Builder
  StoreToolbar() {
    Row({ space: 4 }) {
      Row() {
        this.StatusTab('all')
        this.StatusTab('installed')
        if (this.countUpdates() > 0) {
          this.StatusTab('updatable')
        }
      }.layoutWeight(1).constraintSize({ maxWidth: this.countUpdates() > 0 ? 250 : 158 })
      Button($r('app.string.store_refresh_sources'), { type: ButtonType.Normal })
        .height(42).fontSize(13).padding({ left: 4, right: 4 })
        .fontColor($r('app.color.brand')).backgroundColor(Color.Transparent)
        .enabled(!this.busy).onClick(() => { this.onRefreshRepos(); })
    }.width('100%').justifyContent(FlexAlign.SpaceBetween)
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
      }.width('100%').padding({ left: 4, right: 4, bottom: 3 })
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
      Button(this.apps.length === 0 ? $r('app.string.store_manage') : $r('app.string.store_reset_all'))
        .height(44)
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
            this.clearExtraFilters();
            this.filtersOpen = false;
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
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(16)
          .fontColor([$r('app.color.text_muted')])
        TextInput({ text: this.storeSearch, placeholder: $r('app.string.store_search') })
          .layoutWeight(1)
          .height(44)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_muted'))
          .placeholderFont({ size: 13 })
          .backgroundColor(Color.Transparent)
          .padding({ left: 0, right: 0 })
          .cancelButton({ style: CancelButtonStyle.INPUT })
          .onChange((v: string) => { this.storeSearch = v; })
      }
      .layoutWeight(1)
      .padding({ left: 12, right: 4 })
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_card'))
      .alignItems(VerticalAlign.Center)
      Button(this.extraFilterCount() > 0
        ? $r('app.string.store_filter_count', this.extraFilterCount()) : $r('app.string.store_filters'))
        .height(44)
        .padding({ left: 12, right: 12 })
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.filtersOpen || this.extraFilterCount() > 0
          ? $r('app.color.brand') : $r('app.color.text_secondary'))
        .backgroundColor(this.filtersOpen || this.extraFilterCount() > 0
          ? $r('app.color.brand_soft') : $r('app.color.bg_card'))
        .accessibilityDescription(this.filtersOpen ? $r('app.string.ui_expanded') : $r('app.string.ui_collapsed'))
        .enabled(this.apps.length > 0)
        .onClick(() => { this.filtersOpen = !this.filtersOpen; })
    }.width('100%')
  }

  build() {
    Column({ space: this.compactLayout ? 4 : 7 }) {
      if (this.twoColumns) {
        Row({ space: 12 }) {
          Column() { this.SearchBar() }.layoutWeight(1)
          Column() { this.StoreToolbar() }.width(324)
        }.width('100%')
      } else {
        this.SearchBar()
        this.StoreToolbar()
      }
      this.StoreNotice()
      if (this.filtersOpen && this.apps.length > 0) {
        this.FilterPanel()
      } else if (this.filteredApps().length === 0) {
        Scroll() {
          Column() { this.EmptyCard() }.width('100%')
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      } else {
        List({ space: 1 }) {
          ForEach(this.filteredApps(), (app: StoreApp) => {
            ListItem() { this.AppRow(app) }
          })
        }
        .width('100%')
        .lanes(this.twoColumns ? 2 : 1, 1)
        .alignListItem(ListItemAlign.Start)
        .scrollBar(BarState.Auto)
        .borderRadius(17)
        .clip(true)
        .layoutWeight(1)
      }
    }
    .width('100%')
    .padding({ bottom: 10 })
    .layoutWeight(1)
    .onAreaChange((oldArea: Area, newArea: Area) => { this.twoColumns = Number(newArea.width) >= 604; })
  }
}
