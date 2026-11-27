import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import connection from '@ohos.net.connection';
import { HawkConfig } from '../constants/HawkConfig';
import { HomeNumValues, HomeRecOptions } from '../constants/AppDefaults';
import { MovieSort, SourceBean, VodInfo } from '../models/TvBoxModels';
import { vodDataStore } from '../services/VodDataStore';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, HomeLabels, ThemePalette } from '../services/AppearanceService';
import { HttpClient } from '../services/HttpClient';
import { localServerService, RemoteActionEvent } from '../services/LocalServerService';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { asArray, asRecord, safeString } from '../utils/JsonUtil';
import { errorMessage } from '../utils/ErrorUtil';

interface HomeAction {
  key: string;
  title: string;
  icon: string;
  page: string;
  accentBg: string;
  accentFg: string;
}

@Entry
@Component
struct Home {
  @State sourceName: string = '';
  @State statusText: string = '';
  @State contentStatus: string = '';
  @State contentLoading: boolean = false;
  @State sourceCount: number = 0;
  @State sources: SourceBean[] = [];
  @State categories: MovieSort[] = [];
  @State recommendations: VodInfo[] = [];
  @State homeRec: number = 1;
  @State showSource: boolean = true;
  @State themeSelect: number = 0;
  @State homeLocale: number = 0;
  @State homeSearchPosition: boolean = false;
  @State homeMenuPosition: boolean = true;
  @State homeRecStyle: boolean = true;
  @State fastSearchMode: boolean = false;
  @State wallpaperUrl: string = '';
  @State currentClock: string = '';
  @State networkOnline: boolean = true;
  @State showSiteDialog: boolean = false;
  @State tipVisible: boolean = false;
  @State tipMessage: string = '';
  @State hotVodDelete: boolean = false;

  private readonly httpClient: HttpClient = new HttpClient();
  private clockTimer: number = -1;
  private lastBackPressMs: number = 0;
  private loadedApiUrl: string = '';
  private loadedHomeKey: string = '';
  private launchedLiveOnce: boolean = false;
  private initialized: boolean = false;
  private remoteListener: (event: RemoteActionEvent) => void = (event: RemoteActionEvent) => {
    this.handleRemoteAction(event);
  };

  aboutToAppear(): void {
    this.updateClock();
    this.updateNetworkStatus();
    this.clockTimer = setInterval(() => {
      this.updateClock();
    }, 1000);
    localServerService.addActionListener(this.remoteListener);
    this.initPage();
  }

  aboutToDisappear(): void {
    localServerService.removeActionListener(this.remoteListener);
    if (this.clockTimer !== -1) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
  }

  private async handleRemoteAction(event: RemoteActionEvent): Promise<void> {
    if (event.action === 'search' && event.word.length > 0) {
      router.pushUrl({
        url: this.fastSearchMode ? 'pages/FastSearch' : 'pages/Search',
        params: { keyword: event.word }
      });
    } else if (event.action === 'push' && event.url.length > 0) {
      if (apiConfigService.state.sourceBeanList['push_agent'] !== undefined) {
        router.pushUrl({
          url: 'pages/Detail',
          params: { sourceKey: 'push_agent', vodId: event.url }
        });
      } else {
        router.pushUrl({
          url: 'pages/Play',
          params: { sourceKey: '', vodId: event.url, playFlag: 'push', playIndex: '0', playUrl: event.url, rawUrl: event.url, episodeName: '远程推送' }
        });
      }
    } else if (event.action === 'mirror' && event.id.length > 0 && event.sourceKey.length > 0) {
      router.pushUrl({
        url: 'pages/Detail',
        params: { sourceKey: event.sourceKey, vodId: event.id }
      });
    } else if (event.action === 'api' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.API_URL, event.url);
      promptAction.showToast({ message: '收到远程配置地址，正在加载...' });
      await this.ensureConfigLoaded(false);
    } else if (event.action === 'live' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.LIVE_URL, event.url);
      promptAction.showToast({ message: '已更新远程直播地址' });
    } else if (event.action === 'epg' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.EPG_URL, event.url);
      promptAction.showToast({ message: '已更新远程 EPG 地址' });
    } else if (event.action === 'proxys' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.PROXY_SERVER, event.url);
      promptAction.showToast({ message: '已更新远程代理设置' });
    }
  }

  onPageShow(): void {
    this.updateNetworkStatus();
    if (!this.initialized) {
      return;
    }
    this.syncOnResume();
  }

  onBackPress(): boolean {
    if (this.showSiteDialog) {
      this.showSiteDialog = false;
      return true;
    }
    if (this.tipVisible) {
      this.tipVisible = false;
      return true;
    }
    if (this.hotVodDelete) {
      this.hotVodDelete = false;
      return true;
    }
    const now = Date.now();
    if (now - this.lastBackPressMs > 2000) {
      this.lastBackPressMs = now;
      promptAction.showToast({
        message: this.homeLocale === 1 ? 'Press back again to exit' : '再按一次退出应用'
      });
      return true;
    }
    return false;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    localServerService.start();
    await this.readPreferences();
    await this.ensureConfigLoaded(true);
    this.initialized = true;
    // Android `HOME_DEFAULT_SHOW`: jump to Live once after config init.
    if (!this.launchedLiveOnce && await settingsStore.get<boolean>(HawkConfig.HOME_DEFAULT_SHOW, false)) {
      this.launchedLiveOnce = true;
      router.pushUrl({ url: 'pages/Live' });
    }
  }

  private async syncOnResume(): Promise<void> {
    const prevRec = this.homeRec;
    await this.readPreferences();
    const apiUrl = await settingsStore.get<string>(HawkConfig.API_URL, '');
    const currentHomeKey = apiConfigService.state.homeSource?.key || '';
    if (apiUrl !== this.loadedApiUrl) {
      await this.ensureConfigLoaded(true);
      return;
    }
    this.refreshConfigSummary();
    if (currentHomeKey !== this.loadedHomeKey || prevRec !== this.homeRec) {
      await this.loadHomeContent();
    } else if (this.homeRec === 2) {
      await this.loadWatchHistoryRecommendations();
    }
  }

  private async readPreferences(): Promise<void> {
    this.homeRec = await settingsStore.get<number>(HawkConfig.HOME_REC, 1);
    this.showSource = await settingsStore.get<boolean>(HawkConfig.HOME_SHOW_SOURCE, true);
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.homeLocale = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.homeSearchPosition = await settingsStore.get<boolean>(HawkConfig.HOME_SEARCH_POSITION, false);
    this.homeMenuPosition = await settingsStore.get<boolean>(HawkConfig.HOME_MENU_POSITION, true);
    this.homeRecStyle = await settingsStore.get<boolean>(HawkConfig.HOME_REC_STYLE, true);
    this.fastSearchMode = await settingsStore.get<boolean>(HawkConfig.FAST_SEARCH_MODE, false);
    appearanceService.setTheme(this.themeSelect);
    appearanceService.setLocale(this.homeLocale);
  }

  private async ensureConfigLoaded(useCache: boolean): Promise<void> {
    const apiUrl = await settingsStore.get<string>(HawkConfig.API_URL, '');
    this.loadedApiUrl = apiUrl;
    if (apiUrl.length > 0 && (!useCache || Object.keys(apiConfigService.state.sourceBeanList).length === 0)) {
      try {
        this.statusText = this.labels().loadingConfig;
        await apiConfigService.loadConfigFromSettings(useCache);
        this.tipVisible = false;
      } catch (error) {
        const msg = errorMessage(error as Error);
        this.statusText = `${this.labels().configLoadFailedPrefix}${msg}`;
        this.tipMessage = this.statusText;
        this.tipVisible = true;
      }
    }
    this.refreshConfigSummary();
    await this.loadHomeContent();
  }

  private updateClock(): void {
    const now = new Date();
    const month = this.pad2(now.getMonth() + 1);
    const day = this.pad2(now.getDate());
    const hour = this.pad2(now.getHours());
    const minute = this.pad2(now.getMinutes());
    const weekZh: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
    const weekEn: string[] = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    const weekDay = this.homeLocale === 1 ? weekEn[now.getDay()] : weekZh[now.getDay()];
    this.currentClock = this.homeLocale === 1
      ? `${month}/${day} ${weekDay} ${hour}:${minute}`
      : `${month}月${day}日 ${weekDay} ${hour}:${minute}`;
  }

  private pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  private updateNetworkStatus(): void {
    try {
      this.networkOnline = connection.hasDefaultNetSync();
    } catch (_error) {
      this.networkOnline = true;
    }
  }

  refreshConfigSummary(): void {
    const state = apiConfigService.state;
    const allSources: SourceBean[] = Object.keys(state.sourceBeanList).map((key: string) => state.sourceBeanList[key]);
    this.sources = allSources.filter((source: SourceBean) => source.hide === 0);
    this.sourceCount = allSources.length;
    const labels = this.labels();
    this.sourceName = state.homeSource?.name || labels.unloadedConfig;
    const customWp = settingsStore.isReady() ? settingsStore.getSync<string>(HawkConfig.PIC_IN, '') : '';
    this.wallpaperUrl = customWp.length > 0 ? customWp : (state.wallpaper || '');
    this.statusText = allSources.length > 0
      ? `${labels.configReadyPrefix}${allSources.length}${labels.configReadySuffix}`
      : labels.configEmpty;
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): HomeLabels {
    appearanceService.setLocale(this.homeLocale);
    return appearanceService.homeLabels();
  }

  /** Android `DefaultConfig.adjustSort()`: filters & orders categories using `SourceBean.categories`. */
  private adjustCategories(raw: MovieSort[], source: SourceBean): MovieSort[] {
    if (!source.categories || source.categories.length === 0) {
      return raw;
    }
    const result: MovieSort[] = [];
    for (const wanted of source.categories) {
      const match = raw.find((item: MovieSort) => item.sortName === wanted);
      if (match !== undefined) {
        result.push(match);
      }
    }
    return result.length > 0 ? result : raw;
  }

  async selectHomeSource(source: SourceBean): Promise<void> {
    this.showSiteDialog = false;
    this.hotVodDelete = false;
    await apiConfigService.setHomeSource(source);
    this.refreshConfigSummary();
    await this.loadHomeContent();
  }

  async reloadFromTitle(clearCache: boolean): Promise<void> {
    const apiUrl = await settingsStore.get<string>(HawkConfig.API_URL, '');
    if (apiUrl.length === 0) {
      router.pushUrl({ url: 'pages/Settings' });
      return;
    }
    if (clearCache) {
      apiConfigService.clearConfigCache(apiUrl);
    }
    promptAction.showToast({
      message: this.homeLocale === 1 ? 'Reloading config...' : '正在重新加载配置...'
    });
    await this.ensureConfigLoaded(false);
  }

  async toggleRecStyle(): Promise<void> {
    this.homeRecStyle = !this.homeRecStyle;
    await settingsStore.put(HawkConfig.HOME_REC_STYLE, this.homeRecStyle);
    promptAction.showToast({
      message: this.homeRecStyle
        ? (this.homeLocale === 1 ? 'Layout: Grid' : '首页推荐样式：网格')
        : (this.homeLocale === 1 ? 'Layout: Single Row' : '首页推荐样式：单行')
    });
  }

  /** Android `UserFragment` long-press on History card cycles HOME_REC: 0(Douban) -> 1(Site) -> 2(History). */
  async cycleHomeRec(): Promise<void> {
    this.hotVodDelete = false;
    this.homeRec = (this.homeRec + 1) % 3;
    await settingsStore.put(HawkConfig.HOME_REC, this.homeRec);
    const modeName = HomeRecOptions[this.homeRec] || '';
    promptAction.showToast({
      message: this.homeLocale === 1 ? `Home mode: ${this.homeRecLabel()}` : `首页推荐已切换：${modeName}`
    });
    await this.loadHomeContent();
  }

  homeRecLabel(): string {
    if (this.homeLocale === 1) {
      if (this.homeRec === 0) {
        return 'Douban Hot';
      }
      if (this.homeRec === 2) {
        return 'Watch History';
      }
      return 'Site Picks';
    }
    return HomeRecOptions[this.homeRec] || HomeRecOptions[1];
  }

  async loadHomeContent(): Promise<void> {
    const source = apiConfigService.state.homeSource;
    const customWp = settingsStore.isReady() ? settingsStore.getSync<string>(HawkConfig.PIC_IN, '') : '';
    this.wallpaperUrl = customWp.length > 0 ? customWp : (apiConfigService.state.wallpaper || '');
    this.loadedHomeKey = source ? source.key : '';
    this.categories = [];
    this.recommendations = [];
    this.hotVodDelete = false;

    if (this.homeRec === 2) {
      await this.loadWatchHistoryRecommendations();
    } else if (this.homeRec === 0) {
      await this.loadDoubanRecommendations();
    }

    if (source === undefined) {
      if (this.homeRec === 1) {
        this.contentStatus = this.labels().configEmpty;
      }
      return;
    }
    if (source.type !== 0 && source.type !== 1 && source.type !== 4) {
      const labels = this.labels();
      this.contentStatus = `${labels.spiderPendingPrefix}${source.name}${labels.spiderPendingMiddle}${source.type}${labels.spiderPendingSuffix}`;
      return;
    }
    this.contentLoading = true;
    this.contentStatus = `${this.labels().loadingHomePrefix}${source.name}`;
    try {
      const content = await sourceService.getHomeContent(source);
      this.categories = this.adjustCategories(content.classes, source);
      if (this.homeRec === 1) {
        this.recommendations = content.list;
        const labels = this.labels();
        this.contentStatus = `${labels.homeCategoryPrefix}${this.categories.length}${labels.homeCategoryMiddleRecommend}${content.list.length}${labels.homeCategorySuffix}`;
      } else if (this.homeRec === 2) {
        const labels = this.labels();
        this.contentStatus = `${labels.homeCategoryPrefix}${this.categories.length}${labels.homeCategoryMiddleHistory}${this.recommendations.length}${labels.homeCategorySuffix}`;
      } else {
        const labels = this.labels();
        this.contentStatus = `${labels.homeCategoryPrefix}${this.categories.length} · ${this.homeRecLabel()} ${this.recommendations.length}`;
      }
    } catch (error) {
      this.contentStatus = `${this.labels().homeContentFailedPrefix}${errorMessage(error as Error)}`;
    } finally {
      this.contentLoading = false;
    }
  }

  private async loadWatchHistoryRecommendations(): Promise<void> {
    const limitIndex = await settingsStore.get<number>(HawkConfig.HOME_NUM, 4);
    const limit = limitIndex >= 0 && limitIndex < HomeNumValues.length
      ? HomeNumValues[limitIndex]
      : HomeNumValues[0];
    this.recommendations = vodDataStore.getAllVodRecord(limit);
    this.contentStatus = `${this.homeRecLabel()} · ${this.recommendations.length}`;
  }

  /** Android `UserFragment.loadDouban()` daily-cached hot picks. */
  private async loadDoubanRecommendations(): Promise<void> {
    const now = new Date();
    const todayKey = `${now.getFullYear()}-${this.pad2(now.getMonth() + 1)}-${this.pad2(now.getDate())}`;
    const cachedDay = await settingsStore.get<string>('home_hot_day', '');
    const cachedJson = await settingsStore.get<string>('home_hot', '');
    if (cachedDay === todayKey && cachedJson.length > 0) {
      const parsed = this.parseDoubanItems(cachedJson);
      if (parsed.length > 0) {
        this.recommendations = parsed;
        this.contentStatus = `${this.homeRecLabel()} · ${parsed.length}`;
        return;
      }
    }
    try {
      const year = now.getFullYear();
      const url = `https://movie.douban.com/j/new_search_subjects?sort=U&range=0,10&tags=&playable=1&start=0&year_range=${year},${year}`;
      const body = await this.httpClient.getText(url, {
        'Referer': 'https://movie.douban.com/',
        'User-Agent': 'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36'
      });
      const items = this.parseDoubanItems(body);
      if (items.length > 0) {
        this.recommendations = items;
        await settingsStore.put('home_hot_day', todayKey);
        await settingsStore.put('home_hot', body);
        this.contentStatus = `${this.homeRecLabel()} · ${items.length}`;
      }
    } catch (_error) {
      if (cachedJson.length > 0) {
        this.recommendations = this.parseDoubanItems(cachedJson);
      }
    }
  }

  private parseDoubanItems(jsonText: string): VodInfo[] {
    try {
      const root = asRecord(JSON.parse(jsonText));
      const list = asArray(root['data']);
      const items: VodInfo[] = [];
      for (const raw of list) {
        const obj = asRecord(raw);
        const title = safeString(obj, 'title').trim();
        if (title.length === 0) {
          continue;
        }
        const rate = safeString(obj, 'rate').trim();
        items.push({
          id: '',
          name: title,
          pic: safeString(obj, 'cover').trim(),
          note: rate.length > 0 ? `★ ${rate}` : '豆瓣热播',
          sourceKey: '',
          seriesFlags: [],
          seriesMap: {},
          playIndex: 0,
          playGroup: 0,
          playGroupCount: 0
        });
      }
      return items;
    } catch (_error) {
      return [];
    }
  }

  private visibleQuickActions(): HomeAction[] {
    const labels = this.labels();
    const list: HomeAction[] = [
      { key: 'history', title: labels.history, icon: '↻', page: 'pages/History', accentBg: '#374151', accentFg: '#ffffff' },
      { key: 'live', title: labels.live, icon: '▶', page: 'pages/Live', accentBg: '#2563eb', accentFg: '#ffffff' }
    ];
    if (!this.homeSearchPosition) {
      list.push({ key: 'search', title: labels.search, icon: '⌕', page: 'pages/Search', accentBg: '#0f766e', accentFg: '#ffffff' });
    }
    list.push(
      { key: 'favorites', title: labels.favorites, icon: '★', page: 'pages/Favorites', accentBg: '#b45309', accentFg: '#ffffff' },
      { key: 'push', title: labels.push, icon: '⚡', page: 'pages/Push', accentBg: '#4f46e5', accentFg: '#ffd53a' },
      { key: 'drive', title: labels.drive, icon: '▣', page: 'pages/Drive', accentBg: '#0369a1', accentFg: '#ffffff' }
    );
    if (!this.homeMenuPosition) {
      list.push({ key: 'settings', title: labels.settings, icon: '⚙', page: 'pages/Settings', accentBg: '#4b5563', accentFg: '#ffffff' });
    }
    return list;
  }

  open(page: string): void {
    this.hotVodDelete = false;
    router.pushUrl({ url: page });
  }

  openCategory(category: MovieSort): void {
    this.hotVodDelete = false;
    const source = apiConfigService.state.homeSource;
    if (source === undefined) {
      return;
    }
    router.pushUrl({
      url: 'pages/Category',
      params: {
        sourceKey: source.key,
        typeId: category.sortId
      }
    });
  }

  openVod(vod: VodInfo): void {
    if (this.homeRec === 2 && this.hotVodDelete) {
      vodDataStore.deleteVodRecord(vod.sourceKey || '', vod.id);
      this.loadWatchHistoryRecommendations();
      promptAction.showToast({
        message: this.homeLocale === 1 ? 'Deleted history item' : '已删除观看记录'
      });
      return;
    }
    if (vod.id.startsWith('msearch:')) {
      router.pushUrl({ url: 'pages/FastSearch', params: { keyword: vod.name } });
      return;
    }
    const sourceKey = vod.sourceKey === undefined || vod.sourceKey.length === 0
      ? (apiConfigService.state.homeSource?.key || '')
      : vod.sourceKey;
    if (vod.id.length === 0 || sourceKey.length === 0) {
      router.pushUrl({
        url: this.fastSearchMode ? 'pages/FastSearch' : 'pages/Search',
        params: { keyword: vod.name }
      });
      return;
    }
    if (sourceKey === '_drive' && vod.last !== undefined && vod.last.length > 0) {
      router.pushUrl({
        url: 'pages/Play',
        params: {
          sourceKey: '_drive',
          vodId: vod.id,
          vodName: vod.name,
          playFlag: vod.playFlag || 'Drive',
          playIndex: `${vod.playIndex}`,
          playUrl: vod.last,
          rawUrl: vod.rawUrl || vod.last,
          episodeName: vod.playNote || vod.name,
          playerCfg: vod.playerCfg || ''
        }
      });
      return;
    }
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey,
        vodId: vod.id
      }
    });
  }

  onVodLongPress(vod: VodInfo): void {
    if (this.homeRec === 2) {
      this.hotVodDelete = !this.hotVodDelete;
      return;
    }
    router.pushUrl({
      url: 'pages/FastSearch',
      params: { keyword: vod.name }
    });
  }

  private vodBadgeText(vod: VodInfo): string {
    if (this.homeRec === 2 && vod.sourceKey !== undefined && vod.sourceKey.length > 0) {
      if (vod.sourceKey === '_drive') {
        return this.homeLocale === 1 ? 'Drive' : '网盘';
      }
      const src = apiConfigService.state.sourceBeanList[vod.sourceKey];
      return src !== undefined ? src.name : vod.sourceKey;
    }
    return '';
  }

  private vodNoteText(vod: VodInfo): string {
    if (this.homeRec === 2 && vod.playNote !== undefined && vod.playNote.length > 0) {
      return this.homeLocale === 1 ? `Last: ${vod.playNote}` : `上次看到 ${vod.playNote}`;
    }
    return vod.note || '';
  }

  private siteDialogColumns(): string {
    if (this.sources.length >= 20) {
      return '1fr 1fr 1fr';
    }
    if (this.sources.length >= 10) {
      return '1fr 1fr';
    }
    return '1fr';
  }

  @Builder
  vodCard(vod: VodInfo, cardWidth: number | string) {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Stack({ alignContent: Alignment.BottomStart }) {
          if (vod.pic !== undefined && vod.pic.length > 0) {
            Image(vod.pic)
              .width('100%')
              .height(164)
              .borderRadius({ topLeft: 12, topRight: 12 })
              .objectFit(ImageFit.Cover)
              .alt($r('app.media.app_icon'))
          } else {
            Column() {
              Text(vod.name.length > 0 ? vod.name.substring(0, 1) : '▶')
                .fontSize(26)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.theme().mutedText)
            }
            .width('100%')
            .height(164)
            .backgroundColor(this.theme().panelBg)
            .borderRadius({ topLeft: 12, topRight: 12 })
            .justifyContent(FlexAlign.Center)
          }
          if (this.vodNoteText(vod).length > 0) {
            Text(this.vodNoteText(vod))
              .fontSize(11)
              .fontColor('#ffffff')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .backgroundColor('#aa000000')
          }
        }
        .width('100%')

        Text(vod.name)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().text)
          .width('100%')
          .padding({ left: 8, right: 8, top: 7, bottom: 7 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .backgroundColor(this.theme().cardBg)
      .borderRadius(12)

      if (this.vodBadgeText(vod).length > 0) {
        Text(this.vodBadgeText(vod))
          .fontSize(10)
          .fontColor('#ffffff')
          .maxLines(1)
          .padding({ left: 6, right: 6, top: 3, bottom: 3 })
          .backgroundColor(this.theme().primary)
          .borderRadius({ topLeft: 12, bottomRight: 8 })
      }

      if (this.homeRec === 2 && this.hotVodDelete) {
        Column() {
          Text(this.homeLocale === 1 ? 'Delete' : '删除')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#ffffff')
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .backgroundColor('#ccdc2626')
            .borderRadius(8)
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#55000000')
        .borderRadius(12)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width(cardWidth)
    .focusable(true)
    .onClick(() => this.openVod(vod))
    .gesture(
      LongPressGesture({ repeat: false })
        .onAction(() => this.onVodLongPress(vod))
    )
  }

  @Builder
  siteSwitchDialog() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => this.showSiteDialog = false)

      Column() {
        Row() {
          Row()
            .width(5)
            .height(22)
            .backgroundColor(this.theme().primary)
            .borderRadius(3)
          Text(this.labels().dataSources)
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .margin({ left: 10 })
            .layoutWeight(1)
          Text(`${this.sources.length}`)
            .fontSize(14)
            .fontColor(this.theme().mutedText)
        }
        .width('100%')
        .margin({ bottom: 14 })

        if (this.sources.length === 0) {
          Text(this.labels().configEmpty)
            .fontSize(14)
            .fontColor(this.theme().mutedText)
            .padding({ top: 24, bottom: 24 })
        } else {
          Grid() {
            ForEach(this.sources, (source: SourceBean) => {
              GridItem() {
                Row() {
                  Text(source.name)
                    .fontSize(14)
                    .fontColor(this.theme().text)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (source.key === apiConfigService.state.homeSource?.key) {
                    Text('✓')
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.theme().primary)
                      .margin({ left: 6 })
                  }
                }
                .width('100%')
                .height(44)
                .padding({ left: 12, right: 12 })
                .backgroundColor(source.key === apiConfigService.state.homeSource?.key
                  ? this.theme().cardActiveBg
                  : this.theme().fieldBg)
                .borderRadius(10)
                .focusable(true)
                .onClick(() => this.selectHomeSource(source))
              }
            }, (source: SourceBean) => source.key)
          }
          .columnsTemplate(this.siteDialogColumns())
          .columnsGap(10)
          .rowsGap(10)
          .width('100%')
          .layoutWeight(1)
        }
      }
      .width(this.sources.length >= 20 ? 660 : (this.sources.length >= 10 ? 520 : 380))
      .height('76%')
      .padding(20)
      .backgroundColor(this.theme().cardBg)
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  configTipDialog() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => this.tipVisible = false)

      Column() {
        Text(this.homeLocale === 1 ? 'Config Load Failed' : '配置加载失败')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
        Text(this.tipMessage)
          .fontSize(14)
          .fontColor(this.theme().mutedText)
          .margin({ top: 10 })
          .maxLines(4)
        Row() {
          Button(this.homeLocale === 1 ? 'Cancel' : '取消')
            .height(38)
            .layoutWeight(1)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.tipVisible = false)
          Button(this.labels().settings)
            .height(38)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => {
              this.tipVisible = false;
              this.open('pages/Settings');
            })
          Button(this.homeLocale === 1 ? 'Retry' : '重试')
            .height(38)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .onClick(() => {
              this.tipVisible = false;
              this.ensureConfigLoaded(false);
            })
        }
        .width('100%')
        .margin({ top: 18 })
      }
      .width(420)
      .padding(22)
      .backgroundColor(this.theme().cardBg)
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Base theme background
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.theme().pageBg)

      // Optional config wallpaper background
      if (this.wallpaperUrl.length > 0) {
        Image(this.wallpaperUrl)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .opacity(0.22)
      }

      // Subtle vinyl-ring visual motif matching Android takagen99/Box
      Row()
        .width(680)
        .height(680)
        .borderRadius(340)
        .border({ width: 1.5, color: 'rgba(255, 255, 255, 0.04)' })
        .position({ x: '58%', y: '-12%' })
        .hitTestBehavior(HitTestMode.None)

      Row()
        .width(480)
        .height(480)
        .borderRadius(240)
        .border({ width: 1, color: 'rgba(255, 255, 255, 0.035)' })
        .position({ x: '66%', y: '2%' })
        .hitTestBehavior(HitTestMode.None)

      Column() {
        // Top Header Bar
        Row() {
          Row()
            .width(5)
            .height(28)
            .backgroundColor(this.theme().primary)
            .borderRadius(3)

          Text(this.showSource ? (this.sourceName || 'TVBox') : 'TVBox')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 12 })
            .focusable(true)
            .onClick(() => this.reloadFromTitle(true))
            .gesture(
              LongPressGesture({ repeat: false })
                .onAction(() => this.reloadFromTitle(false))
            )

          Blank().layoutWeight(1)

          Row() {
            Text(this.networkOnline ? '📶' : '✕')
              .fontSize(18)
              .fontColor(this.networkOnline ? this.theme().text : this.theme().warningText)
              .width(34)
              .height(34)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.updateNetworkStatus();
                promptAction.showToast({
                  message: this.networkOnline
                    ? (this.homeLocale === 1 ? 'Network connected' : '网络已连接')
                    : (this.homeLocale === 1 ? 'Network disconnected' : '网络未连接')
                });
              })

            if (this.homeSearchPosition) {
              Text('⌕')
                .fontSize(22)
                .fontColor(this.theme().text)
                .width(38)
                .height(36)
                .margin({ left: 6 })
                .textAlign(TextAlign.Center)
                .borderRadius(8)
                .focusable(true)
                .onClick(() => this.open('pages/Search'))
            }

            Text('⇅')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().text)
              .width(38)
              .height(36)
              .margin({ left: 6 })
              .textAlign(TextAlign.Center)
              .borderRadius(8)
              .focusable(true)
              .onClick(() => this.toggleRecStyle())

            Text('▦')
              .fontSize(19)
              .fontColor(this.theme().text)
              .width(38)
              .height(36)
              .margin({ left: 6 })
              .textAlign(TextAlign.Center)
              .borderRadius(8)
              .focusable(true)
              .onClick(() => this.open('pages/Apps'))

            if (this.homeMenuPosition) {
              Text('⚙')
                .fontSize(21)
                .fontColor(this.theme().text)
                .width(38)
                .height(36)
                .margin({ left: 6 })
                .textAlign(TextAlign.Center)
                .borderRadius(8)
                .focusable(true)
                .onClick(() => this.open('pages/Settings'))
            }

            Text(this.currentClock)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme().mutedText)
              .margin({ left: 10 })
          }
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding({ left: 28, right: 28, top: 14, bottom: 6 })

        // Category Tab Bar ("首页" + dynamic categories)
        Scroll() {
          Row() {
            Row() {
              Text(this.homeLocale === 1 ? 'Home' : '首页')
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.theme().text)
              if (this.sources.length > 0) {
                Text('▾')
                  .fontSize(14)
                  .fontColor(this.theme().primary)
                  .margin({ left: 4 })
              }
            }
            .padding({ left: 4, right: 18, top: 4, bottom: 4 })
            .alignItems(VerticalAlign.Center)
            .focusable(true)
            .onClick(() => {
              if (this.sources.length > 0) {
                this.showSiteDialog = true;
              } else {
                this.open('pages/Settings');
              }
            })

            ForEach(this.categories, (category: MovieSort) => {
              Text(category.sortName)
                .fontSize(17)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme().mutedText)
                .padding({ left: 10, right: 14, top: 4, bottom: 4 })
                .focusable(true)
                .onClick(() => this.openCategory(category))
            }, (category: MovieSort) => `${category.sortId}:${category.sortName}`)
          }
          .alignItems(VerticalAlign.Center)
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(42)
        .padding({ left: 24, right: 24 })

        // Quick Action Row
        Scroll() {
          Row() {
            ForEach(this.visibleQuickActions(), (action: HomeAction) => {
              Row() {
                Row() {
                  Text(action.icon)
                    .fontSize(19)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(action.accentFg)
                }
                .width(36)
                .height(36)
                .backgroundColor(action.accentBg)
                .borderRadius(10)
                .justifyContent(FlexAlign.Center)

                Text(action.title)
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.theme().text)
                  .margin({ left: 10 })
              }
              .height(64)
              .padding({ left: 14, right: 18 })
              .backgroundColor(this.theme().cardBg)
              .borderRadius(14)
              .margin({ right: 12 })
              .alignItems(VerticalAlign.Center)
              .focusable(true)
              .onClick(() => this.open(action.page))
              .gesture(
                LongPressGesture({ repeat: false })
                  .onAction(() => {
                    if (action.key === 'history') {
                      this.cycleHomeRec();
                    }
                  })
              )
            }, (action: HomeAction) => `${action.key}:${action.title}`)
          }
          .alignItems(VerticalAlign.Center)
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(74)
        .padding({ left: 28, right: 28, top: 4 })

        // Recommendation / History Header
        Row() {
          Text(this.homeRecLabel())
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .backgroundColor(this.theme().primary)
            .borderRadius(6)
            .onClick(() => this.cycleHomeRec())

          if (this.contentLoading) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(this.theme().primary)
              .margin({ left: 10 })
          }

          Text(this.contentStatus || this.statusText)
            .fontSize(13)
            .fontColor(this.theme().mutedText)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 10 })
            .layoutWeight(1)

          if (this.homeRec === 2 && this.hotVodDelete) {
            Button(this.homeLocale === 1 ? 'Done' : '完成删除')
              .height(28)
              .fontSize(12)
              .backgroundColor(this.theme().primary)
              .fontColor('#ffffff')
              .onClick(() => this.hotVodDelete = false)
          }
        }
        .width('100%')
        .padding({ left: 28, right: 28, top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Center)

        // Recommendation / History Content Area
        if (this.recommendations.length === 0) {
          Column() {
            Text(this.sourceCount === 0
              ? this.labels().configEmpty
              : (this.contentLoading ? this.labels().loading : (this.homeLocale === 1 ? 'No items yet' : '暂无推荐内容')))
              .fontSize(15)
              .fontColor(this.theme().mutedText)
            if (this.sourceCount === 0) {
              Button(this.labels().settings)
                .height(38)
                .margin({ top: 14 })
                .backgroundColor(this.theme().primary)
                .fontColor('#ffffff')
                .onClick(() => this.open('pages/Settings'))
            }
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.homeRecStyle) {
          Grid() {
            ForEach(this.recommendations, (vod: VodInfo, idx: number) => {
              GridItem() {
                this.vodCard(vod, '100%')
              }
            }, (vod: VodInfo, idx: number) => `${vod.sourceKey || ''}:${vod.id}:${vod.name}:${idx}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
          .columnsGap(14)
          .rowsGap(14)
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 28, right: 28, bottom: 16 })
        } else {
          Scroll() {
            Row() {
              ForEach(this.recommendations, (vod: VodInfo, idx: number) => {
                Column() {
                  this.vodCard(vod, 146)
                }
                .margin({ right: 14 })
              }, (vod: VodInfo, idx: number) => `${vod.sourceKey || ''}:${vod.id}:${vod.name}:${idx}`)
            }
            .alignItems(VerticalAlign.Top)
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 28, right: 28, bottom: 16 })
        }
      }
      .width('100%')
      .height('100%')

      if (this.showSiteDialog) {
        this.siteSwitchDialog()
      }

      if (this.tipVisible) {
        this.configTipDialog()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
