@Component
export struct AppIconAvatar {
  @Prop appId: string = '';
  @Prop appName: string = '';
  @Prop @Watch('onIconUrlChange') iconUrl: string = '';
  @Prop boxSize: number = 46;
  @Prop radius: number = 13;

  @State private loaded: boolean = false;
  @State private loadFailed: boolean = false;

  private onIconUrlChange(): void {
    this.loaded = false;
    this.loadFailed = false;
  }

  private fallbackBg(): string {
    const palette: Array<string> = [
      '#1D4ED8', '#0F766E', '#4338CA', '#047857',
      '#B45309', '#6D28D9', '#0369A1', '#334155'
    ];
    let hash = 0;
    const key = this.appId || this.appName || 'a';
    for (let i = 0; i < key.length; i++) {
      hash = (hash * 31 + key.charCodeAt(i)) % 997;
    }
    return palette[Math.abs(hash) % palette.length];
  }

  private hasValidIconUrl(): boolean {
    const trimmed = (this.iconUrl || '').trim();
    return !this.loadFailed && /^https?:\/\//i.test(trimmed);
  }

  private decodePx(): number {
    return Math.max(96, Math.round(this.boxSize * 2));
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Text((this.appName || '?').slice(0, 2).toUpperCase())
        .width(this.boxSize)
        .height(this.boxSize)
        .fontSize(Math.max(12, Math.round(this.boxSize * 0.33)))
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .textAlign(TextAlign.Center)
        .borderRadius(this.radius)
        .backgroundColor(this.fallbackBg())

      if (this.hasValidIconUrl()) {
        Image(this.iconUrl.trim())
          .width(this.boxSize)
          .height(this.boxSize)
          .sourceSize({ width: this.decodePx(), height: this.decodePx() })
          .syncLoad(false)
          .interpolation(ImageInterpolation.Medium)
          .objectFit(ImageFit.Cover)
          .borderRadius(this.radius)
          .backgroundColor(this.loaded ? $r('app.color.bg_surface') : Color.Transparent)
          .opacity(this.loaded ? 1 : 0)
          .animation({ duration: 150, curve: Curve.EaseOut })
          .onComplete((event) => {
            if (event && event.loadingStatus === 1) {
              this.loaded = true;
            }
          })
          .onError(() => {
            this.loaded = false;
            this.loadFailed = true;
          })
      }
    }
    .width(this.boxSize)
    .height(this.boxSize)
    .borderRadius(this.radius)
    .clip(true)
  }
}
