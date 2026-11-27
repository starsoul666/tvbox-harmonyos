import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import connection from '@ohos.net.connection';
import { HawkConfig } from '../constants/HawkConfig';
import { HomeNumValues, HomeRecOptions } from '../constants/AppDefaults';
import { MovieSort, SortFilter, SortFilterValue, SourceBean, VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { VodPosterCard } from '../components/common/VodPosterCard';
import { vodDataStore } from '../services/VodDataStore';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, HomeLabels, ThemePalette } from '../services/AppearanceService';
import { HttpClient } from '../services/HttpClient';
import { localServerService, RemoteActionEvent } from '../services/LocalServerService';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { asArray, asRecord, safeString } from '../utils/JsonUtil';
import { errorMessage } from '../utils/ErrorUtil';

interface HomeActionBtn {
  key: string;
  label: string;
  icon: Resource;
  page: string;
}

/**
 * 1:1 Android `HomeActivity` (`activity_home.xml` + `fragment_user.xml` + inline `fragment_grid.xml`):
 * - Full-bleed `app_bg` / wallpaper background
 * - Top bar: `[theme bar | Source Name] ... [Wifi | Search | Style | Apps | Settings | Live Clock]`
 * - Category tab strip (`首页` + site categories with filter indicator); switching tabs switches
 *   inline between `UserFragment` (tab 0) and `GridFragment` (tabs 1..N) without leaving Home!
 */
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
  @State activeTabIndex: number = 0; // 0 = 首页 (UserFragment), 1..N = categories[index-1] (GridFragment)

  // UserFragment recommendations
  @State recommendations: VodInfo[] = [];
  @State homeRec: number = 1;
  @State showSource: boolean = true;
  @State themeSelect: number = 0;
  @State homeLocale: number = 0;
  @State homeSearchPosition: boolean = false;
  @State homeMenuPosition: boolean = true;
  @State homeRecStyle: boolean = false;
  @State fastSearchMode: boolean = false;
  @State wallpaperUrl: string = '';
  @State currentClock: string = '';
  @State networkOnline: boolean = true;
  @State hotVodDelete: boolean = false;

  // Inline GridFragment state (tabs 1..N)
  @State gridItems: VodInfo[] = [];
  @State gridPage: number = 1;
  @State gridPageCount: number = 1;
  @State gridLoading: boolean = false;
  @State gridStatus: string = '';
  @State gridFilters: Record<string, string> = {};
  @State showFilterDialog: boolean = false;

  // Dialogs
  @State showSiteDialog: boolean = false;
  @State tipVisible: boolean = false;
  @State tipMessage: string = '';

  private readonly httpClient: HttpClient = new HttpClient();
  private clockTimer: number = -1;
  private lastBackPressMs: number = 0;
  private loadedApiUrl: string = '';
  private loadedHomeKey: string = '';
  private launchedLiveOnce: boolean = false;
  private initialized: boolean = false;
  private gridRequestSeq: number = 0;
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

  onPageShow(): void {
    if (!this.initialized) {
      return;
    }
    this.syncPreferencesAndRefresh();
  }

  onBackPress(): boolean {
    if (this.showSiteDialog) {
      this.showSiteDialog = false;
      return true;
    }
    if (this.showFilterDialog) {
      this.showFilterDialog = false;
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
    if (this.activeTabIndex > 0) {
      this.activeTabIndex = 0;
      return true;
    }
    const now = Date.now();
    if (now - this.lastBackPressMs < 2000) {
      return false;
    }
    this.lastBackPressMs = now;
    promptAction.showToast({
      message: this.homeLocale === 1 ? 'Press back again to exit' : '再按一次返回键退出应用'
    });
    return true;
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
          params: {
            sourceKey: '',
            vodId: event.url,
            playFlag: 'push',
            playIndex: '0',
            playUrl: event.url,
            rawUrl: event.url,
            episodeName: '远程推送'
          }
        });
      }
    } else if (event.action === 'mirror' && event.id.length > 0 && event.sourceKey.length > 0) {
      router.pushUrl({
        url: 'pages/Detail',
        params: { sourceKey: event.sourceKey, vodId: event.id }
      });
    } else if (event.action === 'api' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.API_URL, event.url);
      promptAction.showToast({ message: '收到远程数据源，正在加载...' });
      await this.loadConfiguredApi(false);
    } else if (event.action === 'live' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.LIVE_URL, event.url);
      promptAction.showToast({ message: '已更新远程直播源地址' });
    } else if (event.action === 'epg' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.EPG_URL, event.url);
      promptAction.showToast({ message: '已更新远程 EPG 地址' });
    } else if (event.action === 'proxys' && event.url.length > 0) {
      await settingsStore.put(HawkConfig.PROXY_SERVER, event.url);
      promptAction.showToast({ message: '已更新远程代理设置' });
    }
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    localServerService.start();
    await this.readHomeSettings();
    this.initialized = true;

    const launchLive = await settingsStore.get<boolean>(HawkConfig.HOME_DEFAULT_SHOW, false);
    if (launchLive && !this.launchedLiveOnce) {
      this.launchedLiveOnce = true;
      router.pushUrl({ url: 'pages/Live' });
    }

    await this.loadConfiguredApi(true);
  }

  async syncPreferencesAndRefresh(): Promise<void> {
    this.updateNetworkStatus();
    const prevRec = this.homeRec;
    const prevApi = this.loadedApiUrl;
    const prevHome = this.loadedHomeKey;
    await this.readHomeSettings();
    const apiUrl = await settingsStore.get<string>(HawkConfig.API_URL, '');
    const homeKey = await settingsStore.get<string>(HawkConfig.HOME_API, '');
    if (apiUrl !== prevApi) {
      await this.loadConfiguredApi(true);
      return;
    }
    this.refreshConfigSummary();
    if (homeKey !== prevHome || this.homeRec !== prevRec || this.homeRec === 2) {
      await this.loadHomeContent();
    }
  }

  async readHomeSettings(): Promise<void> {
    this.homeRec = await settingsStore.get<number>(HawkConfig.HOME_REC, 1);
    this.showSource = await settingsStore.get<boolean>(HawkConfig.HOME_SHOW_SOURCE, true);
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.homeLocale = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.homeSearchPosition = await settingsStore.get<boolean>(HawkConfig.HOME_SEARCH_POSITION, false);
    this.homeMenuPosition = await settingsStore.get<boolean>(HawkConfig.HOME_MENU_POSITION, true);
    this.homeRecStyle = await settingsStore.get<boolean>(HawkConfig.HOME_REC_STYLE, false);
    this.fastSearchMode = await settingsStore.get<boolean>(HawkConfig.FAST_SEARCH_MODE, false);
    appearanceService.setTheme(this.themeSelect);
    appearanceService.setLocale(this.homeLocale);
    const customWp = settingsStore.isReady() ? settingsStore.getSync<string>(HawkConfig.PIC_IN, '') : '';
    this.wallpaperUrl = customWp.length > 0 ? customWp : (apiConfigService.state.wallpaper || '');
  }

  async loadConfiguredApi(useCache: boolean): Promise<void> {
    const apiUrl = await settingsStore.get<string>(HawkConfig.API_URL, '');
    this.loadedApiUrl = apiUrl;
    if (apiUrl.length === 0) {
      this.sourceName = this.labels().unloadedConfig;
      this.statusText = this.labels().waitingConfig;
      this.sources = [];
      this.categories = [];
      this.activeTabIndex = 0;
      await this.loadHomeContent();
      return;
    }
    this.statusText = this.labels().loadingConfig;
    try {
      await apiConfigService.loadConfig(apiUrl, useCache);
      this.refreshConfigSummary();
      this.activeTabIndex = 0;
      await this.loadHomeContent();
    } catch (error) {
      this.refreshConfigSummary();
      const msg = `${this.labels().configLoadFailedPrefix}${errorMessage(error)}`;
      this.statusText = msg;
      this.tipMessage = msg;
      this.tipVisible = true;
      await this.loadHomeContent();
    }
  }

  updateClock(): void {
    const now = new Date();
    const hh = now.getHours() < 10 ? `0${now.getHours()}` : `${now.getHours()}`;
    const mm = now.getMinutes() < 10 ? `0${now.getMinutes()}` : `${now.getMinutes()}`;
    const ss = now.getSeconds() < 10 ? `0${now.getSeconds()}` : `${now.getSeconds()}`;
    this.currentClock = `${hh}:${mm}:${ss}`;
  }

  updateNetworkStatus(): void {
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

  /** Android `fragment_user.xml` horizontal action buttons in exact order. */
  userActionButtons(): HomeActionBtn[] {
    const l = this.labels();
    const list: HomeActionBtn[] = [
      { key: 'history', label: l.history, icon: $r('app.media.hm_history'), page: 'pages/History' },
      { key: 'live', label: l.live, icon: $r('app.media.hm_live'), page: 'pages/Live' }
    ];
    if (!this.homeSearchPosition) {
      list.push({
        key: 'search',
        label: l.search,
        icon: $r('app.media.hm_search'),
        page: this.fastSearchMode ? 'pages/FastSearch' : 'pages/Search'
      });
    }
    list.push({ key: 'favorites', label: l.favorites, icon: $r('app.media.hm_fav'), page: 'pages/Favorites' });
    list.push({ key: 'push', label: l.push, icon: $r('app.media.hm_push'), page: 'pages/Push' });
    list.push({ key: 'drive', label: l.drive, icon: $r('app.media.hm_folder'), page: 'pages/Drive' });
    if (!this.homeMenuPosition) {
      list.push({ key: 'settings', label: l.settings, icon: $r('app.media.hm_settings'), page: 'pages/Settings' });
    }
    return list;
  }

  recModeLabel(): string {
    if (this.homeLocale === 1) {
      if (this.homeRec === 0) return 'Douban Hot';
      if (this.homeRec === 2) return 'Watch History';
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

    this.contentLoading = true;
    try {
      const content = await sourceService.getHomeContent(source);
      this.categories = this.applyConfiguredCategoryOrder(content.classes, source.categories);
      if (this.homeRec === 1) {
        this.recommendations = content.list;
      }
      this.contentStatus = `${source.name} · ${this.recModeLabel()}`;
    } catch (error) {
      this.contentStatus = `${this.labels().homeContentFailedPrefix}${errorMessage(error)}`;
    } finally {
      this.contentLoading = false;
    }
  }

  private applyConfiguredCategoryOrder(classes: MovieSort[], preferred?: string[]): MovieSort[] {
    if (preferred === undefined || preferred.length === 0) {
      return classes;
    }
    const ordered: MovieSort[] = [];
    const remaining: MovieSort[] = classes.slice();
    for (const wanted of preferred) {
      const idx = remaining.findIndex((c: MovieSort) => c.sortName === wanted || c.sortId === wanted);
      if (idx >= 0) {
        ordered.push(remaining[idx]);
        remaining.splice(idx, 1);
      }
    }
    return ordered.concat(remaining);
  }

  async loadWatchHistoryRecommendations(): Promise<void> {
    const numIndex = await settingsStore.get<number>(HawkConfig.HOME_NUM, 0);
    const limit = numIndex >= 0 && numIndex < HomeNumValues.length ? HomeNumValues[numIndex] : HomeNumValues[0];
    this.recommendations = vodDataStore.getAllVodRecord(limit);
    this.contentStatus = this.recModeLabel();
  }

  async loadDoubanRecommendations(): Promise<void> {
    const todayKey = new Date().toISOString().substring(0, 10);
    const cachedDate = await settingsStore.get<string>('douban_hot_date', '');
    const cachedJson = await settingsStore.get<string>('douban_hot_json', '');
    if (cachedDate === todayKey && cachedJson.length > 0) {
      try {
        const parsed = JSON.parse(cachedJson) as VodInfo[];
        if (parsed.length > 0) {
          this.recommendations = parsed;
          this.contentStatus = this.recModeLabel();
          return;
        }
      } catch (_error) {
      }
    }
    try {
      const url = 'https://movie.douban.com/j/search_subjects?type=movie&tag=%E7%83%AD%E9%97%A8&sort=recommend&page_limit=20&page_start=0';
      const body = await this.httpClient.getText(url, { 'Referer': 'https://movie.douban.com/' });
      const root = asRecord(JSON.parse(body));
      const subjects = asArray(root['subjects']);
      const list: VodInfo[] = [];
      for (const item of subjects) {
        const obj = asRecord(item);
        const title = safeString(obj, 'title').trim();
        if (title.length === 0) {
          continue;
        }
        const rate = safeString(obj, 'rate').trim();
        list.push({
          id: `msearch:${title}`,
          tid: 0,
          name: title,
          pic: safeString(obj, 'cover'),
          note: rate.length > 0 ? `豆瓣 ${rate}` : '豆瓣热播',
          sourceKey: '',
          seriesFlags: [],
          seriesMap: {},
          playIndex: 0,
          playGroup: 0,
          playGroupCount: 0
        });
      }
      if (list.length > 0) {
        this.recommendations = list;
        await settingsStore.put('douban_hot_date', todayKey);
        await settingsStore.put('douban_hot_json', JSON.stringify(list));
      }
      this.contentStatus = this.recModeLabel();
    } catch (_error) {
      this.contentStatus = this.homeLocale === 1 ? 'Douban hot unavailable' : '豆瓣热播暂不可用';
    }
  }

  async cycleHomeRecMode(): Promise<void> {
    this.homeRec = (this.homeRec + 1) % 3;
    await settingsStore.put(HawkConfig.HOME_REC, this.homeRec);
    this.hotVodDelete = false;
    promptAction.showToast({ message: `${this.homeLocale === 1 ? 'Home Rec: ' : '首页推荐：'}${this.recModeLabel()}` });
    await this.loadHomeContent();
  }

  async toggleRecStyle(): Promise<void> {
    this.homeRecStyle = !this.homeRecStyle;
    await settingsStore.put(HawkConfig.HOME_REC_STYLE, this.homeRecStyle);
    promptAction.showToast({
      message: this.homeRecStyle
        ? (this.homeLocale === 1 ? 'Grid View' : '首页多行网格排版')
        : (this.homeLocale === 1 ? 'Row View' : '首页单行横滑排版')
    });
  }

  async selectSite(source: SourceBean): Promise<void> {
    this.showSiteDialog = false;
    await apiConfigService.setHomeSource(source);
    this.sourceName = source.name;
    this.activeTabIndex = 0;
    this.gridItems = [];
    await this.loadHomeContent();
  }

  // -------------------------------------------------------------------------
  // Inline Category Tab (`GridFragment` 1:1 Android HomeActivity behavior)
  // -------------------------------------------------------------------------
  currentCategory(): MovieSort | undefined {
    if (this.activeTabIndex <= 0 || this.activeTabIndex > this.categories.length) {
      return undefined;
    }
    return this.categories[this.activeTabIndex - 1];
  }

  activeFilterCount(): number {
    return Object.keys(this.gridFilters).length;
  }

  async onCategoryTabClick(tabIndex: number): Promise<void> {
    if (tabIndex === 0) {
      this.activeTabIndex = 0;
      this.showFilterDialog = false;
      return;
    }
    if (this.activeTabIndex === tabIndex) {
      // Android behavior: clicking the already-selected category tab opens filter dialog if available
      const cat = this.currentCategory();
      if (cat !== undefined && cat.filters.length > 0) {
        this.showFilterDialog = true;
      } else {
        await this.loadGridPage(1, false);
      }
      return;
    }
    this.activeTabIndex = tabIndex;
    this.gridFilters = {};
    this.showFilterDialog = false;
    await this.loadGridPage(1, false);
  }

  async loadGridPage(page: number, append: boolean): Promise<void> {
    const source = apiConfigService.state.homeSource;
    const cat = this.currentCategory();
    if (source === undefined || cat === undefined) {
      return;
    }
    const seq = ++this.gridRequestSeq;
    this.gridLoading = true;
    if (!append) {
      this.gridItems = [];
    }
    this.gridStatus = `${cat.sortName} · 第 ${page} 页加载中...`;
    try {
      const res = await sourceService.getCategoryList(source, cat.sortId, page, this.gridFilters);
      if (seq !== this.gridRequestSeq) {
        return;
      }
      this.gridPage = res.page > 0 ? res.page : page;
      this.gridPageCount = res.pagecount > 0 ? res.pagecount : this.gridPage;
      this.gridItems = append ? this.gridItems.concat(res.list) : res.list;
      this.gridStatus = `${cat.sortName} · ${this.gridItems.length} 条 (${this.gridPage}/${this.gridPageCount})`;
    } catch (error) {
      if (seq === this.gridRequestSeq) {
        this.gridStatus = `加载失败：${errorMessage(error)}`;
      }
    } finally {
      if (seq === this.gridRequestSeq) {
        this.gridLoading = false;
      }
    }
  }

  async loadNextGridPage(): Promise<void> {
    if (this.gridLoading) {
      return;
    }
    if (this.gridPage >= this.gridPageCount && this.gridPageCount > 0) {
      promptAction.showToast({ message: '没有更多内容了' });
      return;
    }
    await this.loadGridPage(this.gridPage + 1, true);
  }

  selectFilterValue(key: string, value: string): void {
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.gridFilters)) {
      if (k !== key) {
        next[k] = this.gridFilters[k];
      }
    }
    if (value.length > 0 && this.gridFilters[key] !== value) {
      next[key] = value;
    }
    this.gridFilters = next;
  }

  openVodItem(vod: VodInfo, fromHistory: boolean): void {
    if (fromHistory && this.hotVodDelete) {
      if (vod.sourceKey !== undefined) {
        vodDataStore.deleteVodRecord(vod.sourceKey, vod.id);
      }
      this.loadWatchHistoryRecommendations();
      return;
    }
    if (vod.id.startsWith('msearch:') || vod.id.length === 0) {
      const keyword = vod.id.startsWith('msearch:') ? vod.id.substring(8) : vod.name;
      router.pushUrl({ url: 'pages/FastSearch', params: { keyword } });
      return;
    }
    if (vod.sourceKey === '_drive' && vod.rawUrl !== undefined && vod.rawUrl.length > 0) {
      router.pushUrl({
        url: 'pages/Play',
        params: {
          sourceKey: '_drive',
          vodId: vod.id,
          playFlag: vod.playFlag || 'drive',
          playIndex: `${vod.playIndex}`,
          playUrl: vod.rawUrl,
          rawUrl: vod.rawUrl,
          episodeName: vod.playNote || vod.name
        }
      });
      return;
    }
    const targetSourceKey = vod.sourceKey && vod.sourceKey.length > 0
      ? vod.sourceKey
      : (apiConfigService.state.homeSource?.key || '');
    if (targetSourceKey.length === 0 || apiConfigService.state.sourceBeanList[targetSourceKey] === undefined) {
      router.pushUrl({ url: 'pages/FastSearch', params: { keyword: vod.name } });
      return;
    }
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey: targetSourceKey,
        vodId: vod.id,
        vodName: vod.name,
        vodPic: vod.pic || ''
      }
    });
  }

  resolveSourceBadge(vod: VodInfo): string {
    if (vod.sourceKey !== undefined && vod.sourceKey.length > 0) {
      const s = apiConfigService.state.sourceBeanList[vod.sourceKey];
      if (s !== undefined) {
        return s.name;
      }
    }
    return vod.year !== undefined && vod.year > 0 ? `${vod.year}` : '';
  }

  @Builder
  topIconButton(icon: Resource, onTap: () => void) {
    Row() {
      Image(icon)
        .width(20)
        .height(20)
        .fillColor('#FFFFFF')
    }
    .width(34)
    .height(34)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor('#55000000')
    .borderRadius(17)
    .focusable(true)
    .onClick(() => onTap())
  }

  build() {
    Stack() {
      // 1. Full-bleed Android `app_bg` / user wallpaper
      AppBackdrop({ wallpaperUrl: this.wallpaperUrl })

      // 2. Main vertical container (`activity_home.xml`)
      Column() {
        // --- Top Bar (`topLayout`) ---
        Row({ space: 10 }) {
          Row()
            .width(4)
            .height(22)
            .backgroundColor(this.theme().primary)
            .borderRadius(2)

          Text(this.showSource ? this.sourceName : 'TVBox')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .focusable(true)
            .onClick(() => {
              if (this.sources.length > 0) {
                this.showSiteDialog = true;
              } else {
                router.pushUrl({ url: 'pages/Settings' });
              }
            })
            .gesture(
              LongPressGesture()
                .onAction(() => {
                  promptAction.showToast({ message: '正在重新加载数据源配置...' });
                  this.loadConfiguredApi(false);
                })
            )

          this.topIconButton(
            this.networkOnline ? $r('app.media.hm_wifi') : $r('app.media.hm_wifi_no'),
            () => {
              this.updateNetworkStatus();
              promptAction.showToast({
                message: this.networkOnline
                  ? `网络正常 · 远程控制 ${localServerService.getLanUrl()}`
                  : '当前网络不可用'
              });
            }
          )

          if (this.homeSearchPosition) {
            this.topIconButton($r('app.media.hm_search'), () => {
              router.pushUrl({ url: this.fastSearchMode ? 'pages/FastSearch' : 'pages/Search' });
            })
          }

          if (this.activeTabIndex === 0) {
            this.topIconButton(
              this.homeRecStyle ? $r('app.media.hm_up_down') : $r('app.media.hm_left_right'),
              () => this.toggleRecStyle()
            )
          }

          this.topIconButton($r('app.media.hm_drawer'), () => {
            router.pushUrl({ url: 'pages/Apps' });
          })

          if (this.homeMenuPosition) {
            this.topIconButton($r('app.media.hm_settings'), () => {
              router.pushUrl({ url: 'pages/Settings' });
            })
          }

          Text(this.currentClock)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .margin({ left: 4 })
        }
        .width('100%')
        .height(44)
        .padding({ left: 24, right: 24 })
        .margin({ top: 10 })
        .alignItems(VerticalAlign.Center)

        // --- Category Tab Strip (`mGridViewCategory`: 首页 + Categories) ---
        Scroll() {
          Row({ space: 6 }) {
            // Tab 0: 首页
            Row() {
              Text(this.homeLocale === 1 ? 'Home' : '首页')
                .fontSize(16)
                .fontWeight(this.activeTabIndex === 0 ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.activeTabIndex === 0 ? '#FFFFFF' : '#B3FFFFFF')
            }
            .height(34)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.activeTabIndex === 0 ? this.theme().primary40 : Color.Transparent)
            .borderRadius(17)
            .border(this.activeTabIndex === 0 ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
            .focusable(true)
            .onClick(() => this.onCategoryTabClick(0))

            // Tabs 1..N: Site categories
            ForEach(this.categories, (cat: MovieSort, idx: number) => {
              Row({ space: 4 }) {
                Text(cat.sortName)
                  .fontSize(16)
                  .fontWeight(this.activeTabIndex === idx + 1 ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.activeTabIndex === idx + 1 ? '#FFFFFF' : '#B3FFFFFF')
                if (cat.filters.length > 0 && this.activeTabIndex === idx + 1) {
                  Image($r('app.media.icon_filter'))
                    .width(15)
                    .height(15)
                    .fillColor(this.activeFilterCount() > 0 ? this.theme().primary : '#FFFFFF')
                }
              }
              .height(34)
              .padding({ left: 14, right: 14 })
              .backgroundColor(this.activeTabIndex === idx + 1 ? this.theme().primary40 : Color.Transparent)
              .borderRadius(17)
              .border(this.activeTabIndex === idx + 1 ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
              .focusable(true)
              .onClick(() => this.onCategoryTabClick(idx + 1))
            }, (cat: MovieSort) => `${cat.sortId}_${cat.sortName}`)
          }
          .padding({ left: 24, right: 24 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(40)
        .margin({ top: 4 })

        // --- ViewPager Body: Tab 0 (`UserFragment`) vs Tabs 1..N (`GridFragment`) ---
        if (this.activeTabIndex === 0) {
          Column() {
            // Android `tvUserHome` horizontal translucent action pills
            Scroll() {
              Row({ space: 10 }) {
                ForEach(this.userActionButtons(), (btn: HomeActionBtn) => {
                  Row({ space: 8 }) {
                    Image(btn.icon)
                      .width(24)
                      .height(24)
                      .fillColor('#FFFFFF')
                    Text(btn.label)
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#E6FFFFFF')
                  }
                  .height(54)
                  .constraintSize({ minWidth: 96 })
                  .padding({ left: 14, right: 16 })
                  .justifyContent(FlexAlign.Center)
                  .alignItems(VerticalAlign.Center)
                  .backgroundColor('#803D3D3D')
                  .borderRadius(10)
                  .focusable(true)
                  .onClick(() => router.pushUrl({ url: btn.page }))
                  .gesture(
                    LongPressGesture()
                      .onAction(() => {
                        if (btn.key === 'history') {
                          this.cycleHomeRecMode();
                        }
                      })
                  )
                }, (btn: HomeActionBtn) => btn.key)
              }
              .padding({ left: 24, right: 24 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
            .height(62)
            .margin({ top: 4 })

            // Recommendation mode & status strip
            Row() {
              Text(this.recModeLabel())
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor('#E6FFFFFF')
                .padding({ left: 10, right: 10, top: 3, bottom: 3 })
                .backgroundColor('#66000000')
                .borderRadius(6)
                .onClick(() => this.cycleHomeRecMode())
              if (this.hotVodDelete) {
                Text(this.homeLocale === 1 ? 'Tap card to delete · Back to exit' : '删除模式：点击卡片删除，返回键退出')
                  .fontSize(12)
                  .fontColor('#FCA5A5')
                  .margin({ left: 10 })
              }
              Blank()
              Text(this.contentLoading ? '加载中...' : (this.contentStatus.length > 0 ? this.contentStatus : this.statusText))
                .fontSize(12)
                .fontColor('#B3FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .padding({ left: 24, right: 24, top: 4, bottom: 4 })
            .alignItems(VerticalAlign.Center)

            // Poster strip (`tvHotListForLine`) OR 5-column Grid (`tvHotListForGrid`)
            if (this.recommendations.length === 0) {
              Column({ space: 8 }) {
                Image($r('app.media.icon_empty'))
                  .width(48)
                  .height(48)
                  .fillColor('#80FFFFFF')
                Text(this.contentLoading ? '正在加载推荐内容...' : '暂无推荐内容，可点击左上角换源或进入设置配置数据源')
                  .fontSize(14)
                  .fontColor('#B3FFFFFF')
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else if (!this.homeRecStyle) {
              // Single-row large horizontal poster strip (Android default `tvHotListForLine`)
              Scroll() {
                Row({ space: 14 }) {
                  ForEach(this.recommendations, (vod: VodInfo, idx: number) => {
                    VodPosterCard({
                      item: vod,
                      cardWidth: 146,
                      cardHeight: 196,
                      topBadge: this.resolveSourceBadge(vod),
                      deleteMode: this.homeRec === 2 && this.hotVodDelete,
                      accentColor: this.theme().primary,
                      onCardClick: () => this.openVodItem(vod, this.homeRec === 2),
                      onCardLongPress: () => {
                        if (this.homeRec === 2) {
                          this.hotVodDelete = !this.hotVodDelete;
                        } else {
                          router.pushUrl({ url: 'pages/FastSearch', params: { keyword: vod.name } });
                        }
                      }
                    })
                  }, (vod: VodInfo, idx: number) => `${vod.sourceKey || ''}_${vod.id}_${idx}`)
                }
                .padding({ left: 24, right: 24, top: 6, bottom: 12 })
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
              .layoutWeight(1)
              .align(Alignment.TopStart)
            } else {
              // Multi-row 5-column poster grid (`tvHotListForGrid`)
              Grid() {
                ForEach(this.recommendations, (vod: VodInfo, idx: number) => {
                  GridItem() {
                    VodPosterCard({
                      item: vod,
                      cardWidth: 0,
                      cardHeight: 174,
                      topBadge: this.resolveSourceBadge(vod),
                      deleteMode: this.homeRec === 2 && this.hotVodDelete,
                      accentColor: this.theme().primary,
                      onCardClick: () => this.openVodItem(vod, this.homeRec === 2),
                      onCardLongPress: () => {
                        if (this.homeRec === 2) {
                          this.hotVodDelete = !this.hotVodDelete;
                        } else {
                          router.pushUrl({ url: 'pages/FastSearch', params: { keyword: vod.name } });
                        }
                      }
                    })
                  }
                }, (vod: VodInfo, idx: number) => `${vod.sourceKey || ''}_${vod.id}_${idx}`)
              }
              .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
              .columnsGap(12)
              .rowsGap(12)
              .width('100%')
              .layoutWeight(1)
              .padding({ left: 24, right: 24, top: 4, bottom: 12 })
            }
          }
          .width('100%')
          .layoutWeight(1)
        } else {
          // --- Inline Category Grid (`fragment_grid.xml`) ---
          Column() {
            Row({ space: 8 }) {
              Text(this.gridStatus)
                .fontSize(12)
                .fontColor('#CCFFFFFF')
                .layoutWeight(1)
              if (this.currentCategory() !== undefined && this.currentCategory()!.filters.length > 0) {
                Row({ space: 4 }) {
                  Image($r('app.media.icon_filter'))
                    .width(14)
                    .height(14)
                    .fillColor('#FFFFFF')
                  Text(this.activeFilterCount() > 0 ? `筛选 (${this.activeFilterCount()})` : '筛选')
                    .fontSize(12)
                    .fontColor('#FFFFFF')
                }
                .height(28)
                .padding({ left: 10, right: 10 })
                .backgroundColor(this.activeFilterCount() > 0 ? this.theme().primary70 : '#803D3D3D')
                .borderRadius(14)
                .onClick(() => this.showFilterDialog = true)
              }
            }
            .width('100%')
            .padding({ left: 24, right: 24, top: 2, bottom: 6 })
            .alignItems(VerticalAlign.Center)

            if (this.gridItems.length === 0) {
              Column({ space: 8 }) {
                Image($r('app.media.icon_empty'))
                  .width(48)
                  .height(48)
                  .fillColor('#80FFFFFF')
                Text(this.gridLoading ? '正在加载分类内容...' : (this.gridStatus.length > 0 ? this.gridStatus : '该分类暂无内容'))
                  .fontSize(14)
                  .fontColor('#B3FFFFFF')
                  .padding({ left: 24, right: 24 })
                  .textAlign(TextAlign.Center)
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else {
              Grid() {
                ForEach(this.gridItems, (vod: VodInfo, idx: number) => {
                  GridItem() {
                    VodPosterCard({
                      item: vod,
                      cardWidth: 0,
                      cardHeight: 174,
                      topBadge: vod.year !== undefined && vod.year > 0 ? `${vod.year}` : (vod.area || ''),
                      secondaryBadge: vod.lang || '',
                      accentColor: this.theme().primary,
                      onCardClick: () => this.openVodItem(vod, false),
                      onCardLongPress: () => {
                        router.pushUrl({ url: 'pages/FastSearch', params: { keyword: vod.name } });
                      }
                    })
                  }
                }, (vod: VodInfo, idx: number) => `g_${vod.id}_${vod.name}_${idx}`)
              }
              .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
              .columnsGap(12)
              .rowsGap(12)
              .width('100%')
              .layoutWeight(1)
              .padding({ left: 24, right: 24, bottom: 12 })
              .onReachEnd(() => this.loadNextGridPage())
            }
          }
          .width('100%')
          .layoutWeight(1)
        }
      }
      .width('100%')
      .height('100%')

      // --- Modal 1: Android Site Switch Dialog (`dialog_select.xml`) ---
      if (this.showSiteDialog) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#80000000')
            .onClick(() => this.showSiteDialog = false)

          Column() {
            Row() {
              Row().width(4).height(18).backgroundColor(this.theme().primary).borderRadius(2)
              Text(`选择数据源 (${this.sources.length})`)
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
                .margin({ left: 8 })
                .layoutWeight(1)
              Text('关闭')
                .fontSize(13)
                .fontColor('#CCFFFFFF')
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .backgroundColor('#663D3D3D')
                .borderRadius(8)
                .onClick(() => this.showSiteDialog = false)
            }
            .width('100%')
            .margin({ bottom: 12 })

            Grid() {
              ForEach(this.sources, (src: SourceBean) => {
                GridItem() {
                  Row() {
                    Text(src.name)
                      .fontSize(13)
                      .fontColor('#FFFFFF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  }
                  .width('100%')
                  .height(38)
                  .padding({ left: 10, right: 10 })
                  .backgroundColor(src.key === this.loadedHomeKey ? this.theme().primary70 : '#803D3D3D')
                  .borderRadius(8)
                  .border(src.key === this.loadedHomeKey ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
                  .onClick(() => this.selectSite(src))
                }
              }, (src: SourceBean) => src.key)
            }
            .columnsTemplate('1fr 1fr 1fr')
            .columnsGap(8)
            .rowsGap(8)
            .width('100%')
            .height('78%')
          }
          .width('72%')
          .height('76%')
          .padding(18)
          .backgroundColor(this.theme().dialogBg)
          .borderRadius(12)
          .border({ width: 1, color: '#33FFFFFF' })
        }
        .width('100%')
        .height('100%')
      }

      // --- Modal 2: Android Category Filter Dialog (`dialog_grid_filter.xml`) ---
      if (this.showFilterDialog && this.currentCategory() !== undefined) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#80000000')
            .onClick(() => this.showFilterDialog = false)

          Column() {
            Row() {
              Row().width(4).height(18).backgroundColor(this.theme().primary).borderRadius(2)
              Text(`${this.currentCategory()!.sortName} · 筛选`)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
                .margin({ left: 8 })
                .layoutWeight(1)
              Button('重置')
                .height(30)
                .fontSize(12)
                .backgroundColor('#803D3D3D')
                .fontColor('#FFFFFF')
                .margin({ right: 8 })
                .onClick(() => {
                  this.gridFilters = {};
                  this.showFilterDialog = false;
                  this.loadGridPage(1, false);
                })
              Button('确定')
                .height(30)
                .fontSize(12)
                .backgroundColor(this.theme().primary)
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.showFilterDialog = false;
                  this.loadGridPage(1, false);
                })
            }
            .width('100%')
            .margin({ bottom: 12 })

            Scroll() {
              Column({ space: 10 }) {
                ForEach(this.currentCategory()!.filters, (filter: SortFilter) => {
                  Row({ space: 8 }) {
                    Text(filter.name)
                      .fontSize(13)
                      .fontColor('#CCFFFFFF')
                      .width(64)
                    Scroll() {
                      Row({ space: 6 }) {
                        ForEach(filter.values, (val: SortFilterValue) => {
                          Text(val.name)
                            .fontSize(12)
                            .fontColor('#FFFFFF')
                            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                            .backgroundColor(this.gridFilters[filter.key] === val.value ? this.theme().primary70 : '#803D3D3D')
                            .borderRadius(12)
                            .border(this.gridFilters[filter.key] === val.value ? { width: 1, color: '#FFFFFF' } : { width: 0 })
                            .onClick(() => this.selectFilterValue(filter.key, val.value))
                        }, (val: SortFilterValue) => `${filter.key}_${val.value}`)
                      }
                    }
                    .scrollable(ScrollDirection.Horizontal)
                    .scrollBar(BarState.Off)
                    .layoutWeight(1)
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)
                }, (filter: SortFilter) => filter.key)
              }
            }
            .layoutWeight(1)
            .width('100%')
          }
          .width('76%')
          .height('68%')
          .padding(18)
          .backgroundColor('#EB2A2C32')
          .borderRadius(12)
          .border({ width: 1, color: '#33FFFFFF' })
        }
        .width('100%')
        .height('100%')
      }

      // --- Modal 3: Config Load Error Retry (`dialog_tip.xml`) ---
      if (this.tipVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#80000000')
            .onClick(() => this.tipVisible = false)

          Column({ space: 12 }) {
            Text('配置加载提示')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text(this.tipMessage)
              .fontSize(13)
              .fontColor('#CCFFFFFF')
              .maxLines(4)
            Row({ space: 10 }) {
              Button('重试')
                .height(36)
                .layoutWeight(1)
                .backgroundColor(this.theme().primary)
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.tipVisible = false;
                  this.loadConfiguredApi(false);
                })
              Button('去设置')
                .height(36)
                .layoutWeight(1)
                .backgroundColor('#803D3D3D')
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.tipVisible = false;
                  router.pushUrl({ url: 'pages/Settings' });
                })
            }
            .width('100%')
          }
          .width('46%')
          .padding(20)
          .backgroundColor(this.theme().dialogBg)
          .borderRadius(12)
          .border({ width: 1, color: '#33FFFFFF' })
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }
}
