import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { HawkConfig } from '../constants/HawkConfig';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { localServerService } from '../services/LocalServerService';
import { pushService } from '../services/PushService';
import { settingsStore } from '../services/SettingsStore';
import { errorMessage } from '../utils/ErrorUtil';

/**
 * 1:1 Android `PushActivity` (`activity_push.xml`):
 * - Full-bleed `AppBackdrop`
 * - Centered large QRCode + LAN server address + "推送剪贴板内容" glass button
 * - Collapsible Manual Play / LAN Push panel so direct input & outbound push stay accessible
 */
@Entry
@Component
struct Push {
  @State lanUrl: string = '';
  @State manualPanelOpen: boolean = false;
  @State urlInput: string = '';
  @State remoteHost: string = '';
  @State remotePort: string = '9978';
  @State statusText: string = '';
  @State themeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.remoteHost = await settingsStore.get<string>(HawkConfig.PUSH_TO_ADDR, '');
    const savedPort = await settingsStore.get<number>(HawkConfig.PUSH_TO_PORT, 9978);
    this.remotePort = `${savedPort > 0 ? savedPort : 9978}`;
    await localServerService.start();
    this.lanUrl = localServerService.getLanUrl();
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    return appearanceService.featureLabels();
  }

  playPushedUrl(raw: string): void {
    const target = raw.trim();
    if (target.length === 0) {
      promptAction.showToast({ message: '推送地址为空' });
      return;
    }
    const pushAgent = apiConfigService.state.sourceBeanList['push_agent'];
    if (pushAgent !== undefined) {
      router.pushUrl({
        url: 'pages/Detail',
        params: { sourceKey: 'push_agent', vodId: target, vodName: '推送播放' }
      });
      return;
    }
    router.pushUrl({
      url: 'pages/Play',
      params: {
        sourceKey: '',
        vodId: target,
        playFlag: 'push',
        playIndex: '0',
        playUrl: target,
        rawUrl: target,
        episodeName: '推送播放'
      }
    });
  }

  async pushFromClipboard(): Promise<void> {
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText().trim();
      if (text.length === 0) {
        promptAction.showToast({ message: '剪贴板内容为空' });
        return;
      }
      this.urlInput = text;
      this.playPushedUrl(text);
    } catch (_error) {
      this.manualPanelOpen = true;
      promptAction.showToast({ message: '请直接粘贴到下方输入框' });
    }
  }

  async sendToRemote(): Promise<void> {
    if (this.remoteHost.trim().length === 0 || this.urlInput.trim().length === 0) {
      promptAction.showToast({ message: '请输入目标 IP 和播放地址' });
      return;
    }
    const port = parseInt(this.remotePort, 10) || 9978;
    await settingsStore.put(HawkConfig.PUSH_TO_ADDR, this.remoteHost.trim());
    await settingsStore.put(HawkConfig.PUSH_TO_PORT, port);
    try {
      await pushService.pushUrl(this.remoteHost.trim(), port, this.urlInput.trim());
      this.statusText = '已发送至远程设备';
      promptAction.showToast({ message: this.statusText });
    } catch (error) {
      this.statusText = `发送失败：${errorMessage(error)}`;
      promptAction.showToast({ message: this.statusText });
    }
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        Row({ space: 10 }) {
          Row() {
            Image($r('app.media.v_back')).width(18).height(18).fillColor('#FFFFFF')
          }
          .width(34).height(34).justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000').borderRadius(17)
          .onClick(() => router.back())

          Row().width(4).height(24).backgroundColor(this.theme().primary).borderRadius(2)
          Text(this.labels().pushTitle).fontSize(22).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          Blank()
          Text(this.manualPanelOpen ? '仅显示扫码' : '手动推送 / 投屏')
            .fontSize(13).fontColor('#FFFFFF')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor('#803D3D3D').borderRadius(14)
            .onClick(() => this.manualPanelOpen = !this.manualPanelOpen)
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 14, bottom: 8 })
        .alignItems(VerticalAlign.Center)

        if (!this.manualPanelOpen) {
          // Exact Android `activity_push.xml` centered QRCode + Address + Clipboard Push
          Column({ space: 14 }) {
            Column() {
              QRCode(this.lanUrl.length > 0 ? this.lanUrl : 'http://127.0.0.1:9978')
                .width(172).height(172).color('#000000').backgroundColor('#FFFFFF')
            }
            .padding(10).backgroundColor('#FFFFFF').borderRadius(12)

            Text(`同一局域网手机扫码或浏览器打开：\n${this.lanUrl}`)
              .fontSize(15).fontColor('#FFFFFF').textAlign(TextAlign.Center).lineHeight(22)

            Text('推送剪贴板内容')
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
              .padding({ left: 24, right: 24, top: 10, bottom: 10 })
              .backgroundColor('#733D3D3D').borderRadius(12)
              .border({ width: 1, color: '#44FFFFFF' })
              .onClick(() => this.pushFromClipboard())
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else {
          Row({ space: 20 }) {
            Column({ space: 10 }) {
              Column() {
                QRCode(this.lanUrl.length > 0 ? this.lanUrl : 'http://127.0.0.1:9978')
                  .width(150).height(150).color('#000000').backgroundColor('#FFFFFF')
              }.padding(8).backgroundColor('#FFFFFF').borderRadius(10)
              Text(this.lanUrl).fontSize(13).fontColor('#E6FFFFFF')
              Button('推送剪贴板内容').height(36).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.pushFromClipboard())
            }
            .width('34%').justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)

            Column({ space: 10 }) {
              Text('手动播放或发送给其他 TVBox').fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
              TextInput({ text: this.urlInput, placeholder: '输入视频直链 / m3u8 / 分享链接' })
                .height(42).width('100%').fontSize(14).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(8)
                .onChange((v: string) => this.urlInput = v)
              Row({ space: 8 }) {
                TextInput({ text: this.remoteHost, placeholder: '远程设备 IP（可选）' })
                  .height(40).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                  .backgroundColor('#66000000').borderRadius(8)
                  .onChange((v: string) => this.remoteHost = v)
                TextInput({ text: this.remotePort, placeholder: '9978' })
                  .height(40).width(78).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                  .backgroundColor('#66000000').borderRadius(8)
                  .onChange((v: string) => this.remotePort = v)
              }.width('100%')
              Row({ space: 10 }) {
                Button('本机播放').height(38).layoutWeight(1).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                  .onClick(() => this.playPushedUrl(this.urlInput))
                Button('发送到远程设备').height(38).layoutWeight(1).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                  .onClick(() => this.sendToRemote())
              }.width('100%')
              if (this.statusText.length > 0) {
                Text(this.statusText).fontSize(12).fontColor('#CCFFFFFF').width('100%')
              }
            }
            .layoutWeight(1).padding(18).backgroundColor('#991E2026').borderRadius(12)
          }
          .width('100%').layoutWeight(1).padding({ left: 28, right: 28, bottom: 20 })
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
  }
}
