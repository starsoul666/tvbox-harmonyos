import router from '@ohos.router';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceBean, SourceSearchResult, VodInfo } from '../models/TvBoxModels';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { searchSourceStore } from '../services/SearchSourceStore';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { SearchHistoryItem, vodDataStore } from '../services/VodDataStore';
import { errorMessage } from '../utils/ErrorUtil';

interface ScopeOption {
  key: string;
  label: string;
}

@Entry
@Component
struct SearchPage {
  private searchSeq: number = 0;
  private suggestTimer: number = -1;

  @State keyword: string = '';
  @State histories: SearchHistoryItem[] = [];
  @State hotWords: string[] = [];
  @State suggestions: string[] = [];
  @State groups: SourceSearchResult[] = [];
  @State searching: boolean = false;
  @State statusText: string = '';
  @State sources: SourceBean[] = [];
  @State checkedKeys: string[] = [];
  @State showSourcePicker: boolean = false;
  @State showScopePicker: boolean = false;
  @State showKeypad: boolean = false;
  @State fastSearchMode: boolean = false;
  @State thumbnailView: boolean = true;
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;
  /** Android `SEARCH_FILTER_KEY`: '' = global, 'filter__home' = home source, or specific siteKey. */
  @State filterScopeKey: string = '';

  private readonly keypadChars: string[] = [
    'A', 'B', 'C', 'D', 'E', 'F',
    'G', 'H', 'I', 'J', 'K', 'L',
    'M', 'N', 'O', 'P', 'Q', 'R',
    'S', 'T', 'U', 'V', 'W', 'X',
    'Y', 'Z', '0', '1', '2', '3',
    '4', '5', '6', '7', '8', '9'
  ];

  aboutToAppear(): void {
    this.initPage();
  }

  aboutToDisappear(): void {
    this.searchSeq++;
    if (this.suggestTimer !== -1) {
      clearTimeout(this.suggestTimer);
      this.suggestTimer = -1;
    }
  }

  onBackPress(): boolean {
    if (this.showScopePicker) {
      this.showScopePicker = false;
      return true;
    }
    if (this.showSourcePicker) {
      this.showSourcePicker = false;
      return true;
    }
    if (this.groups.length > 0) {
      this.searchSeq++;
      this.searching = false;
      this.groups = [];
      return true;
    }
    return false;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.statusText = this.labels().searchInitialStatus;
    this.fastSearchMode = await settingsStore.get<boolean>(HawkConfig.FAST_SEARCH_MODE, false);
    this.thumbnailView = (await settingsStore.get<number>(HawkConfig.SEARCH_VIEW, 1)) === 1;
    this.filterScopeKey = await settingsStore.get<string>(HawkConfig.SEARCH_FILTER_KEY, '');
    this.sources = searchSourceStore.searchableSources();
    this.checkedKeys = await searchSourceStore.getCheckedKeys();
    this.refreshHistory();
    this.loadHotSearch();
    const rawParams = router.getParams();
    if (rawParams !== undefined) {
      const params = rawParams as Record<string, string>;
      if (params['keyword'] !== undefined && String(params['keyword']).trim().length > 0) {
        this.keyword = String(params['keyword']);
        this.submitSearch();
      }
    }
  }

  private async loadHotSearch(): Promise<void> {
    this.hotWords = await sourceService.fetchHotSearch();
  }

  private scheduleSuggestions(text: string): void {
    if (this.suggestTimer !== -1) {
      clearTimeout(this.suggestTimer);
      this.suggestTimer = -1;
    }
    const trimmed = text.trim();
    if (trimmed.length === 0) {
      this.suggestions = [];
      return;
    }
    this.suggestTimer = setTimeout(async () => {
      const list = await sourceService.fetchSmartSuggestions(trimmed);
      if (this.keyword.trim() === trimmed) {
        this.suggestions = list;
      }
    }, 280);
  }

  refreshHistory(): void {
    this.histories = vodDataStore.getSearchHistory().reverse();
  }

  isChecked(source: SourceBean): boolean {
    return this.checkedKeys.includes(source.key);
  }

  async toggleSource(source: SourceBean): Promise<void> {
    const next = this.isChecked(source)
      ? this.checkedKeys.filter((key: string) => key !== source.key)
      : this.checkedKeys.concat([source.key]);
    this.checkedKeys = next;
    await searchSourceStore.setCheckedKeys(next);
  }

  async selectAllSources(): Promise<void> {
    this.checkedKeys = this.sources.map((source: SourceBean) => source.key);
    await searchSourceStore.setCheckedKeys(this.checkedKeys);
  }

  async selectNoSources(): Promise<void> {
    this.checkedKeys = [];
    await searchSourceStore.setCheckedKeys(this.checkedKeys);
  }

  scopeOptions(): ScopeOption[] {
    const list: ScopeOption[] = [
      { key: '', label: this.localeSelect === 1 ? 'Global Search' : '全局搜索' }
    ];
    const home = apiConfigService.state.homeSource;
    if (home !== undefined) {
      list.push({
        key: 'filter__home',
        label: this.localeSelect === 1 ? `Home: ${home.name}` : `默认源: ${home.name}`
      });
    }
    for (const src of this.sources) {
      if (this.checkedKeys.includes(src.key)) {
        list.push({ key: src.key, label: src.name });
      }
    }
    return list;
  }

  currentScopeLabel(): string {
    if (this.filterScopeKey.length === 0) {
      return this.localeSelect === 1 ? 'Global' : '全局搜索';
    }
    if (this.filterScopeKey === 'filter__home') {
      const home = apiConfigService.state.homeSource;
      return home !== undefined
        ? (this.localeSelect === 1 ? `Home: ${home.name}` : `默认源: ${home.name}`)
        : (this.localeSelect === 1 ? 'Home Source' : '默认源');
    }
    const found = this.sources.find((s: SourceBean) => s.key === this.filterScopeKey);
    return found !== undefined ? found.name : (this.localeSelect === 1 ? 'Global' : '全局搜索');
  }

  private resolveTargetKeys(): string[] {
    if (this.filterScopeKey === 'filter__home') {
      const home = apiConfigService.state.homeSource;
      return home !== undefined ? [home.key] : this.checkedKeys;
    }
    if (this.filterScopeKey.length > 0) {
      const exists = this.sources.some((s: SourceBean) => s.key === this.filterScopeKey);
      if (exists) {
        return [this.filterScopeKey];
      }
    }
    return this.checkedKeys;
  }

  async selectScope(key: string): Promise<void> {
    this.filterScopeKey = key;
    this.showScopePicker = false;
    await settingsStore.put(HawkConfig.SEARCH_FILTER_KEY, key);
  }

  async submitSearch(): Promise<void> {
    const value = this.keyword.trim();
    if (value.length === 0) {
      return;
    }
    vodDataStore.addSearchKeyword(value);
    this.refreshHistory();
    this.suggestions = [];

    // Android `FAST_SEARCH_MODE`: jump directly to FastSearchActivity.
    if (this.fastSearchMode) {
      router.pushUrl({
        url: 'pages/FastSearch',
        params: { keyword: value }
      });
      return;
    }

    const targetKeys = this.resolveTargetKeys();
    if (targetKeys.length === 0) {
      this.statusText = this.labels().searchNoSource;
      return;
    }

    const seq = ++this.searchSeq;
    this.searching = true;
    this.statusText = `${this.labels().searchingPrefix}${value}`;
    this.groups = [];
    let hitCount = 0;
    let errorCount = 0;
    try {
      await sourceService.searchStream(
        value,
        false,
        targetKeys,
        (item: SourceSearchResult) => {
          if (seq !== this.searchSeq) {
            return;
          }
          if (item.error !== undefined && item.error.length > 0) {
            errorCount++;
          } else if (item.result.list.length > 0) {
            hitCount += item.result.list.length;
            this.groups = this.groups.concat([item]);
          }
          this.statusText = `${this.labels().searchFoundPrefix}${hitCount}${this.labels().searchFoundMiddle}${errorCount}${this.labels().searchFoundSuffix}`;
        },
        () => seq !== this.searchSeq
      );
      if (seq === this.searchSeq && hitCount === 0) {
        this.statusText = errorCount > 0
          ? `${this.labels().searchNoResult}${this.labels().searchFoundMiddle}${errorCount}${this.labels().searchFoundSuffix}`
          : this.labels().searchNoResult;
      }
    } catch (error) {
      if (seq === this.searchSeq) {
        this.statusText = `${this.labels().searchFailedPrefix}${errorMessage(error as Error)}`;
      }
    } finally {
      if (seq === this.searchSeq) {
        this.searching = false;
      }
    }
  }

  cancelSearch(): void {
    this.searchSeq++;
    this.searching = false;
  }

  openDetail(sourceKey: string, vodId: string): void {
    router.pushUrl({
      url: 'pages/Detail',
      params: { sourceKey, vodId }
    });
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    appearanceService.setLocale(this.localeSelect);
    return appearanceService.featureLabels();
  }

  private hotBadge(index: number): string {
    const badges: string[] = ['🥇', '🥈', '🥉', '4', '5', '6', '7', '8', '9', '10'];
    return index < badges.length ? badges[index] : `${index + 1}`;
  }

  @Builder
  scopeModal() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => this.showScopePicker = false)

      Column() {
        Text(this.localeSelect === 1 ? 'Search Scope' : '搜索范围')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
          .margin({ bottom: 12 })
        Scroll() {
          Column() {
            ForEach(this.scopeOptions(), (opt: ScopeOption) => {
              Row() {
                Text(opt.label)
                  .fontSize(14)
                  .fontColor(this.theme().text)
                  .layoutWeight(1)
                if (opt.key === this.filterScopeKey) {
                  Text('✓')
                    .fontSize(15)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.theme().primary)
                }
              }
              .width('100%')
              .height(42)
              .padding({ left: 12, right: 12 })
              .backgroundColor(opt.key === this.filterScopeKey ? this.theme().cardActiveBg : this.theme().fieldBg)
              .borderRadius(8)
              .margin({ bottom: 6 })
              .onClick(() => this.selectScope(opt.key))
            }, (opt: ScopeOption) => opt.key)
          }
        }
        .layoutWeight(1)
        .width('100%')
      }
      .width(380)
      .height('70%')
      .padding(20)
      .backgroundColor(this.theme().cardBg)
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack() {
      Column() {
        Row() {
          Text(this.labels().back)
            .fontSize(18)
            .fontColor(this.theme().text)
            .focusable(true)
            .onClick(() => router.back())
          Row()
            .width(5)
            .height(22)
            .backgroundColor(this.theme().primary)
            .borderRadius(3)
            .margin({ left: 14 })
          Text(this.labels().searchTitle)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .margin({ left: 10 })
            .layoutWeight(1)
          Button(this.currentScopeLabel())
            .height(34)
            .fontSize(13)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.showScopePicker = true)
          Button(`${this.labels().searchSourcesButtonPrefix}${this.checkedKeys.length}/${this.sources.length}`)
            .height(34)
            .fontSize(13)
            .margin({ left: 8 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.sources.length > 0)
            .onClick(() => this.showSourcePicker = !this.showSourcePicker)
          Button(this.showKeypad ? (this.localeSelect === 1 ? 'Hide Keys' : '隐藏键盘') : (this.localeSelect === 1 ? 'TV Keys' : '遥控键盘'))
            .height(34)
            .fontSize(13)
            .margin({ left: 8 })
            .backgroundColor(this.showKeypad ? this.theme().primary : this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.showKeypad = !this.showKeypad)
          Button(this.labels().fastSearchButton)
            .height(34)
            .fontSize(13)
            .margin({ left: 8 })
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .onClick(() => router.pushUrl({ url: 'pages/FastSearch', params: { keyword: this.keyword } }))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row() {
          TextInput({ text: this.keyword, placeholder: this.labels().searchInputPlaceholder })
            .height(46)
            .fontSize(16)
            .fontColor(this.theme().text)
            .placeholderColor(this.theme().subtleText)
            .backgroundColor(this.theme().fieldBg)
            .borderRadius(10)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.keyword = value;
              this.scheduleSuggestions(value);
            })
            .onSubmit(() => this.submitSearch())
          if (this.searching) {
            Button(this.localeSelect === 1 ? 'Stop' : '停止')
              .height(46)
              .margin({ left: 10 })
              .backgroundColor(this.theme().panelBg)
              .fontColor(this.theme().warningText)
              .onClick(() => this.cancelSearch())
          } else {
            Button(this.labels().searchButton)
              .height(46)
              .margin({ left: 10 })
              .backgroundColor(this.theme().primary)
              .fontColor('#ffffff')
              .onClick(() => this.submitSearch())
          }
        }
        .width('100%')
        .margin({ top: 12 })

        if (this.suggestions.length > 0 && this.groups.length === 0) {
          Scroll() {
            Row() {
              ForEach(this.suggestions, (word: string) => {
                Text(word)
                  .fontSize(13)
                  .fontColor(this.theme().text)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .margin({ right: 8 })
                  .backgroundColor(this.theme().cardActiveBg)
                  .borderRadius(14)
                  .onClick(() => {
                    this.keyword = word;
                    this.submitSearch();
                  })
              }, (word: string) => word)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .height(36)
          .margin({ top: 8 })
        }

        Text(this.statusText)
          .fontSize(13)
          .fontColor(this.theme().mutedText)
          .margin({ top: 8 })
          .width('100%')

        if (this.showSourcePicker) {
          Column() {
            Row() {
              Text(this.labels().searchSourceTitle).fontSize(15).fontColor(this.theme().text).layoutWeight(1)
              Button(this.labels().selectAll).height(30).fontSize(12).onClick(() => this.selectAllSources())
              Button(this.labels().selectNone).height(30).fontSize(12).margin({ left: 8 }).onClick(() => this.selectNoSources())
              Text(this.labels().close)
                .fontSize(13)
                .fontColor(this.theme().warningText)
                .margin({ left: 12 })
                .onClick(() => this.showSourcePicker = false)
            }
            .width('100%')
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.sources, (source: SourceBean) => {
                Text(source.name)
                  .fontSize(12)
                  .fontColor(this.theme().text)
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .margin({ right: 8, top: 6 })
                  .backgroundColor(this.isChecked(source) ? this.theme().primary : this.theme().panelBg)
                  .borderRadius(8)
                  .onClick(() => this.toggleSource(source))
              }, (source: SourceBean) => source.key)
            }
            .width('100%')
          }
          .width('100%')
          .padding(12)
          .margin({ top: 10 })
          .backgroundColor(this.theme().cardBg)
          .borderRadius(12)
        }

        if (this.showKeypad && this.groups.length === 0) {
          Column() {
            Grid() {
              ForEach(this.keypadChars, (ch: string) => {
                GridItem() {
                  Text(ch)
                    .width('100%')
                    .height(34)
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.theme().text)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(this.theme().panelBg)
                    .borderRadius(6)
                    .onClick(() => {
                      this.keyword = `${this.keyword}${ch}`;
                      this.scheduleSuggestions(this.keyword);
                    })
                }
              }, (ch: string) => ch)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr')
            .columnsGap(6)
            .rowsGap(6)
            .width('100%')
            .height(114)
            Row({ space: 8 }) {
              Button(this.localeSelect === 1 ? 'Backspace' : '退格')
                .height(32)
                .fontSize(12)
                .backgroundColor(this.theme().panelBg)
                .fontColor(this.theme().text)
                .onClick(() => {
                  if (this.keyword.length > 0) {
                    this.keyword = this.keyword.substring(0, this.keyword.length - 1);
                    this.scheduleSuggestions(this.keyword);
                  }
                })
              Button(this.localeSelect === 1 ? 'Clear' : '清空')
                .height(32)
                .fontSize(12)
                .backgroundColor(this.theme().panelBg)
                .fontColor(this.theme().text)
                .onClick(() => {
                  this.keyword = '';
                  this.suggestions = [];
                })
            }
            .margin({ top: 6 })
          }
          .width('100%')
          .padding(10)
          .margin({ top: 8 })
          .backgroundColor(this.theme().cardBg)
          .borderRadius(12)
        }

        if (this.groups.length === 0) {
          Scroll() {
            Column() {
              // Hot Search Words
              if (this.hotWords.length > 0) {
                Text(this.localeSelect === 1 ? 'Trending' : '热门搜索')
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.theme().text)
                  .width('100%')
                  .margin({ top: 10 })
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.hotWords, (word: string, idx: number) => {
                    Text(`${this.hotBadge(idx)} ${word}`)
                      .fontSize(13)
                      .fontColor(this.theme().text)
                      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                      .margin({ right: 8, top: 8 })
                      .backgroundColor(this.theme().cardBg)
                      .borderRadius(14)
                      .onClick(() => {
                        this.keyword = word;
                        this.submitSearch();
                      })
                  }, (word: string, idx: number) => `hot-${idx}-${word}`)
                }
                .width('100%')
              }

              // Search History
              Row() {
                Text(this.labels().searchHistory)
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.theme().text)
                  .layoutWeight(1)
                if (this.histories.length > 0) {
                  Text(this.labels().clear)
                    .fontSize(13)
                    .fontColor(this.theme().warningText)
                    .onClick(() => {
                      vodDataStore.clearSearchKeywords();
                      this.refreshHistory();
                    })
                }
              }
              .width('100%')
              .margin({ top: 18 })

              if (this.histories.length === 0) {
                Text(this.labels().emptySearchHistory)
                  .fontSize(14)
                  .fontColor(this.theme().subtleText)
                  .margin({ top: 10 })
                  .width('100%')
              } else {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.histories, (item: SearchHistoryItem) => {
                    Text(item.searchKeyWords)
                      .fontSize(14)
                      .fontColor(this.theme().text)
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .margin({ right: 8, top: 8 })
                      .backgroundColor(this.theme().panelBg)
                      .borderRadius(16)
                      .onClick(() => {
                        this.keyword = item.searchKeyWords;
                        this.submitSearch();
                      })
                  }, (item: SearchHistoryItem) => `${item.id}`)
                }
                .width('100%')
              }
            }
            .width('100%')
          }
          .layoutWeight(1)
          .width('100%')
        } else {
          List() {
            ForEach(this.groups, (group: SourceSearchResult) => {
              ListItem() {
                Column() {
                  Row() {
                    Text(group.source.name)
                      .fontSize(16)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.theme().text)
                      .layoutWeight(1)
                    Text(`${group.result.list.length}${this.labels().resultSuffix}`)
                      .fontSize(12)
                      .fontColor(this.theme().primarySoft)
                  }
                  .width('100%')

                  if (this.thumbnailView) {
                    Flex({ wrap: FlexWrap.Wrap }) {
                      ForEach(group.result.list, (vod: VodInfo) => {
                        Column() {
                          if (vod.pic !== undefined && vod.pic.length > 0) {
                            Image(vod.pic)
                              .width('100%')
                              .height(144)
                              .borderRadius(8)
                              .objectFit(ImageFit.Cover)
                              .alt($r('app.media.app_icon'))
                          } else {
                            Column() {
                              Text(this.labels().noCover).fontSize(12).fontColor(this.theme().subtleText)
                            }
                            .width('100%')
                            .height(144)
                            .borderRadius(8)
                            .justifyContent(FlexAlign.Center)
                            .backgroundColor(this.theme().fieldBg)
                          }
                          Text(vod.name)
                            .fontSize(13)
                            .fontColor(this.theme().text)
                            .width('100%')
                            .margin({ top: 6 })
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                          Text(vod.note === undefined ? '' : vod.note)
                            .fontSize(11)
                            .fontColor(this.theme().mutedText)
                            .width('100%')
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                        }
                        .width(116)
                        .margin({ right: 10, top: 10 })
                        .focusable(true)
                        .onClick(() => this.openDetail(group.source.key, vod.id))
                      }, (vod: VodInfo, idx: number) => `${group.source.key}:${vod.id}:${idx}`)
                    }
                    .width('100%')
                  } else {
                    ForEach(group.result.list, (vod: VodInfo) => {
                      Row() {
                        Text(vod.name)
                          .fontSize(15)
                          .fontColor(this.theme().text)
                          .layoutWeight(1)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(`${vod.type || ''} ${vod.note || ''}`.trim())
                          .fontSize(12)
                          .fontColor(this.theme().mutedText)
                          .width(180)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      .width('100%')
                      .padding({ top: 9, bottom: 9 })
                      .borderColor(this.theme().panelBg)
                      .borderWidth({ bottom: 1 })
                      .onClick(() => this.openDetail(group.source.key, vod.id))
                    }, (vod: VodInfo, idx: number) => `${group.source.key}:${vod.id}:${idx}`)
                  }
                }
                .width('100%')
                .padding(14)
                .backgroundColor(this.theme().cardBg)
                .borderRadius(12)
              }
              .margin({ top: 10 })
            }, (group: SourceSearchResult) => group.source.key)
          }
          .width('100%')
          .layoutWeight(1)
          .margin({ top: 10 })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 32, right: 32, top: 20, bottom: 18 })

      if (this.showScopePicker) {
        this.scopeModal()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
