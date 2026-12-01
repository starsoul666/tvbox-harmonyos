import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import {
  BackgroundPlayOptions,
  DnsOptions,
  HomeNumValues,
  HomeRecOptions,
  IjkCodecOptions,
  LiveTimeoutOptions,
  LocaleOptions,
  PlayerOptions,
  playerIndexByValue,
  playerValueByIndex,
  RenderOptions,
  ScaleOptions,
  SearchViewOptions,
  ThemeOptions
} from '../constants/AppDefaults';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceBean } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, SettingsLabels, ThemePalette } from '../services/AppearanceService';
import { localServerService } from '../services/LocalServerService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';
import { errorMessage } from '../utils/ErrorUtil';

/**
 * 1:1 Android `SettingActivity` + `ModelSettingFragment` (`fragment_model.xml`) + `ApiDialog` (`dialog_api.xml`):
 * - Full-bleed `AppBackdrop`
 * - Top `[配置地址 | <url>] [历史图标]` bar
 * - Exact 2-column translucent glass tile grid matching `fragment_model.xml`
 * - Exact Android `ApiDialog` (Left QRCode + Right 4 inputs + 3 history icons),
 *   `SelectDialog`, `HomeIconDialog`, `BackupDialog`, `ResetDialog`, `AboutDialog`.
 */
@Entry
@Component
struct Settings {
  @State apiUrl: string = '';
  @State apiHistory: string[] = [];
  @State liveUrl: string = '';
  @State liveHistory: string[] = [];
  @State epgUrl: string = '';
  @State epgHistory: string[] = [];
  @State proxyServer: string = '';
  @State homeApi: string = '';
  @State sources: SourceBean[] = [];
  @State status: string = '';
  @State loading: boolean = false;

  // Settings values
  @State homeShowSource: boolean = true;
  @State homeDefaultShow: boolean = false;
  @State homeRec: number = 1;
  @State homeNum: number = 4;
  @State homeSearchPosition: boolean = true;
  @State homeMenuPosition: boolean = true;
  @State playScale: number = 0;
  @State playType: number = 1;
  @State playRender: number = 0;
  @State ijkCodec: string = '硬解码';
  @State ijkCachePlay: boolean = false;
  @State backgroundPlay: number = 0;
  @State showPreview: boolean = true;
  @State videoPurify: boolean = true;
  @State liveChannelReverse: boolean = false;
  @State liveCrossGroup: boolean = false;
  @State liveShowTime: boolean = false;
  @State liveShowNetSpeed: boolean = false;
  @State liveSkipPassword: boolean = false;
  @State liveConnectTimeout: number = 2;
  @State searchView: number = 1;
  @State fastSearchMode: boolean = false;
  @State homeLocale: number = 0;
  @State themeSelect: number = 0;
  @State dohUrl: number = 0;
  @State parseWebView: boolean = true;
  @State debugOpen: boolean = false;

  // Modals
  @State apiDialogVisible: boolean = false;
  @State draftApiUrl: string = '';
  @State draftLiveUrl: string = '';
  @State draftEpgUrl: string = '';
  @State draftProxyServer: string = '';

  @State historyModalVisible: boolean = false;
  @State historyModalTitle: string = '';
  @State historyModalKey: string = '';
  @State historyModalItems: string[] = [];

  @State sourceModalVisible: boolean = false;
  @State homeIconModalVisible: boolean = false;
  @State backupModalVisible: boolean = false;
  @State backupList: string[] = [];
  @State resetModalVisible: boolean = false;
  @State aboutModalVisible: boolean = false;

  @State pickVisible: boolean = false;
  @State pickTitle: string = '';
  @State pickOptions: string[] = [];
  @State pickSelected: number = 0;
  private pickAction: (index: number) => void = () => {};

  aboutToAppear(): void {
    this.initPage();
  }

  onBackPress(): boolean {
    if (this.historyModalVisible) {
      this.historyModalVisible = false;
      return true;
    }
    if (this.pickVisible) {
      this.pickVisible = false;
      return true;
    }
    if (this.apiDialogVisible) {
      this.apiDialogVisible = false;
      return true;
    }
    if (this.sourceModalVisible) {
      this.sourceModalVisible = false;
      return true;
    }
    if (this.homeIconModalVisible) {
      this.homeIconModalVisible = false;
      return true;
    }
    if (this.backupModalVisible) {
      this.backupModalVisible = false;
      return true;
    }
    if (this.resetModalVisible) {
      this.resetModalVisible = false;
      return true;
    }
    if (this.aboutModalVisible) {
      this.aboutModalVisible = false;
      return true;
    }
    return false;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.apiUrl = await settingsStore.get<string>(HawkConfig.API_URL, '');
    this.apiHistory = await settingsStore.get<string[]>(HawkConfig.API_HISTORY, []);
    this.liveUrl = await settingsStore.get<string>(HawkConfig.LIVE_URL, '');
    this.liveHistory = await settingsStore.get<string[]>(HawkConfig.LIVE_HISTORY, []);
    this.epgUrl = await settingsStore.get<string>(HawkConfig.EPG_URL, '');
    this.epgHistory = await settingsStore.get<string[]>(HawkConfig.EPG_HISTORY, []);
    this.proxyServer = await settingsStore.get<string>(HawkConfig.PROXY_SERVER, '');
    this.homeApi = await settingsStore.get<string>(HawkConfig.HOME_API, '');

    this.homeShowSource = await settingsStore.get<boolean>(HawkConfig.HOME_SHOW_SOURCE, true);
    this.homeDefaultShow = await settingsStore.get<boolean>(HawkConfig.HOME_DEFAULT_SHOW, false);
    this.homeRec = await settingsStore.get<number>(HawkConfig.HOME_REC, 1);
    this.homeNum = await settingsStore.get<number>(HawkConfig.HOME_NUM, 4);
    this.homeSearchPosition = await settingsStore.get<boolean>(HawkConfig.HOME_SEARCH_POSITION, true);
    this.homeMenuPosition = await settingsStore.get<boolean>(HawkConfig.HOME_MENU_POSITION, true);
    this.playScale = await settingsStore.get<number>(HawkConfig.PLAY_SCALE, 0);
    this.playType = await settingsStore.get<number>(HawkConfig.PLAY_TYPE, 1);
    this.playRender = await settingsStore.get<number>(HawkConfig.PLAY_RENDER, 0);
    this.ijkCodec = await settingsStore.get<string>(HawkConfig.IJK_CODEC, '硬解码');
    this.ijkCachePlay = await settingsStore.get<boolean>(HawkConfig.IJK_CACHE_PLAY, false);
    this.backgroundPlay = await settingsStore.get<number>(HawkConfig.BACKGROUND_PLAY_TYPE, 0);
    this.showPreview = await settingsStore.get<boolean>(HawkConfig.SHOW_PREVIEW, true);
    this.videoPurify = await settingsStore.get<boolean>(HawkConfig.VIDEO_PURIFY, true);
    this.liveChannelReverse = await settingsStore.get<boolean>(HawkConfig.LIVE_CHANNEL_REVERSE, false);
    this.liveCrossGroup = await settingsStore.get<boolean>(HawkConfig.LIVE_CROSS_GROUP, false);
    this.liveShowTime = await settingsStore.get<boolean>(HawkConfig.LIVE_SHOW_TIME, false);
    this.liveShowNetSpeed = await settingsStore.get<boolean>(HawkConfig.LIVE_SHOW_NET_SPEED, false);
    this.liveSkipPassword = await settingsStore.get<boolean>(HawkConfig.LIVE_SKIP_PASSWORD, false);
    this.liveConnectTimeout = await settingsStore.get<number>(HawkConfig.LIVE_CONNECT_TIMEOUT, 2);
    this.searchView = await settingsStore.get<number>(HawkConfig.SEARCH_VIEW, 1);
    this.fastSearchMode = await settingsStore.get<boolean>(HawkConfig.FAST_SEARCH_MODE, false);
    this.homeLocale = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.dohUrl = await settingsStore.get<number>(HawkConfig.DOH_URL, 0);
    this.parseWebView = await settingsStore.get<boolean>(HawkConfig.PARSE_WEBVIEW, true);
    this.debugOpen = await settingsStore.get<boolean>(HawkConfig.DEBUG_OPEN, false);
    this.backupList = settingsStore.listBackups();
    this.refreshSourcesFromState();
  }

  refreshSourcesFromState(): void {
    const map = apiConfigService.state.sourceBeanList;
    this.sources = Object.keys(map).map((k: string) => map[k]).filter((s: SourceBean) => s.hide === 0);
    if (apiConfigService.state.homeSource !== undefined) {
      this.homeApi = apiConfigService.state.homeSource.key;
    }
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): SettingsLabels {
    appearanceService.setLocale(this.homeLocale);
    return appearanceService.settingsLabels();
  }

  homeSourceName(): string {
    const found = this.sources.find((s: SourceBean) => s.key === this.homeApi);
    if (found !== undefined) {
      return found.name;
    }
    return apiConfigService.state.homeSource?.name || '未选择';
  }

  optionLabel(options: string[], index: number): string {
    return index >= 0 && index < options.length ? options[index] : (options[0] || '');
  }

  openApiDialog(): void {
    this.draftApiUrl = this.apiUrl;
    this.draftLiveUrl = this.liveUrl;
    this.draftEpgUrl = this.epgUrl;
    this.draftProxyServer = this.proxyServer;
    this.apiDialogVisible = true;
  }

  async appendHistory(key: string, current: string[], value: string): Promise<string[]> {
    const trimmed = value.trim();
    if (trimmed.length === 0) {
      return current;
    }
    const next = [trimmed].concat(current.filter((item: string) => item !== trimmed)).slice(0, 20);
    await settingsStore.put(key, next);
    return next;
  }

  async submitApiDialog(): Promise<void> {
    this.apiDialogVisible = false;
    this.apiUrl = this.draftApiUrl.trim();
    this.liveUrl = this.draftLiveUrl.trim();
    this.epgUrl = this.draftEpgUrl.trim();
    this.proxyServer = this.draftProxyServer.trim();

    await settingsStore.put(HawkConfig.API_URL, this.apiUrl);
    await settingsStore.put(HawkConfig.LIVE_URL, this.liveUrl);
    await settingsStore.put(HawkConfig.EPG_URL, this.epgUrl);
    await settingsStore.put(HawkConfig.PROXY_SERVER, this.proxyServer);

    this.apiHistory = await this.appendHistory(HawkConfig.API_HISTORY, this.apiHistory, this.apiUrl);
    this.liveHistory = await this.appendHistory(HawkConfig.LIVE_HISTORY, this.liveHistory, this.liveUrl);
    this.epgHistory = await this.appendHistory(HawkConfig.EPG_HISTORY, this.epgHistory, this.epgUrl);

    if (this.apiUrl.length > 0) {
      this.loading = true;
      this.status = '正在加载数据源配置...';
      try {
        await apiConfigService.loadConfig(this.apiUrl, false);
        this.refreshSourcesFromState();
        this.status = `已加载 ${this.sources.length} 个数据源`;
        promptAction.showToast({ message: this.status });
      } catch (error) {
        this.status = `加载失败：${errorMessage(error)}`;
        promptAction.showToast({ message: this.status });
      } finally {
        this.loading = false;
      }
    } else {
      promptAction.showToast({ message: '已保存配置' });
    }
  }

  openHistoryModal(title: string, key: string, items: string[]): void {
    this.historyModalTitle = title;
    this.historyModalKey = key;
    this.historyModalItems = items.slice();
    this.historyModalVisible = true;
  }

  async selectHistoryItem(val: string): Promise<void> {
    this.historyModalVisible = false;
    if (this.historyModalKey === HawkConfig.API_HISTORY) {
      this.draftApiUrl = val;
      if (!this.apiDialogVisible) {
        this.apiUrl = val;
        await settingsStore.put(HawkConfig.API_URL, val);
        this.loading = true;
        try {
          await apiConfigService.loadConfig(val, false);
          this.refreshSourcesFromState();
          promptAction.showToast({ message: `已切换配置 (${this.sources.length} 源)` });
        } catch (error) {
          promptAction.showToast({ message: `加载失败：${errorMessage(error)}` });
        } finally {
          this.loading = false;
        }
      }
    } else if (this.historyModalKey === HawkConfig.LIVE_HISTORY) {
      this.draftLiveUrl = val;
    } else if (this.historyModalKey === HawkConfig.EPG_HISTORY) {
      this.draftEpgUrl = val;
    }
  }

  async deleteHistoryItem(val: string): Promise<void> {
    const next = this.historyModalItems.filter((item: string) => item !== val);
    this.historyModalItems = next;
    await settingsStore.put(this.historyModalKey, next);
    if (this.historyModalKey === HawkConfig.API_HISTORY) {
      this.apiHistory = next;
    } else if (this.historyModalKey === HawkConfig.LIVE_HISTORY) {
      this.liveHistory = next;
    } else if (this.historyModalKey === HawkConfig.EPG_HISTORY) {
      this.epgHistory = next;
    }
  }

  showPicker(title: string, options: string[], selected: number, apply: (idx: number) => void): void {
    this.pickTitle = title;
    this.pickOptions = options;
    this.pickSelected = selected >= 0 && selected < options.length ? selected : 0;
    this.pickAction = apply;
    this.pickVisible = true;
  }

  async resetAllConfirmed(): Promise<void> {
    this.resetModalVisible = false;
    await settingsStore.clearAll();
    settingsStore.clearAllAppFiles();
    vodDataStore.deleteVodRecordAll();
    vodDataStore.deleteVodCollectAll();
    vodDataStore.clearSearchKeywords();
    apiConfigService.resetState();
    await this.initPage();
    promptAction.showToast({ message: '已重置全部应用数据' });
  }

  @Builder
  settingTile(label: string, value: string, onTap: () => void) {
    Row() {
      Text(label)
        .fontSize(15)
        .fontColor('#F2FFFFFF')
        .maxLines(1)
      Blank()
      if (value.length > 0) {
        Text(value)
          .fontSize(14)
          .fontColor('#E6FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 8 })
      }
      Text('>')
        .fontSize(14)
        .fontColor('#CCFFFFFF')
        .margin({ left: 6 })
    }
    .height(44)
    .layoutWeight(1)
    .padding({ left: 14, right: 14 })
    .backgroundColor('#99222224')
    .borderRadius(6)
    .alignItems(VerticalAlign.Center)
    .focusable(true)
    .onClick(() => onTap())
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        // --- Android `fragment_model.xml` Header: Red accent bar + 设置 ---
        Row({ space: 8 }) {
          Row().width(3.5).height(22).backgroundColor(this.theme().primary).borderRadius(2)
          Text(this.labels().title)
            .fontSize(22).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          Blank()
          if (this.status.length > 0) {
            Text(this.status).fontSize(12).fontColor('#CCFFFFFF').maxLines(1)
          }
        }
        .width('100%')
        .padding({ left: 28, right: 28, top: 14, bottom: 10 })
        .alignItems(VerticalAlign.Center)

        // --- Scrollable 2-Column Android Tile Grid (`fragment_model.xml`) ---
        Scroll() {
          Column({ space: 8 }) {
            // Row 0: Config URL (`llApi`, right-aligned URL) + History Icon (`llApiHistory`)
            Row({ space: 8 }) {
              Row() {
                Text('配置地址').fontSize(15).fontColor('#F2FFFFFF').margin({ right: 16 })
                Text(this.apiUrl.length > 0 ? this.apiUrl : '点击输入数据源 / 直播 / EPG / 代理地址')
                  .fontSize(14)
                  .fontColor(this.apiUrl.length > 0 ? '#F2FFFFFF' : '#80FFFFFF')
                  .textAlign(TextAlign.End)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .height(44).layoutWeight(1).padding({ left: 14, right: 16 })
              .backgroundColor('#99222224').borderRadius(6).alignItems(VerticalAlign.Center)
              .focusable(true)
              .onClick(() => this.openApiDialog())

              Row() {
                Image($r('app.media.hm_history')).width(22).height(22).fillColor('#FFFFFF')
              }
              .width(46).height(44).justifyContent(FlexAlign.Center)
              .backgroundColor('#99222224').borderRadius(6)
              .focusable(true)
              .onClick(() => this.openHistoryModal('数据源历史', HawkConfig.API_HISTORY, this.apiHistory))
            }.width('100%')

            // Section Headers side-by-side: 首页 | 播放器 (theme-accent icons!)
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                Image($r('app.media.set_hm')).width(22).height(22).fillColor(this.theme().primary)
                Text('首页').fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              }.layoutWeight(1).padding({ top: 6, bottom: 2 }).alignItems(VerticalAlign.Center)

              Row({ space: 8 }) {
                Image($r('app.media.set_play')).width(22).height(22).fillColor(this.theme().primary)
                Text('播放器').fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              }.layoutWeight(1).padding({ top: 6, bottom: 2 }).alignItems(VerticalAlign.Center)
            }.width('100%')

            // Row 1: 数据源 | 窗口预览
            Row({ space: 12 }) {
              this.settingTile('数据源', this.homeSourceName(), () => {
                if (this.sources.length === 0) {
                  promptAction.showToast({ message: '请先加载数据源配置' });
                } else {
                  this.sourceModalVisible = true;
                }
              })
              this.settingTile('窗口预览', this.showPreview ? '开启' : '关闭', async () => {
                this.showPreview = !this.showPreview;
                await settingsStore.put(HawkConfig.SHOW_PREVIEW, this.showPreview);
              })
            }.width('100%')

            // Row 2: [数据源显示 | 按钮位置] | [画面缩放 | 后台]
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                this.settingTile('数据源显示', this.homeShowSource ? '开启' : '关闭', async () => {
                  this.homeShowSource = !this.homeShowSource;
                  await settingsStore.put(HawkConfig.HOME_SHOW_SOURCE, this.homeShowSource);
                })
                this.settingTile('按钮位置', '', () => this.homeIconModalVisible = true)
              }.layoutWeight(1)

              Row({ space: 8 }) {
                this.settingTile('画面缩放', this.optionLabel(ScaleOptions, this.playScale), () => {
                  this.showPicker('画面缩放', ScaleOptions, this.playScale, async (idx: number) => {
                    this.playScale = idx;
                    await settingsStore.put(HawkConfig.PLAY_SCALE, idx);
                  });
                })
                this.settingTile('后台', this.optionLabel(BackgroundPlayOptions, this.backgroundPlay), () => {
                  this.showPicker('后台播放', BackgroundPlayOptions, this.backgroundPlay, async (idx: number) => {
                    this.backgroundPlay = idx;
                    await settingsStore.put(HawkConfig.BACKGROUND_PLAY_TYPE, idx);
                  });
                })
              }.layoutWeight(1)
            }.width('100%')

            // Row 3: [推荐 | 历史条数] | [播放器 | IJK解码]
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                this.settingTile('推荐', this.optionLabel(HomeRecOptions, this.homeRec), () => {
                  this.showPicker('首页推荐', HomeRecOptions, this.homeRec, async (idx: number) => {
                    this.homeRec = idx;
                    await settingsStore.put(HawkConfig.HOME_REC, idx);
                  });
                })
                this.settingTile('历史条数', `${HomeNumValues[this.homeNum] || 100}条`, () => {
                  this.showPicker('历史条数', HomeNumValues.map((n: number) => `${n}条`), this.homeNum, async (idx: number) => {
                    this.homeNum = idx;
                    await settingsStore.put(HawkConfig.HOME_NUM, idx);
                  });
                })
              }.layoutWeight(1)

              Row({ space: 8 }) {
                this.settingTile('播放器', this.optionLabel(PlayerOptions, playerIndexByValue(this.playType)), () => {
                  this.showPicker('播放器', PlayerOptions, playerIndexByValue(this.playType), async (idx: number) => {
                    this.playType = playerValueByIndex(idx);
                    await settingsStore.put(HawkConfig.PLAY_TYPE, this.playType);
                  });
                })
                this.settingTile('IJK解码', this.ijkCodec, () => {
                  this.showPicker('IJK解码', IjkCodecOptions, IjkCodecOptions.indexOf(this.ijkCodec), async (idx: number) => {
                    this.ijkCodec = IjkCodecOptions[idx];
                    await settingsStore.put(HawkConfig.IJK_CODEC, this.ijkCodec);
                  });
                })
              }.layoutWeight(1)
            }.width('100%')

            // Row 4: [启动时进直播] | [广告过滤 | IJK缓存]
            Row({ space: 12 }) {
              this.settingTile('启动时进直播', this.homeDefaultShow ? '开启' : '关闭', async () => {
                this.homeDefaultShow = !this.homeDefaultShow;
                await settingsStore.put(HawkConfig.HOME_DEFAULT_SHOW, this.homeDefaultShow);
              })

              Row({ space: 8 }) {
                this.settingTile('广告过滤', this.videoPurify ? '开启' : '关闭', async () => {
                  this.videoPurify = !this.videoPurify;
                  await settingsStore.put(HawkConfig.VIDEO_PURIFY, this.videoPurify);
                })
                this.settingTile('IJK缓存', this.ijkCachePlay ? '开启' : '关闭', async () => {
                  this.ijkCachePlay = !this.ijkCachePlay;
                  await settingsStore.put(HawkConfig.IJK_CACHE_PLAY, this.ijkCachePlay);
                })
              }.layoutWeight(1)
            }.width('100%')

            // Section Header: 系统 (theme-accent icon!)
            Row({ space: 8 }) {
              Image($r('app.media.set_setting')).width(22).height(22).fillColor(this.theme().primary)
              Text('系统').fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            }.width('100%').padding({ top: 8, bottom: 2 }).alignItems(VerticalAlign.Center)

            // Row 5: [语言 | 主题] | [换张壁纸 | 重置壁纸]
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                this.settingTile('语言', this.optionLabel(LocaleOptions, this.homeLocale), () => {
                  this.showPicker('界面语言', LocaleOptions, this.homeLocale, async (idx: number) => {
                    this.homeLocale = idx;
                    appearanceService.setLocale(idx);
                    await settingsStore.put(HawkConfig.HOME_LOCALE, idx);
                  });
                })
                this.settingTile('主题', this.optionLabel(ThemeOptions, this.themeSelect), () => {
                  this.showPicker('主题颜色', ThemeOptions, this.themeSelect, async (idx: number) => {
                    this.themeSelect = idx;
                    appearanceService.setTheme(idx);
                    await settingsStore.put(HawkConfig.THEME_SELECT, idx);
                  });
                })
              }.layoutWeight(1)

              Row({ space: 8 }) {
                this.settingTile('换张壁纸', '', async () => {
                  const base = apiConfigService.state.wallpaper;
                  if (base.length > 0) {
                    const sep = base.includes('?') ? '&' : '?';
                    await settingsStore.put(HawkConfig.PIC_IN, `${base}${sep}_t=${Date.now()}`);
                    promptAction.showToast({ message: '已刷新壁纸' });
                  } else {
                    promptAction.showToast({ message: '当前配置未提供壁纸地址' });
                  }
                })
                this.settingTile('重置壁纸', '', async () => {
                  await settingsStore.put(HawkConfig.PIC_IN, '');
                  promptAction.showToast({ message: '已恢复默认壁纸' });
                })
              }.layoutWeight(1)
            }.width('100%')

            // Row 6: [渲染方式] | [搜索展示]
            Row({ space: 12 }) {
              this.settingTile('渲染方式', this.optionLabel(RenderOptions, this.playRender), () => {
                this.showPicker('渲染方式', RenderOptions, this.playRender, async (idx: number) => {
                  this.playRender = idx;
                  await settingsStore.put(HawkConfig.PLAY_RENDER, idx);
                });
              })
              this.settingTile('搜索展示', this.optionLabel(SearchViewOptions, this.searchView), () => {
                this.showPicker('搜索展示', SearchViewOptions, this.searchView, async (idx: number) => {
                  this.searchView = idx;
                  await settingsStore.put(HawkConfig.SEARCH_VIEW, idx);
                });
              })
            }.width('100%')

            // Row 7: [嗅探内核] | [安全DNS]
            Row({ space: 12 }) {
              this.settingTile('嗅探内核', this.parseWebView ? '系统自带' : '关闭', async () => {
                this.parseWebView = !this.parseWebView;
                await settingsStore.put(HawkConfig.PARSE_WEBVIEW, this.parseWebView);
              })
              this.settingTile('安全DNS', this.optionLabel(DnsOptions, this.dohUrl), () => {
                this.showPicker('安全 DNS (DoH)', DnsOptions, this.dohUrl, async (idx: number) => {
                  this.dohUrl = idx;
                  await settingsStore.put(HawkConfig.DOH_URL, idx);
                });
              })
            }.width('100%')

            // Row 8: [备份还原 | 重置] | [快速搜索 | 关于]
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                this.settingTile('备份还原', '', () => {
                  this.backupList = settingsStore.listBackups();
                  this.backupModalVisible = true;
                })
                this.settingTile('重置', '', () => this.resetModalVisible = true)
              }.layoutWeight(1)

              Row({ space: 8 }) {
                this.settingTile('快速搜索', this.fastSearchMode ? '开启' : '关闭', async () => {
                  this.fastSearchMode = !this.fastSearchMode;
                  await settingsStore.put(HawkConfig.FAST_SEARCH_MODE, this.fastSearchMode);
                })
                this.settingTile('关于', '', () => this.aboutModalVisible = true)
              }.layoutWeight(1)
            }.width('100%')

            // Row 9: Live & Debug settings
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                this.settingTile('换台反转', this.liveChannelReverse ? '开启' : '关闭', async () => {
                  this.liveChannelReverse = !this.liveChannelReverse;
                  await settingsStore.put(HawkConfig.LIVE_CHANNEL_REVERSE, this.liveChannelReverse);
                })
                this.settingTile('跨分组换台', this.liveCrossGroup ? '开启' : '关闭', async () => {
                  this.liveCrossGroup = !this.liveCrossGroup;
                  await settingsStore.put(HawkConfig.LIVE_CROSS_GROUP, this.liveCrossGroup);
                })
              }.layoutWeight(1)

              Row({ space: 8 }) {
                this.settingTile('超时换源', this.optionLabel(LiveTimeoutOptions, this.liveConnectTimeout), () => {
                  this.showPicker('直播超时换源', LiveTimeoutOptions, this.liveConnectTimeout, async (idx: number) => {
                    this.liveConnectTimeout = idx;
                    await settingsStore.put(HawkConfig.LIVE_CONNECT_TIMEOUT, idx);
                  });
                })
                this.settingTile('调试模式', this.debugOpen ? '开启' : '关闭', async () => {
                  this.debugOpen = !this.debugOpen;
                  await settingsStore.put(HawkConfig.DEBUG_OPEN, this.debugOpen);
                })
              }.layoutWeight(1)
            }.width('100%')

            // Row 10: Live indicators & data cleanup
            Row({ space: 12 }) {
              Row({ space: 8 }) {
                this.settingTile('直播时间', this.liveShowTime ? '开启' : '关闭', async () => {
                  this.liveShowTime = !this.liveShowTime;
                  await settingsStore.put(HawkConfig.LIVE_SHOW_TIME, this.liveShowTime);
                })
                this.settingTile('跳过加密', this.liveSkipPassword ? '开启' : '关闭', async () => {
                  this.liveSkipPassword = !this.liveSkipPassword;
                  await settingsStore.put(HawkConfig.LIVE_SKIP_PASSWORD, this.liveSkipPassword);
                })
              }.layoutWeight(1)

              Row({ space: 8 }) {
                this.settingTile('清观看历史', '', () => {
                  vodDataStore.deleteVodRecordAll();
                  promptAction.showToast({ message: '已清空观看历史' });
                })
                this.settingTile('清搜索历史', '', () => {
                  vodDataStore.clearSearchKeywords();
                  promptAction.showToast({ message: '已清空搜索历史' });
                })
              }.layoutWeight(1)
            }.width('100%')
          }
          .padding({ left: 28, right: 28, bottom: 20 })
        }
        .layoutWeight(1)
        .width('100%')
      }
      .width('100%')
      .height('100%')

      // --- Modal 1: Exact Android `ApiDialog` (`dialog_api.xml`) ---
      if (this.apiDialogVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.apiDialogVisible = false)

          Row({ space: 16 }) {
            // Left: QRCode for phone push
            Column({ space: 8 }) {
              Column() {
                QRCode(localServerService.getLanUrl())
                  .width(152).height(152).color('#000000').backgroundColor('#FFFFFF')
              }.padding(8).backgroundColor('#FFFFFF').borderRadius(8)
              Text(localServerService.getLanUrl())
                .fontSize(11).fontColor('#E6FFFFFF').textAlign(TextAlign.Center)
            }
            .width(176).justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)

            // Right: 4 inputs + 3 history icons + actions
            Column({ space: 8 }) {
              Text('配置数据源与直播地址（支持手机扫码推送）')
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')

              Row({ space: 6 }) {
                TextInput({ text: this.draftApiUrl, placeholder: '1. 请输入数据源地址' })
                  .height(38).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                  .backgroundColor('#66000000').borderRadius(6)
                  .onChange((v: string) => this.draftApiUrl = v)
                Row() { Image($r('app.media.hm_history')).width(18).height(18).fillColor('#FFFFFF') }
                  .width(42).height(38).justifyContent(FlexAlign.Center).backgroundColor('#803D3D3D').borderRadius(6)
                  .onClick(() => this.openHistoryModal('数据源历史', HawkConfig.API_HISTORY, this.apiHistory))
              }.width('100%')

              Row({ space: 6 }) {
                TextInput({ text: this.draftLiveUrl, placeholder: '2. 请输入直播源地址 (可选)' })
                  .height(38).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                  .backgroundColor('#66000000').borderRadius(6)
                  .onChange((v: string) => this.draftLiveUrl = v)
                Row() { Image($r('app.media.hm_history')).width(18).height(18).fillColor('#FFFFFF') }
                  .width(42).height(38).justifyContent(FlexAlign.Center).backgroundColor('#803D3D3D').borderRadius(6)
                  .onClick(() => this.openHistoryModal('直播源历史', HawkConfig.LIVE_HISTORY, this.liveHistory))
              }.width('100%')

              Row({ space: 6 }) {
                TextInput({ text: this.draftEpgUrl, placeholder: '3. 请输入直播 EPG 地址 (可选)' })
                  .height(38).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                  .backgroundColor('#66000000').borderRadius(6)
                  .onChange((v: string) => this.draftEpgUrl = v)
                Row() { Image($r('app.media.hm_history')).width(18).height(18).fillColor('#FFFFFF') }
                  .width(42).height(38).justifyContent(FlexAlign.Center).backgroundColor('#803D3D3D').borderRadius(6)
                  .onClick(() => this.openHistoryModal('EPG 历史', HawkConfig.EPG_HISTORY, this.epgHistory))
              }.width('100%')

              TextInput({ text: this.draftProxyServer, placeholder: '4. 代理服务器 host:port (可选)' })
                .height(38).width('100%').fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(6)
                .onChange((v: string) => this.draftProxyServer = v)

              Row({ space: 10 }) {
                Button('清配置缓存')
                  .height(36).layoutWeight(1).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                  .onClick(() => {
                    apiConfigService.clearConfigCache(this.apiUrl);
                    promptAction.showToast({ message: '已清除配置缓存' });
                  })
                Button('取消')
                  .height(36).width(76).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                  .onClick(() => this.apiDialogVisible = false)
                Button('确定')
                  .height(36).width(96).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                  .onClick(() => this.submitApiDialog())
              }.width('100%').margin({ top: 4 })
            }
            .layoutWeight(1)
          }
          .width('82%').padding(20)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 2: Generic Option Picker (`dialog_select.xml`) ---
      if (this.pickVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.pickVisible = false)
          Column({ space: 10 }) {
            Text(this.pickTitle).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            List({ space: 6 }) {
              ForEach(this.pickOptions, (opt: string, idx: number) => {
                ListItem() {
                  Text(opt)
                    .width('100%').height(38).fontSize(14).fontColor('#FFFFFF').textAlign(TextAlign.Center)
                    .backgroundColor(this.pickSelected === idx ? this.theme().primary70 : '#803D3D3D')
                    .borderRadius(8)
                    .border(this.pickSelected === idx ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
                    .onClick(() => {
                      this.pickVisible = false;
                      this.pickAction(idx);
                    })
                }
              }, (opt: string, idx: number) => `${opt}_${idx}`)
            }.width('100%').constraintSize({ maxHeight: 240 })
          }
          .width('44%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 3: Home Source Selector ---
      if (this.sourceModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.sourceModalVisible = false)
          Column({ space: 10 }) {
            Text(`选择首页数据源 (${this.sources.length})`).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            Grid() {
              ForEach(this.sources, (s: SourceBean) => {
                GridItem() {
                  Text(s.name)
                    .width('100%').height(36).fontSize(13).fontColor('#FFFFFF').textAlign(TextAlign.Center)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).padding({ left: 8, right: 8 })
                    .backgroundColor(s.key === this.homeApi ? this.theme().primary70 : '#803D3D3D')
                    .borderRadius(8)
                    .border(s.key === this.homeApi ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
                    .onClick(async () => {
                      await apiConfigService.setHomeSource(s);
                      this.homeApi = s.key;
                      this.sourceModalVisible = false;
                      promptAction.showToast({ message: `已切换首页源：${s.name}` });
                    })
                }
              }, (s: SourceBean) => s.key)
            }.columnsTemplate('1fr 1fr 1fr').columnsGap(8).rowsGap(8).width('100%').layoutWeight(1)
          }
          .width('70%').height('74%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 4: URL History List (`dialog_api_history.xml`) ---
      if (this.historyModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.historyModalVisible = false)
          Column({ space: 10 }) {
            Text(this.historyModalTitle).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            if (this.historyModalItems.length === 0) {
              Text('暂无历史记录').fontSize(13).fontColor('#99FFFFFF').padding(20)
            } else {
              List({ space: 6 }) {
                ForEach(this.historyModalItems, (item: string) => {
                  ListItem() {
                    Row({ space: 8 }) {
                      Text(item).fontSize(13).fontColor('#FFFFFF').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                        .onClick(() => this.selectHistoryItem(item))
                      Image($r('app.media.icon_delete')).width(18).height(18).fillColor('#FCA5A5')
                        .onClick(() => this.deleteHistoryItem(item))
                    }
                    .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 })
                    .backgroundColor('#803D3D3D').borderRadius(6)
                  }
                }, (item: string) => item)
              }.width('100%').constraintSize({ maxHeight: 240 })
            }
          }
          .width('64%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 5: Home Icon Position (`dialog_homeoption.xml`) ---
      if (this.homeIconModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.homeIconModalVisible = false)
          Column({ space: 12 }) {
            Text('首页图标位置').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            Row() {
              Text('搜索按钮位置').fontSize(14).fontColor('#FFFFFF').layoutWeight(1)
              Button(this.homeSearchPosition ? '顶部栏' : '功能栏')
                .height(34).backgroundColor(this.theme().primary70).fontColor('#FFFFFF')
                .onClick(async () => {
                  this.homeSearchPosition = !this.homeSearchPosition;
                  await settingsStore.put(HawkConfig.HOME_SEARCH_POSITION, this.homeSearchPosition);
                })
            }.width('100%')
            Row() {
              Text('设置按钮位置').fontSize(14).fontColor('#FFFFFF').layoutWeight(1)
              Button(this.homeMenuPosition ? '顶部栏' : '功能栏')
                .height(34).backgroundColor(this.theme().primary70).fontColor('#FFFFFF')
                .onClick(async () => {
                  this.homeMenuPosition = !this.homeMenuPosition;
                  await settingsStore.put(HawkConfig.HOME_MENU_POSITION, this.homeMenuPosition);
                })
            }.width('100%')
            Button('完成').height(36).width('100%').backgroundColor('#803D3D3D').fontColor('#FFFFFF')
              .onClick(() => this.homeIconModalVisible = false)
          }
          .width('44%').padding(20)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 6: Backup & Restore (`dialog_backup.xml`) ---
      if (this.backupModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.backupModalVisible = false)
          Column({ space: 10 }) {
            Row() {
              Text('数据备份与还原').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').layoutWeight(1)
              Button('立即备份').height(32).fontSize(12).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(async () => {
                  const name = await settingsStore.createBackup();
                  this.backupList = settingsStore.listBackups();
                  promptAction.showToast({ message: name.length > 0 ? `已创建备份 ${name}` : '备份失败' });
                })
            }.width('100%')
            List({ space: 6 }) {
              ForEach(this.backupList, (b: string) => {
                ListItem() {
                  Row({ space: 8 }) {
                    Text(b).fontSize(13).fontColor('#FFFFFF').layoutWeight(1).maxLines(1)
                    Button('还原').height(28).fontSize(12).backgroundColor(this.theme().primary70).fontColor('#FFFFFF')
                      .onClick(async () => {
                        const ok = await settingsStore.restoreBackup(b);
                        if (ok) {
                          apiConfigService.resetState();
                          this.backupModalVisible = false;
                          await this.initPage();
                          promptAction.showToast({ message: '备份已还原' });
                        }
                      })
                    Button('删除').height(28).fontSize(12).backgroundColor('#803D3D3D').fontColor('#FCA5A5')
                      .onClick(() => {
                        settingsStore.deleteBackup(b);
                        this.backupList = settingsStore.listBackups();
                      })
                  }.width('100%').padding(8).backgroundColor('#803D3D3D').borderRadius(6)
                }
              }, (b: string) => b)
            }.width('100%').constraintSize({ maxHeight: 210 })
          }
          .width('62%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 7: Reset Confirm (`dialog_reset.xml`) ---
      if (this.resetModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.resetModalVisible = false)
          Column({ space: 14 }) {
            Text('重置应用').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            Text('将清空全部配置、历史、收藏、缓存与设置并恢复默认值，是否继续？').fontSize(13).fontColor('#CCFFFFFF')
            Row({ space: 10 }) {
              Button('取消').height(36).layoutWeight(1).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.resetModalVisible = false)
              Button('确认重置').height(36).layoutWeight(1).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(() => this.resetAllConfirmed())
            }.width('100%')
          }
          .width('44%').padding(20)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 8: About (`dialog_about.xml`) ---
      if (this.aboutModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.aboutModalVisible = false)
          Column({ space: 10 }) {
            Image($r('app.media.app_icon')).width(56).height(56).borderRadius(12)
            Text('TVBox HarmonyOS').fontSize(18).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            Text('1:1 复刻 Android takagen99/Box').fontSize(13).fontColor('#CCFFFFFF')
            Text(`QuickJS C++ NAPI JS 爬虫引擎 · 远程控制 ${localServerService.getLanUrl()}`)
              .fontSize(12).fontColor('#99FFFFFF').textAlign(TextAlign.Center)
            Button('关闭').height(34).width(120).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
              .onClick(() => this.aboutModalVisible = false)
          }
          .width('48%').padding(22).alignItems(HorizontalAlign.Center)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }
}
