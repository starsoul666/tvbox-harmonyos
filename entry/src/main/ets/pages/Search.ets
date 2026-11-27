import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceBean, SourceSearchResult, VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { VodPosterCard } from '../components/common/VodPosterCard';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { localServerService } from '../services/LocalServerService';
import { searchSourceStore } from '../services/SearchSourceStore';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { SearchHistoryItem, vodDataStore } from '../services/VodDataStore';

interface FlatSearchResult {
  sourceKey: string;
  sourceName: string;
  vod: VodInfo;
}

const TV_KEYPAD_KEYS: string[] = [
  'A', 'B', 'C', 'D', 'E', 'F',
  'G', 'H', 'I', 'J', 'K', 'L',
  'M', 'N', 'O', 'P', 'Q', 'R',
  'S', 'T', 'U', 'V', 'W', 'X',
  'Y', 'Z', '0', '1', '2', '3',
  '4', '5', '6', '7', '8', '9'
];

/**
 * 1:1 Android `SearchActivity` (`activity_search.xml` + `layout_keyborad.xml`):
 * - Exact 3-column horizontal layout:
 *   Left (32%): Scope selector + Search input & Source Checkbox filter + Search/Clear/QR + 6x6 TV Keypad (or QR remote view)
 *   Middle (21%): Hot Search (`大家都在搜`) / Smart-box Suggestions (`搜索联想`)
 *   Right (47%): Search History Flow chips OR Streaming Search Results (List or 3-col Poster Grid per `SEARCH_VIEW`)
 */
@Entry
@Component
struct SearchPage {
  private searchSeq: number = 0;
  private suggestTimer: number = -1;

  @State keyword: string = '';
  @State scopeKey: string = '__all__'; // '__all__' | '__home__' | source.key
  @State sources: SourceBean[] = [];
  @State checkedKeys: string[] = [];
  @State historyWords: string[] = [];
  @State hotWords: string[] = [];
  @State smartSuggestions: string[] = [];
  @State results: FlatSearchResult[] = [];
  @State searching: boolean = false;
  @State showResultsPane: boolean = false;
  @State completedCount: number = 0;
  @State totalCount: number = 0;
  @State searchView: number = 1;
  @State fastSearchMode: boolean = false;
  @State showQrPanel: boolean = false;
  @State scopeDialogVisible: boolean = false;
  @State sourcePickerVisible: boolean = false;
  @State themeSelect: number = 0;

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
    if (this.scopeDialogVisible) {
      this.scopeDialogVisible = false;
      return true;
    }
    if (this.sourcePickerVisible) {
      this.sourcePickerVisible = false;
      return true;
    }
    if (this.showResultsPane) {
      this.searchSeq++;
      this.searching = false;
      this.showResultsPane = false;
      return true;
    }
    return false;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.searchView = await settingsStore.get<number>(HawkConfig.SEARCH_VIEW, 1);
    this.fastSearchMode = await settingsStore.get<boolean>(HawkConfig.FAST_SEARCH_MODE, false);
    this.scopeKey = await settingsStore.get<string>(HawkConfig.SEARCH_FILTER_KEY, '__all__');

    const all = Object.keys(apiConfigService.state.sourceBeanList)
      .map((k: string) => apiConfigService.state.sourceBeanList[k])
      .filter((s: SourceBean) => s.hide === 0 && s.searchable !== 0);
    this.sources = all;
    this.checkedKeys = await searchSourceStore.getCheckedKeys();
    this.historyWords = vodDataStore.getSearchHistory()
      .map((item: SearchHistoryItem) => item.searchKeyWords)
      .reverse();

    const params = router.getParams() as Record<string, string> | undefined;
    if (params !== undefined && params['keyword'] !== undefined && String(params['keyword']).trim().length > 0) {
      this.keyword = String(params['keyword']).trim();
      this.startSearch(this.keyword);
    }

    this.hotWords = await sourceService.fetchHotSearch();
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    return appearanceService.featureLabels();
  }

  scopeLabel(): string {
    if (this.scopeKey === '__all__') {
      return `全局搜索 (${this.checkedKeys.length}源)`;
    }
    if (this.scopeKey === '__home__') {
      return `默认源：${apiConfigService.state.homeSource?.name || '未设置'}`;
    }
    const found = this.sources.find((s: SourceBean) => s.key === this.scopeKey);
    return found !== undefined ? `指定源：${found.name}` : '全局搜索';
  }

  onKeywordInputChanged(value: string): void {
    this.keyword = value;
    if (this.suggestTimer !== -1) {
      clearTimeout(this.suggestTimer);
      this.suggestTimer = -1;
    }
    const trimmed = value.trim();
    if (trimmed.length === 0) {
      this.smartSuggestions = [];
      return;
    }
    this.suggestTimer = setTimeout(async () => {
      this.smartSuggestions = await sourceService.fetchSmartSuggestions(trimmed);
    }, 300);
  }

  async toggleCheckedSource(key: string): Promise<void> {
    if (this.checkedKeys.includes(key)) {
      this.checkedKeys = this.checkedKeys.filter((k: string) => k !== key);
    } else {
      this.checkedKeys = this.checkedKeys.concat([key]);
    }
    await this.persistCheckedSources();
  }

  async setAllChecked(checked: boolean): Promise<void> {
    this.checkedKeys = checked ? this.sources.map((s: SourceBean) => s.key) : [];
    await this.persistCheckedSources();
  }

  async persistCheckedSources(): Promise<void> {
    await searchSourceStore.setCheckedKeys(this.checkedKeys);
  }

  async selectScope(key: string): Promise<void> {
    this.scopeKey = key;
    this.scopeDialogVisible = false;
    await settingsStore.put(HawkConfig.SEARCH_FILTER_KEY, key);
  }

  async startSearch(rawKeyword: string): Promise<void> {
    const q = rawKeyword.trim();
    if (q.length === 0) {
      promptAction.showToast({ message: '请输入搜索关键词' });
      return;
    }
    this.keyword = q;
    vodDataStore.addSearchKeyword(q);
    this.historyWords = vodDataStore.getSearchHistory()
      .map((item: SearchHistoryItem) => item.searchKeyWords)
      .reverse();

    if (this.fastSearchMode) {
      router.pushUrl({ url: 'pages/FastSearch', params: { keyword: q } });
      return;
    }

    let targetKeys: string[] | undefined = undefined;
    if (this.scopeKey === '__home__' && apiConfigService.state.homeSource !== undefined) {
      targetKeys = [apiConfigService.state.homeSource.key];
    } else if (this.scopeKey !== '__all__' && this.scopeKey !== '__home__') {
      targetKeys = [this.scopeKey];
    } else if (this.checkedKeys.length > 0) {
      targetKeys = this.checkedKeys.slice();
    }

    const seq = ++this.searchSeq;
    this.showResultsPane = true;
    this.searching = true;
    this.results = [];
    this.completedCount = 0;
    this.totalCount = targetKeys !== undefined ? targetKeys.length : this.sources.length;

    try {
      await sourceService.searchStream(q, false, targetKeys, (item: SourceSearchResult) => {
        if (seq !== this.searchSeq) {
          return;
        }
        this.completedCount++;
        if (item.result.list.length > 0) {
          const next = this.results.slice();
          for (const v of item.result.list) {
            next.push({ sourceKey: item.source.key, sourceName: item.source.name, vod: v });
          }
          this.results = next;
        }
      }, () => seq !== this.searchSeq);
    } finally {
      if (seq === this.searchSeq) {
        this.searching = false;
      }
    }
  }

  openResult(entry: FlatSearchResult): void {
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey: entry.sourceKey,
        vodId: entry.vod.id,
        vodName: entry.vod.name,
        vodPic: entry.vod.pic || ''
      }
    });
  }

  build() {
    Stack() {
      AppBackdrop()

      // --- Exact Android 3-Column Horizontal Layout (`activity_search.xml`) ---
      Row({ space: 12 }) {
        // Column 1 (Left ~32%): Scope + Input + Action row + TV Keypad / QR Remote
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Row() {
              Image($r('app.media.v_back')).width(18).height(18).fillColor('#FFFFFF')
            }
            .width(34).height(34).justifyContent(FlexAlign.Center)
            .backgroundColor('#733D3D3D').borderRadius(10)
            .onClick(() => router.back())

            Text(this.scopeLabel())
              .height(34).layoutWeight(1).fontSize(13).fontColor('#FFFFFF')
              .textAlign(TextAlign.Center).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 8, right: 8 })
              .backgroundColor('#733D3D3D').borderRadius(10)
              .onClick(() => this.scopeDialogVisible = true)
          }.width('100%')

          Row({ space: 6 }) {
            TextInput({ text: this.keyword, placeholder: '输入片名/首字母...' })
              .height(38).layoutWeight(1).fontSize(14).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
              .backgroundColor('#66000000').borderRadius(8).border({ width: 1, color: '#40FFFFFF' })
              .onChange((val: string) => this.onKeywordInputChanged(val))
              .onSubmit(() => this.startSearch(this.keyword))

            Row() {
              Image($r('app.media.icon_filter')).width(18).height(18).fillColor('#FFFFFF')
            }
            .width(38).height(38).justifyContent(FlexAlign.Center)
            .backgroundColor('#733D3D3D').borderRadius(10)
            .onClick(() => this.sourcePickerVisible = true)
          }.width('100%')

          Row({ space: 6 }) {
            Text('搜索')
              .height(34).layoutWeight(1).fontSize(13).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              .textAlign(TextAlign.Center).backgroundColor(this.theme().primary70).borderRadius(10)
              .onClick(() => this.startSearch(this.keyword))

            Text('清空')
              .height(34).layoutWeight(1).fontSize(13).fontColor('#FFFFFF')
              .textAlign(TextAlign.Center).backgroundColor('#733D3D3D').borderRadius(10)
              .onClick(() => {
                this.keyword = '';
                this.smartSuggestions = [];
              })

            Text(this.showQrPanel ? '键盘' : '扫码')
              .height(34).width(54).fontSize(12).fontColor('#FFFFFF')
              .textAlign(TextAlign.Center).backgroundColor('#733D3D3D').borderRadius(10)
              .onClick(() => this.showQrPanel = !this.showQrPanel)
          }.width('100%')

          if (this.showQrPanel) {
            Column({ space: 8 }) {
              Text('手机扫码远程输入搜索')
                .fontSize(13).fontColor('#E6FFFFFF')
              Column() {
                QRCode(localServerService.getLanUrl())
                  .width(146).height(146).color('#000000').backgroundColor('#FFFFFF')
              }
              .padding(8).backgroundColor('#FFFFFF').borderRadius(8)
              Text(localServerService.getLanUrl())
                .fontSize(12).fontColor('#CCFFFFFF')
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
          } else {
            // 6x6 Android TV Keypad (`layout_keyborad.xml`)
            Grid() {
              ForEach(TV_KEYPAD_KEYS, (ch: string) => {
                GridItem() {
                  Text(ch)
                    .width('100%').height(32).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
                    .textAlign(TextAlign.Center).backgroundColor('#733D3D3D').borderRadius(6)
                    .onClick(() => this.onKeywordInputChanged(this.keyword + ch))
                }
              }, (ch: string) => ch)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
            .columnsGap(4).rowsGap(4)
            .width('100%').layoutWeight(1)

            Row({ space: 6 }) {
              Text('退格 ⌫')
                .height(30).layoutWeight(1).fontSize(12).fontColor('#FFFFFF').textAlign(TextAlign.Center)
                .backgroundColor('#733D3D3D').borderRadius(6)
                .onClick(() => {
                  if (this.keyword.length > 0) {
                    this.onKeywordInputChanged(this.keyword.substring(0, this.keyword.length - 1));
                  }
                })
              Text('聚合搜')
                .height(30).layoutWeight(1).fontSize(12).fontColor('#FFFFFF').textAlign(TextAlign.Center)
                .backgroundColor('#733D3D3D').borderRadius(6)
                .onClick(() => {
                  if (this.keyword.trim().length > 0) {
                    router.pushUrl({ url: 'pages/FastSearch', params: { keyword: this.keyword.trim() } });
                  }
                })
            }.width('100%')
          }
        }
        .width('32%')
        .height('100%')

        // Column 2 (Middle ~21%): Hot Search (`大家都在搜`) / Smart Suggestions (`mGridViewWord`)
        Column({ space: 8 }) {
          Text(this.smartSuggestions.length > 0 ? '搜索联想' : '大家都在搜')
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')

          List({ space: 6 }) {
            ForEach(this.smartSuggestions.length > 0 ? this.smartSuggestions : this.hotWords, (word: string, idx: number) => {
              ListItem() {
                Text(word)
                  .width('100%').fontSize(13).fontColor('#E6FFFFFF')
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: 10, right: 10, top: 7, bottom: 7 })
                  .backgroundColor('#663D3D3D').borderRadius(8)
                  .onClick(() => this.startSearch(word))
              }
            }, (word: string, idx: number) => `w_${word}_${idx}`)
          }
          .width('100%').layoutWeight(1)
        }
        .width('21%')
        .height('100%')

        // Column 3 (Right ~47%): Search History Flow OR Live Streaming Results
        Column({ space: 8 }) {
          if (!this.showResultsPane) {
            Row() {
              Text('搜索历史')
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').layoutWeight(1)
              if (this.historyWords.length > 0) {
                Row() {
                  Image($r('app.media.icon_delete')).width(18).height(18).fillColor('#FFFFFF')
                }
                .width(34).height(34).justifyContent(FlexAlign.Center)
                .backgroundColor('#733D3D3D').borderRadius(10)
                .onClick(() => {
                  vodDataStore.clearSearchKeywords();
                  this.historyWords = [];
                  promptAction.showToast({ message: '已清空搜索历史' });
                })
              }
            }.width('100%').alignItems(VerticalAlign.Center)

            if (this.historyWords.length === 0) {
              Column() {
                Text('暂无搜索历史').fontSize(13).fontColor('#99FFFFFF')
              }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
            } else {
              Scroll() {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.historyWords, (word: string) => {
                    Text(word)
                      .fontSize(13).fontColor('#FFFFFF')
                      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                      .margin({ right: 8, bottom: 8 })
                      .backgroundColor('#733D3D3D').borderRadius(10)
                      .onClick(() => this.startSearch(word))
                  }, (word: string) => word)
                }
              }.width('100%').layoutWeight(1).align(Alignment.TopStart)
            }
          } else {
            Row({ space: 8 }) {
              Text(`结果 ${this.results.length} (${this.completedCount}/${this.totalCount})`)
                .fontSize(14).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').layoutWeight(1)
              if (this.searching) {
                Text('停止')
                  .fontSize(12).fontColor('#FFFFFF')
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                  .backgroundColor(this.theme().primary).borderRadius(8)
                  .onClick(() => {
                    this.searchSeq++;
                    this.searching = false;
                  })
              }
              Text('历史')
                .fontSize(12).fontColor('#FFFFFF')
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .backgroundColor('#733D3D3D').borderRadius(8)
                .onClick(() => {
                  this.searchSeq++;
                  this.searching = false;
                  this.showResultsPane = false;
                })
            }.width('100%').alignItems(VerticalAlign.Center)

            if (this.results.length === 0) {
              Column() {
                Text(this.searching ? '正在并发搜索中...' : '未找到相关影片')
                  .fontSize(14).fontColor('#CCFFFFFF')
              }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
            } else if (this.searchView === 1) {
              // Poster grid view (`SEARCH_VIEW = 1`)
              Grid() {
                ForEach(this.results, (entry: FlatSearchResult, idx: number) => {
                  GridItem() {
                    VodPosterCard({
                      item: entry.vod,
                      cardWidth: 0,
                      cardHeight: 162,
                      topBadge: entry.sourceName,
                      accentColor: this.theme().primary,
                      onCardClick: () => this.openResult(entry),
                      onCardLongPress: () => this.openResult(entry)
                    })
                  }
                }, (entry: FlatSearchResult, idx: number) => `sr_${entry.sourceKey}_${entry.vod.id}_${idx}`)
              }
              .columnsTemplate('1fr 1fr 1fr')
              .columnsGap(8).rowsGap(8)
              .width('100%').layoutWeight(1)
            } else {
              // Compact text list view (`SEARCH_VIEW = 0`, `item_search_lite.xml`)
              List({ space: 6 }) {
                ForEach(this.results, (entry: FlatSearchResult, idx: number) => {
                  ListItem() {
                    Row({ space: 8 }) {
                      Text(entry.vod.name)
                        .fontSize(13).fontColor('#FFFFFF').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                      if (entry.vod.note !== undefined && entry.vod.note.length > 0) {
                        Text(entry.vod.note).fontSize(11).fontColor('#B3FFFFFF').maxLines(1)
                      }
                      Text(entry.sourceName)
                        .fontSize(11).fontColor('#FFFFFF')
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .backgroundColor(this.theme().primary40).borderRadius(6)
                    }
                    .width('100%').padding({ left: 10, right: 10, top: 9, bottom: 9 })
                    .backgroundColor('#733D3D3D').borderRadius(8)
                    .onClick(() => this.openResult(entry))
                  }
                }, (entry: FlatSearchResult, idx: number) => `sl_${entry.sourceKey}_${entry.vod.id}_${idx}`)
              }
              .width('100%').layoutWeight(1)
            }
          }
        }
        .layoutWeight(1)
        .height('100%')
      }
      .width('100%')
      .height('100%')
      .padding(16)

      // --- Modal 1: Search Scope Selector ---
      if (this.scopeDialogVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.scopeDialogVisible = false)
          Column({ space: 10 }) {
            Text('选择搜索范围').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            Row({ space: 8 }) {
              Button('全局搜索').height(34).layoutWeight(1)
                .backgroundColor(this.scopeKey === '__all__' ? this.theme().primary : '#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.selectScope('__all__'))
              Button('仅默认源').height(34).layoutWeight(1)
                .backgroundColor(this.scopeKey === '__home__' ? this.theme().primary : '#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.selectScope('__home__'))
            }.width('100%')
            Grid() {
              ForEach(this.sources, (s: SourceBean) => {
                GridItem() {
                  Text(s.name)
                    .width('100%').height(34).fontSize(12).fontColor('#FFFFFF').textAlign(TextAlign.Center)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).padding({ left: 6, right: 6 })
                    .backgroundColor(this.scopeKey === s.key ? this.theme().primary70 : '#803D3D3D').borderRadius(6)
                    .onClick(() => this.selectScope(s.key))
                }
              }, (s: SourceBean) => s.key)
            }.columnsTemplate('1fr 1fr 1fr').columnsGap(6).rowsGap(6).width('100%').layoutWeight(1)
          }
          .width('64%').height('70%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 2: Android `SearchCheckboxDialog` (`dialog_checkbox_search.xml`) ---
      if (this.sourcePickerVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.sourcePickerVisible = false)
          Column({ space: 10 }) {
            Row({ space: 8 }) {
              Text(`搜索源勾选 (${this.checkedKeys.length}/${this.sources.length})`)
                .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').layoutWeight(1)
              Button('全选').height(30).fontSize(12).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.setAllChecked(true))
              Button('全不选').height(30).fontSize(12).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.setAllChecked(false))
              Button('完成').height(30).fontSize(12).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(() => this.sourcePickerVisible = false)
            }.width('100%')
            Grid() {
              ForEach(this.sources, (s: SourceBean) => {
                GridItem() {
                  Text(`${this.checkedKeys.includes(s.key) ? '✓ ' : ''}${s.name}`)
                    .width('100%').height(34).fontSize(12).fontColor('#FFFFFF').maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).padding({ left: 8, right: 8 })
                    .backgroundColor(this.checkedKeys.includes(s.key) ? this.theme().primary70 : '#803D3D3D')
                    .borderRadius(6)
                    .onClick(() => this.toggleCheckedSource(s.key))
                }
              }, (s: SourceBean) => s.key)
            }.columnsTemplate('1fr 1fr 1fr').columnsGap(6).rowsGap(6).width('100%').layoutWeight(1)
          }
          .width('72%').height('74%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }
}
