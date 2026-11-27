import router from '@ohos.router';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceSearchResult, VodInfo } from '../models/TvBoxModels';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { searchSourceStore } from '../services/SearchSourceStore';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { vodDataStore } from '../services/VodDataStore';
import { errorMessage } from '../utils/ErrorUtil';

interface FastHitItem {
  sourceKey: string;
  sourceName: string;
  vod: VodInfo;
}

interface SourceBucket {
  key: string;
  name: string;
  count: number;
}

@Entry
@Component
struct FastSearch {
  private searchSeq: number = 0;

  @State keyword: string = '';
  @State wordTokens: string[] = [];
  @State hits: FastHitItem[] = [];
  @State buckets: SourceBucket[] = [];
  @State selectedBucketKey: string = '__all__';
  @State searching: boolean = false;
  @State statusText: string = '';
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  aboutToDisappear(): void {
    this.searchSeq++;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.statusText = this.labels().fastSearchInitialStatus;
    const rawParams = router.getParams();
    if (rawParams !== undefined) {
      const params = rawParams as Record<string, string>;
      const kw = params['keyword'] === undefined ? '' : String(params['keyword']).trim();
      if (kw.length > 0) {
        this.keyword = kw;
        this.submitSearch();
      }
    }
  }

  async submitSearch(overrideWord?: string): Promise<void> {
    const value = (overrideWord !== undefined ? overrideWord : this.keyword).trim();
    if (value.length === 0) {
      return;
    }
    this.keyword = value;
    this.wordTokens = sourceService.splitTitleWords(value);
    vodDataStore.addSearchKeyword(value);

    const checkedKeys = await searchSourceStore.getCheckedKeys();
    const seq = ++this.searchSeq;
    this.searching = true;
    this.hits = [];
    this.buckets = [];
    this.selectedBucketKey = '__all__';
    this.statusText = `${this.labels().fastSearchingPrefix}${value}`;

    let totalHits = 0;
    let errorCount = 0;
    try {
      // Android `FastSearchActivity` searches all checked searchable sources concurrently with streaming results.
      await sourceService.searchStream(
        value,
        false,
        checkedKeys.length > 0 ? checkedKeys : undefined,
        (group: SourceSearchResult) => {
          if (seq !== this.searchSeq) {
            return;
          }
          if (group.error !== undefined && group.error.length > 0) {
            errorCount++;
            return;
          }
          if (group.result.list.length > 0) {
            const added: FastHitItem[] = group.result.list.map((vod: VodInfo): FastHitItem => {
              return { sourceKey: group.source.key, sourceName: group.source.name, vod };
            });
            totalHits += added.length;
            this.hits = this.hits.concat(added);
            this.buckets = this.buckets.concat([{
              key: group.source.key,
              name: group.source.name,
              count: added.length
            }]);
            this.statusText = `${this.labels().fastSearchHitPrefix}${totalHits}${this.labels().fastSearchHitMiddle}${errorCount}${this.labels().fastSearchHitSuffix}`;
          }
        },
        () => seq !== this.searchSeq
      );
      if (seq === this.searchSeq && totalHits === 0) {
        this.statusText = errorCount > 0
          ? `${this.labels().fastSearchNoHit}${this.labels().fastSearchHitMiddle}${errorCount}${this.labels().fastSearchHitSuffix}`
          : this.labels().fastSearchNoHit;
      }
    } catch (error) {
      if (seq === this.searchSeq) {
        this.statusText = `${this.labels().fastSearchFailedPrefix}${errorMessage(error as Error)}`;
      }
    } finally {
      if (seq === this.searchSeq) {
        this.searching = false;
      }
    }
  }

  visibleHits(): FastHitItem[] {
    if (this.selectedBucketKey === '__all__') {
      return this.hits;
    }
    return this.hits.filter((item: FastHitItem) => item.sourceKey === this.selectedBucketKey);
  }

  openDetail(item: FastHitItem): void {
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey: item.sourceKey,
        vodId: item.vod.id
      }
    });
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
      // Top Bar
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
        Text(this.labels().fastSearchTitle)
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
          .margin({ left: 10 })
        TextInput({ text: this.keyword, placeholder: this.labels().keywordPlaceholder })
          .height(40)
          .fontSize(15)
          .fontColor(this.theme().text)
          .placeholderColor(this.theme().subtleText)
          .backgroundColor(this.theme().fieldBg)
          .borderRadius(10)
          .layoutWeight(1)
          .margin({ left: 16 })
          .onChange((value: string) => this.keyword = value)
          .onSubmit(() => this.submitSearch())
        if (this.searching) {
          Button(this.localeSelect === 1 ? 'Stop' : '停止')
            .height(40)
            .margin({ left: 10 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().warningText)
            .onClick(() => {
              this.searchSeq++;
              this.searching = false;
            })
        } else {
          Button(this.labels().fastSearchButton)
            .height(40)
            .margin({ left: 10 })
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .onClick(() => this.submitSearch())
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // Word-Split Bar (Android `mGridViewWordFenci`)
      if (this.wordTokens.length > 0) {
        Scroll() {
          Row() {
            ForEach(this.wordTokens, (token: string) => {
              Text(token)
                .fontSize(12)
                .fontColor(this.theme().text)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .margin({ right: 8 })
                .backgroundColor(token === this.keyword ? this.theme().primary : this.theme().panelBg)
                .borderRadius(12)
                .onClick(() => this.submitSearch(token))
            }, (token: string) => token)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(34)
        .margin({ top: 10 })
      }

      Row() {
        if (this.searching) {
          LoadingProgress().width(16).height(16).color(this.theme().primary).margin({ right: 8 })
        }
        Text(this.statusText)
          .fontSize(13)
          .fontColor(this.theme().mutedText)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .margin({ top: 8 })

      // Split View: Left Source Sidebar + Right Poster Grid (1:1 Android FastSearchActivity)
      Row() {
        // Left Source Filter Sidebar
        Column() {
          Row() {
            Text(this.localeSelect === 1 ? 'All' : '全部')
              .fontSize(13)
              .fontColor(this.theme().text)
              .layoutWeight(1)
            Text(`${this.hits.length}`)
              .fontSize(12)
              .fontColor(this.theme().primarySoft)
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 9, bottom: 9 })
          .backgroundColor(this.selectedBucketKey === '__all__' ? this.theme().primary : this.theme().cardBg)
          .borderRadius(8)
          .onClick(() => this.selectedBucketKey = '__all__')

          List() {
            ForEach(this.buckets, (bucket: SourceBucket) => {
              ListItem() {
                Row() {
                  Text(bucket.name)
                    .fontSize(13)
                    .fontColor(this.theme().text)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  Text(`${bucket.count}`)
                    .fontSize(11)
                    .fontColor(this.theme().mutedText)
                    .margin({ left: 4 })
                }
                .width('100%')
                .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                .margin({ top: 6 })
                .backgroundColor(this.selectedBucketKey === bucket.key ? this.theme().primary : this.theme().cardBg)
                .borderRadius(8)
                .onClick(() => this.selectedBucketKey = bucket.key)
              }
            }, (bucket: SourceBucket) => bucket.key)
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width(156)
        .height('100%')
        .margin({ right: 14 })

        // Right Poster Grid
        if (this.visibleHits().length === 0) {
          Column() {
            Text(this.searching
              ? (this.localeSelect === 1 ? 'Searching...' : '正在并发搜索...')
              : (this.localeSelect === 1 ? 'No results' : '暂无搜索结果'))
              .fontSize(15)
              .fontColor(this.theme().mutedText)
          }
          .layoutWeight(1)
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          Grid() {
            ForEach(this.visibleHits(), (item: FastHitItem, idx: number) => {
              GridItem() {
                Stack({ alignContent: Alignment.TopStart }) {
                  Column() {
                    Stack({ alignContent: Alignment.BottomStart }) {
                      if (item.vod.pic !== undefined && item.vod.pic.length > 0) {
                        Image(item.vod.pic)
                          .width('100%')
                          .height(152)
                          .borderRadius({ topLeft: 10, topRight: 10 })
                          .objectFit(ImageFit.Cover)
                          .alt($r('app.media.app_icon'))
                      } else {
                        Column() {
                          Text(item.vod.name.length > 0 ? item.vod.name.substring(0, 1) : '▶')
                            .fontSize(24)
                            .fontColor(this.theme().subtleText)
                        }
                        .width('100%')
                        .height(152)
                        .backgroundColor(this.theme().fieldBg)
                        .borderRadius({ topLeft: 10, topRight: 10 })
                        .justifyContent(FlexAlign.Center)
                      }
                      if (item.vod.note !== undefined && item.vod.note.length > 0) {
                        Text(item.vod.note)
                          .fontSize(10)
                          .fontColor('#ffffff')
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width('100%')
                          .padding({ left: 6, right: 6, top: 3, bottom: 3 })
                          .backgroundColor('#aa000000')
                      }
                    }
                    .width('100%')

                    Text(item.vod.name)
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().text)
                      .width('100%')
                      .padding({ left: 7, right: 7, top: 6, bottom: 6 })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%')
                  .backgroundColor(this.theme().cardBg)
                  .borderRadius(10)

                  Text(item.sourceName)
                    .fontSize(10)
                    .fontColor('#ffffff')
                    .maxLines(1)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .backgroundColor(this.theme().primary)
                    .borderRadius({ topLeft: 10, bottomRight: 8 })
                }
                .width('100%')
                .focusable(true)
                .onClick(() => this.openDetail(item))
              }
            }, (item: FastHitItem, idx: number) => `${item.sourceKey}:${item.vod.id}:${idx}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr')
          .columnsGap(12)
          .rowsGap(12)
          .layoutWeight(1)
          .height('100%')
        }
      }
      .width('100%')
      .layoutWeight(1)
      .margin({ top: 12 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 28, right: 28, top: 20, bottom: 16 })
    .backgroundColor(this.theme().pageBg)
  }
}
