/**
 * [INPUT]: 依赖 @kit.AbilityKit、HdcClient、HdcDiscovery、AutoSignPanel 与 AppStorage 共享状态
 * [OUTPUT]: 渲染 ArkDock 端侧双栏主界面：OAuth 自动签名面板（浏览器登录/证书池/UDID 重签自装）与 PoC-1 HDC 底层诊断探针
 * [POS]: poc/poc1-hdc-connect 主 UI 页面，编排端侧自动签名交互与非阻塞 HDC/重签实测
 * [PROTOCOL]: Update this header on change, then check GEMINI.md
 */
import { common } from '@kit.AbilityKit';
import poc1probe from 'libpoc1probe.so';
import { AutoSignPanel } from '../components/AutoSignPanel';
import { HdcClient } from '../hdc/HdcClient';
import { discoverHdcPort, runParallelTcpProbe } from '../hdc/HdcDiscovery';

@Entry
@Component
struct Index {
  @StorageLink('autoPort') portText: string = '43209';
  @StorageLink('autoReport') report: string = '就绪：在「OAuth 自动签名」页完成浏览器授权并按系统 UDID 签名 Debug/Release App，或在「HDC 探针」页实测无线调试。';
  @StorageLink('filesDir') filesDir: string = '';
  @State activeTab: number = 0;
  @State isRunning: boolean = false;
  @State runningLabel: string = '';

  private parseValidPort(): number {
    const port = Number(this.portText.trim());
    if (!Number.isFinite(port) || port <= 0 || port > 65535) {
      this.report = '请输入有效的无线调试端口号（1~65535）';
      return -1;
    }
    return port;
  }

  private async runFullProbeAsync(): Promise<void> {
    if (this.isRunning) return;
    const port = this.parseValidPort();
    if (port < 0) return;

    this.isRunning = true;
    this.runningLabel = 'T1.1 并行探测中...';
    this.report = `正在异步并行探测本机全部网卡 -> 端口 ${port}（不阻塞 UI）...`;
    try {
      const result = await runParallelTcpProbe(port, 1500, 120);
      this.report = result.summaryText;
    } finally {
      this.isRunning = false;
      this.runningLabel = '';
    }
  }

  private async runPortDiscovery(): Promise<void> {
    if (this.isRunning) return;
    this.isRunning = true;
    this.runningLabel = 'T1.3 自动发现端口中...';
    this.report = '正在启动 T1.3 双通道端口发现（UDP 8710 + mDNS）...';
    try {
      const ctx = getContext(this) as common.Context;
      const result = await discoverHdcPort(ctx, 2200, (progress: string) => {
        this.report = progress;
      });
      if (result.found && result.port > 0) {
        this.portText = String(result.port);
      }
    } finally {
      this.isRunning = false;
      this.runningLabel = '';
    }
  }

  private async runHdcHandshakeAndBm(): Promise<void> {
    if (this.isRunning) return;
    const port = this.parseValidPort();
    if (port < 0) return;

    this.isRunning = true;
    this.runningLabel = 'T1.2 握手执行中...';
    this.report = `正在启动端侧 HDC 3.2.0f 握手连接 ${port} ...`;
    try {
      const dir = this.filesDir || getContext(this).filesDir;
      const client = new HdcClient(dir);
      await client.connectAndExecute(port, 'id; bm get --udid', (progress: string) => {
        this.report = progress;
      });
    } finally {
      this.isRunning = false;
      this.runningLabel = '';
    }
  }

  private async runPushAndSelfInstall(detached: boolean): Promise<void> {
    if (this.isRunning) return;
    const port = this.parseValidPort();
    if (port < 0) return;

    this.isRunning = true;
    this.runningLabel = detached ? 'T3.3 推包自覆盖中...' : 'T1.2 推包安装中...';
    try {
      const dir = this.filesDir || getContext(this).filesDir;
      const localHap = `${dir}/test_install.hap`;
      const remoteHap = '/data/local/tmp/arkdock_test.hap';
      const client = new HdcClient(dir);
      await client.pushAndInstallHap(port, localHap, remoteHap, detached, (progress: string) => {
        this.report = progress;
      });
    } finally {
      this.isRunning = false;
      this.runningLabel = '';
    }
  }

  private async runPoc2SelfSignBench(): Promise<void> {
    if (this.isRunning) return;
    this.isRunning = true;
    this.runningLabel = 'PoC-2 端侧零 JVM 重签中...';
    try {
      const dir = this.filesDir || getContext(this).filesDir;
      const inHap = `${dir}/test_install.hap`;
      const workDir = `${dir}/poc2_bench`;
      const newBundle = 'dev.arkdock.u2026poc2.bench';
      this.report = `正在端侧零 JVM 执行 T2.2 动态改包名 + T2.1 fs-verity 重签...\n输入: ${inHap}\n目标包名: ${newBundle}`;
      const resJson = await poc1probe.benchSelfSignAsync(workDir, inHap, newBundle);
      this.report = `=== PoC-2 端侧零 JVM 重签实测 ===\n${resJson}`;
    } finally {
      this.isRunning = false;
      this.runningLabel = '';
    }
  }

  build() {
    Column({ space: 10 }) {
      Text('ArkDock · 端侧 OAuth 自签 & HDC 探针')
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .width('100%')

      Text('仅声明 ohos.permission.INTERNET · 零 JVM 原生 NAPI 工作线程')
        .fontSize(11)
        .fontColor('#666666')
        .width('100%')

      Row({ space: 8 }) {
        Button('OAuth 自动签名')
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .backgroundColor(this.activeTab === 0 ? '#2563EB' : '#E5E7EB')
          .fontColor(this.activeTab === 0 ? '#FFFFFF' : '#374151')
          .onClick(() => {
            this.activeTab = 0;
          })

        Button('HDC 底层探针')
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .backgroundColor(this.activeTab === 1 ? '#059669' : '#E5E7EB')
          .fontColor(this.activeTab === 1 ? '#FFFFFF' : '#374151')
          .onClick(() => {
            this.activeTab = 1;
          })
      }
      .width('100%')

      Scroll() {
        Column({ space: 10 }) {
          if (this.activeTab === 0) {
            AutoSignPanel({
              portText: $portText,
              report: $report,
              filesDir: $filesDir
            })
          } else {
            Row({ space: 8 }) {
              TextInput({ text: this.portText, placeholder: '5 位无线调试端口' })
                .type(InputType.Number)
                .layoutWeight(1)
                .onChange((val: string) => {
                  this.portText = val;
                })

              Button('T1.3 发现')
                .backgroundColor('#2563EB')
                .enabled(!this.isRunning)
                .onClick(() => {
                  this.runPortDiscovery();
                })

              Button('T1.1 探测')
                .backgroundColor('#4B5563')
                .enabled(!this.isRunning)
                .onClick(() => {
                  this.runFullProbeAsync();
                })
            }
            .width('100%')

            Button(this.isRunning ? this.runningLabel : 'T1.2 握手执行 id & bm get --udid')
              .width('100%')
              .backgroundColor('#059669')
              .enabled(!this.isRunning)
              .onClick(() => {
                this.runHdcHandshakeAndBm();
              })

            Row({ space: 8 }) {
              Button('T1.2 推包 bm install')
                .layoutWeight(1)
                .backgroundColor('#0D9488')
                .enabled(!this.isRunning)
                .onClick(() => {
                  this.runPushAndSelfInstall(false);
                })

              Button('T3.3 脱离自覆盖续签')
                .layoutWeight(1)
                .backgroundColor('#D97706')
                .enabled(!this.isRunning)
                .onClick(() => {
                  this.runPushAndSelfInstall(true);
                })
            }
            .width('100%')

            Button('PoC-2 端侧零 JVM 改包名 + fs-verity 重签实测')
              .width('100%')
              .backgroundColor('#7C3AED')
              .enabled(!this.isRunning)
              .onClick(() => {
                this.runPoc2SelfSignBench();
              })
          }
        }
        .width('100%')
      }
      .layoutWeight(3)
      .width('100%')

      Scroll() {
        Text(this.report)
          .fontSize(11)
          .fontFamily('monospace')
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
      }
      .layoutWeight(2)
      .width('100%')
      .padding(10)
      .backgroundColor('#F3F4F6')
      .borderRadius(8)
    }
    .padding(14)
    .width('100%')
    .height('100%')
  }
}
