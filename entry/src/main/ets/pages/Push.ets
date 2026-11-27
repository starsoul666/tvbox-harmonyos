import router from '@ohos.router';
import pasteboard from '@ohos.pasteboard';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { HttpClient } from '../services/HttpClient';
import { localServerService } from '../services/LocalServerService';
import { settingsStore } from '../services/SettingsStore';
import { errorMessage } from '../utils/ErrorUtil';

@Entry
@Component
struct Push {
  private readonly httpClient: HttpClient = new HttpClient();

  @State url: string = '';
  @State remoteAddr: string = '';
  @State remotePort: string = '9978';
  @State lanServerUrl: string = '';
  @State statusText: string = '';
  @State sending: boolean = false;
  @State hasPushAgent: boolean = false;
  @State pushAgentText: string = '';
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    await localServerService.start();
    this.lanServerUrl = localServerService.getLanUrl();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.statusText = this.labels().pushInitialStatus;
    this.pushAgentText = this.labels().pushAgentUnloaded;
    await this.ensureConfigLoaded();
    this.remoteAddr = await settingsStore.get<string>(HawkConfig.PUSH_TO_ADDR, '');
    this.remotePort = await settingsStore.get<string>(HawkConfig.PUSH_TO_PORT, '9978');
    const rawParams = router.getParams();
    if (rawParams !== undefined) {
      const params = rawParams as Record<string, string>;
      if (params['url'] !== undefined) {
        this.url = String(params['url']);
      }
    }
  }

  async ensureConfigLoaded(): Promise<void> {
    if (Object.keys(apiConfigService.state.sourceBeanList).length === 0) {
      try {
        await apiConfigService.loadConfigFromSettings(true);
      } catch (_error) {
      }
    }
    const pushAgent = apiConfigService.state.sourceBeanList['push_agent'];
    if (pushAgent === undefined) {
      this.hasPushAgent = false;
      this.pushAgentText = this.labels().pushAgentMissing;
      return;
    }
    this.hasPushAgent = pushAgent.type === 0 || pushAgent.type === 1 || pushAgent.type === 4 || pushAgent.type === 3;
    this.pushAgentText = this.labels().pushAgentReady;
  }

  /** Android `PushActivity.pushLocal()`: read clipboard URL and play/push immediately. */
  async pasteFromClipboard(): Promise<void> {
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText();
      if (text && text.trim().length > 0) {
        this.url = text.trim();
        promptAction.showToast({ message: this.localeSelect === 1 ? 'Pasted from clipboard' : '已从剪贴板读取地址' });
      } else {
        promptAction.showToast({ message: this.localeSelect === 1 ? 'Clipboard is empty' : '剪贴板为空' });
      }
    } catch (_error) {
      promptAction.showToast({ message: this.localeSelect === 1 ? 'Clipboard unavailable' : '读取剪贴板失败' });
    }
  }

  openPlay(): void {
    const value = this.url.trim();
    if (value.length === 0) {
      this.statusText = this.labels().pushUrlEmpty;
      return;
    }
    router.pushUrl({
      url: 'pages/Play',
      params: {
        sourceKey: '',
        vodId: value,
        playFlag: 'push',
        playIndex: '0',
        playUrl: value,
        rawUrl: value,
        episodeName: this.labels().pushPlayName
      }
    });
  }

  openPushAgentDetail(): void {
    const value = this.url.trim();
    if (value.length === 0) {
      this.statusText = this.labels().pushUrlEmpty;
      return;
    }
    if (!this.hasPushAgent) {
      this.statusText = this.pushAgentText;
      return;
    }
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey: 'push_agent',
        vodId: value
      }
    });
  }

  async pushToRemote(): Promise<void> {
    const value = this.url.trim();
    const addr = this.remoteAddr.trim();
    const port = this.remotePort.trim().length === 0 ? '9978' : this.remotePort.trim();
    if (value.length === 0) {
      this.statusText = this.labels().pushUrlEmpty;
      return;
    }
    if (addr.length === 0) {
      this.statusText = this.labels().remoteAddrEmpty;
      return;
    }
    await settingsStore.put(HawkConfig.PUSH_TO_ADDR, addr);
    await settingsStore.put(HawkConfig.PUSH_TO_PORT, port);
    const baseUrl = this.remoteBaseUrl(addr, port);
    this.sending = true;
    this.statusText = `${this.labels().pushingPrefix}${baseUrl}`;
    try {
      await this.httpClient.postFormText(`${baseUrl}/action`, {
        do: 'push',
        url: value
      });
      this.statusText = this.labels().pushActionSuccess;
    } catch (firstError) {
      try {
        await this.httpClient.getText(`${baseUrl}/api/updateUrl?url=${encodeURIComponent(value)}`);
        this.statusText = this.labels().pushCompatSuccess;
      } catch (_secondError) {
        this.statusText = `${this.labels().pushFailedPrefix}${errorMessage(firstError as Error)}`;
      }
    } finally {
      this.sending = false;
    }
  }

  remoteBaseUrl(addr: string, port: string): string {
    const trimmed = addr.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed.endsWith('/') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
    }
    return `http://${trimmed}:${port}`;
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    appearanceService.setLocale(this.localeSelect);
    return appearanceService.featureLabels();
  }

  build() {
    Column() {
      Row() {
        Text(this.labels().back)
          .fontSize(18)
          .fontColor(this.theme().text)
          .onClick(() => router.back())
        Row()
          .width(5)
          .height(22)
          .backgroundColor(this.theme().primary)
          .borderRadius(3)
          .margin({ left: 14 })
        Text(this.labels().pushTitle)
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
          .margin({ left: 10 })
          .layoutWeight(1)
        Button(this.localeSelect === 1 ? 'Paste Clipboard' : '读取剪贴板')
          .height(36)
          .fontSize(13)
          .backgroundColor(this.theme().panelBg)
          .fontColor(this.theme().text)
          .onClick(() => this.pasteFromClipboard())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 20 }) {
        // Left: QR Code Receiver (Android `PushActivity` Remote Server)
        Column() {
          Text(this.localeSelect === 1 ? 'Scan to Push / Control' : '扫码推送 / 远程遥控')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
          if (this.lanServerUrl.length > 0) {
            QRCode(this.lanServerUrl)
              .width(168)
              .height(168)
              .color(Color.Black)
              .backgroundColor(Color.White)
              .padding(8)
              .borderRadius(12)
              .margin({ top: 12 })
          }
          Text(this.lanServerUrl.length > 0 ? this.lanServerUrl : '本地服务未启动')
            .fontSize(13)
            .fontColor(this.theme().primarySoft)
            .margin({ top: 10 })
          Text(this.localeSelect === 1
            ? 'Open this address on phone/PC in the same Wi-Fi to push URLs, search, or set config.'
            : '同一局域网手机或电脑浏览器访问该地址，即可推送视频、搜索或配置数据源。')
            .fontSize(11)
            .fontColor(this.theme().mutedText)
            .textAlign(TextAlign.Center)
            .margin({ top: 6 })
        }
        .width(230)
        .padding(16)
        .backgroundColor(this.theme().cardBg)
        .borderRadius(14)
        .alignItems(HorizontalAlign.Center)

        // Right: Manual / Outbound Push Controls
        Column() {
          TextInput({ text: this.url, placeholder: this.labels().pushUrlPlaceholder })
            .height(46)
            .fontSize(15)
            .fontColor(this.theme().text)
            .backgroundColor(this.theme().fieldBg)
            .borderRadius(10)
            .width('100%')
            .onChange((value: string) => this.url = value)

          Row({ space: 10 }) {
            Button(this.labels().directPlay)
              .height(40)
              .backgroundColor(this.theme().primary)
              .fontColor('#ffffff')
              .onClick(() => this.openPlay())
            Button(this.labels().pushAgentDetail)
              .height(40)
              .backgroundColor(this.theme().panelBg)
              .fontColor(this.theme().text)
              .enabled(this.hasPushAgent)
              .onClick(() => this.openPushAgentDetail())
            Button(this.sending ? this.labels().pushingButton : this.labels().pushRemoteButton)
              .height(40)
              .backgroundColor(this.theme().panelBg)
              .fontColor(this.theme().text)
              .enabled(!this.sending)
              .onClick(() => this.pushToRemote())
          }
          .width('100%')
          .margin({ top: 14 })

          Row({ space: 10 }) {
            TextInput({ text: this.remoteAddr, placeholder: this.labels().remoteAddrPlaceholder })
              .height(44)
              .fontSize(14)
              .fontColor(this.theme().text)
              .backgroundColor(this.theme().fieldBg)
              .borderRadius(10)
              .layoutWeight(1)
              .onChange((value: string) => this.remoteAddr = value)
            TextInput({ text: this.remotePort, placeholder: this.labels().remotePortPlaceholder })
              .height(44)
              .fontSize(14)
              .fontColor(this.theme().text)
              .backgroundColor(this.theme().fieldBg)
              .borderRadius(10)
              .width(110)
              .onChange((value: string) => this.remotePort = value)
          }
          .width('100%')
          .margin({ top: 14 })

          Text(this.statusText)
            .fontSize(13)
            .fontColor(this.theme().text)
            .margin({ top: 14 })
            .width('100%')

          Text(this.pushAgentText)
            .fontSize(12)
            .fontColor(this.hasPushAgent ? '#86efac' : this.theme().warningText)
            .margin({ top: 6 })
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .margin({ top: 18 })
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 32, right: 32, top: 22, bottom: 20 })
    .backgroundColor(this.theme().pageBg)
  }
}
