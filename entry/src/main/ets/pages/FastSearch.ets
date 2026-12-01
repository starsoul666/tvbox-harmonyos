import router from '@ohos.router';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceBean, SourceSearchResult, VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { VodPosterCard } from '../components/common/VodPosterCard';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { searchSourceStore } from '../services/SearchSourceStore';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';

interface SiteBucket {
  sourceKey: string;
  sourceName: string;
  items: VodInfo[];
}

interface FastVodEntry {
  sourceKey: string;
  sourceName: string;
  vod: VodInfo;
}

/**
 * 1:1 Android `FastSearchActivity` (`activity_fast_search.xml`):
 * - Top bar: `[Back] [搜索 (done/total)] [Horizontal Word-Split Chips]`
 * - Body 2-column: Left Source Filter sidebar (`全部` + sites with counts), Right 4-col Poster Grid
 */
@Entry
@Component
struct FastSearch {
  private searchSeq: number = 0;

  @State keyword: string = '';
  @State splitWords: string[] = [];
  @State buckets: SiteBucket[] = [];
  @State selectedSourceKey: string = '__all__';
  @State searching: boolean = false;
  @State completedCount: number = 0;
  @State totalCount: number = 0;
  @State themeSelect: number = 0;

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
    const params = router.getParams() as Record<string, string> | undefined;
    const kw = params !== undefined && params['keyword'] !== undefined ? String(params['keyword']).trim() : '';
    if (kw.length > 0) {
      this.splitWords = sourceService.splitTitleWords(kw);
      await this.runFastSearch(kw);
    }
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    return appearanceService.featureLabels();
  }

  async runFastSearch(kw: string): Promise<void> {
    const trimmed = kw.trim();
    if (trimmed.length === 0) {
      return;
    }
    const seq = ++this.searchSeq;
    this.keyword = trimmed;
    this.buckets = [];
    this.selectedSourceKey = '__all__';
    this.searching = true;
    this.completedCount = 0;

    const all = Object.keys(apiConfigService.state.sourceBeanList)
      .map((k: string) => apiConfigService.state.sourceBeanList[k])
      .filter((s: SourceBean) => s.hide === 0 && s.searchable !== 0);
    const checkedKeys = await searchSourceStore.getCheckedKeys();
    this.totalCount = checkedKeys.length > 0 ? checkedKeys.length : all.length;

    try {
      await sourceService.searchStream(trimmed, true, checkedKeys.length > 0 ? checkedKeys : undefined,
        (res: SourceSearchResult) => {
          if (seq !== this.searchSeq) {
            return;
          }
          this.completedCount++;
          if (res.result.list.length > 0) {
            const next = this.buckets.slice();
            next.push({
              sourceKey: res.source.key,
              sourceName: res.source.name,
              items: res.result.list
            });
            this.buckets = next;
          }
        },
        () => seq !== this.searchSeq);
    } finally {
      if (seq === this.searchSeq) {
        this.searching = false;
      }
    }
  }

  totalVodCount(): number {
    let count = 0;
    for (const b of this.buckets) {
      count += b.items.length;
    }
    return count;
  }

  visibleEntries(): FastVodEntry[] {
    const list: FastVodEntry[] = [];
    for (const b of this.buckets) {
      if (this.selectedSourceKey !== '__all__' && b.sourceKey !== this.selectedSourceKey) {
        continue;
      }
      for (const v of b.items) {
        list.push({ sourceKey: b.sourceKey, sourceName: b.sourceName, vod: v });
      }
    }
    return list;
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        // --- Top Bar (`mSearchTitle` + `mGridViewWordFenci`) ---
        Row({ space: 10 }) {
          Row() {
            Image($r('app.media.v_back')).width(18).height(18).fillColor('#FFFFFF')
          }
          .width(34).height(34).justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000').borderRadius(17)
          .onClick(() => router.back())

          Text(`搜索(${this.completedCount}/${this.totalCount})`)
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            .width(120)

          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.splitWords, (w: string) => {
                Text(w)
                  .height(32).padding({ left: 12, right: 12 })
                  .fontSize(13).fontColor('#FFFFFF')
                  .backgroundColor(this.keyword === w ? this.theme().primary70 : '#803D3D3D')
                  .borderRadius(10)
                  .border(this.keyword === w ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
                  .onClick(() => this.runFastSearch(w))
              }, (w: string) => w)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .layoutWeight(1)
        }
        .width('100%')
        .height(48)
        .padding({ left: 18, right: 18, top: 8 })
        .alignItems(VerticalAlign.Center)

        // --- Body 2-Column (`llWord` left sidebar + `mGridView` right 4-col poster grid) ---
        Row({ space: 12 }) {
          // Left site filter sidebar (`width: 156vp`)
          List({ space: 6 }) {
            ListItem() {
              Row() {
                Text(`全部 (${this.totalVodCount()})`)
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%').height(38).padding({ left: 12, right: 10 })
              .backgroundColor(this.selectedSourceKey === '__all__' ? this.theme().primary70 : '#803D3D3D')
              .borderRadius(8)
              .border(this.selectedSourceKey === '__all__' ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
              .onClick(() => this.selectedSourceKey = '__all__')
            }

            ForEach(this.buckets, (b: SiteBucket) => {
              ListItem() {
                Row() {
                  Text(b.sourceName)
                    .fontSize(13).fontColor('#FFFFFF')
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                  Text(`${b.items.length}`)
                    .fontSize(11).fontColor('#CCFFFFFF').margin({ left: 4 })
                }
                .width('100%').height(38).padding({ left: 12, right: 10 })
                .backgroundColor(this.selectedSourceKey === b.sourceKey ? this.theme().primary70 : '#803D3D3D')
                .borderRadius(8)
                .border(this.selectedSourceKey === b.sourceKey ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
                .onClick(() => this.selectedSourceKey = b.sourceKey)
              }
            }, (b: SiteBucket) => b.sourceKey)
          }
          .width(156)
          .height('100%')

          // Right 4-column poster grid
          if (this.visibleEntries().length === 0) {
            Column({ space: 8 }) {
              Image($r('app.media.icon_empty')).width(48).height(48).fillColor('#80FFFFFF')
              Text(this.searching ? `正在聚合搜索「${this.keyword}」...` : '暂无搜索结果')
                .fontSize(14).fontColor('#CCFFFFFF')
            }
            .layoutWeight(1).height('100%').justifyContent(FlexAlign.Center)
          } else {
            Grid() {
              ForEach(this.visibleEntries(), (entry: FastVodEntry, idx: number) => {
                GridItem() {
                  VodPosterCard({
                    item: entry.vod,
                    cardWidth: 0,
                    cardHeight: 0,
                    aspectRatioValue: 0.72,
                    topBadge: entry.sourceName,
                    titleAlign: TextAlign.Start,
                    accentColor: this.theme().primary,
                    onCardClick: () => {
                      router.pushUrl({
                        url: 'pages/Detail',
                        params: {
                          sourceKey: entry.sourceKey,
                          vodId: entry.vod.id,
                          vodName: entry.vod.name,
                          vodPic: entry.vod.pic || ''
                        }
                      });
                    },
                    onCardLongPress: () => {}
                  })
                }
              }, (entry: FastVodEntry, idx: number) => `fs_${entry.sourceKey}_${entry.vod.id}_${idx}`)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr')
            .columnsGap(8).rowsGap(8)
            .layoutWeight(1).height('100%')
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 18, right: 18, top: 8, bottom: 14 })
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
  }
}
