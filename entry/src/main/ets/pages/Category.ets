import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { MovieSort, SortFilter, SortFilterValue, SourceBean, VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { VodPosterCard } from '../components/common/VodPosterCard';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, CategoryLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { errorMessage } from '../utils/ErrorUtil';

/**
 * Standalone Android `GridFragment` page with `AppBackdrop` + `VodPosterCard` + `dialog_grid_filter`.
 */
@Entry
@Component
struct Category {
  @State source: SourceBean | null = null;
  @State categories: MovieSort[] = [];
  @State selectedCategoryIndex: number = 0;
  @State filterSelect: Record<string, string> = {};
  @State filterDialogVisible: boolean = false;
  @State items: VodInfo[] = [];
  @State page: number = 1;
  @State pageCount: number = 1;
  @State loading: boolean = false;
  @State statusText: string = '';
  @State themeSelect: number = 0;
  private requestSeq: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    const params = router.getParams() as Record<string, string> | undefined;
    const requestedKey = params !== undefined && params['sourceKey'] !== undefined ? String(params['sourceKey']) : '';
    const requestedTypeId = params !== undefined && params['typeId'] !== undefined ? String(params['typeId']) : '';

    const src = requestedKey.length > 0
      ? apiConfigService.state.sourceBeanList[requestedKey]
      : apiConfigService.state.homeSource;
    if (src === undefined) {
      this.statusText = '未找到数据源';
      return;
    }
    this.source = src;
    try {
      const home = await sourceService.getHomeContent(src);
      this.categories = home.classes;
      const foundIdx = requestedTypeId.length > 0
        ? this.categories.findIndex((c: MovieSort) => c.sortId === requestedTypeId)
        : 0;
      this.selectedCategoryIndex = foundIdx >= 0 ? foundIdx : 0;
      await this.loadPage(1, false);
    } catch (error) {
      this.statusText = `加载失败：${errorMessage(error)}`;
    }
  }

  currentCategory(): MovieSort | undefined {
    if (this.selectedCategoryIndex < 0 || this.selectedCategoryIndex >= this.categories.length) {
      return undefined;
    }
    return this.categories[this.selectedCategoryIndex];
  }

  async loadPage(targetPage: number, append: boolean): Promise<void> {
    const cat = this.currentCategory();
    if (this.source === null || cat === undefined) {
      return;
    }
    const seq = ++this.requestSeq;
    this.loading = true;
    if (!append) {
      this.items = [];
    }
    this.statusText = `${cat.sortName} · 第 ${targetPage} 页加载中...`;
    try {
      const res = await sourceService.getCategoryList(this.source, cat.sortId, targetPage, this.filterSelect);
      if (seq !== this.requestSeq) {
        return;
      }
      this.page = res.page > 0 ? res.page : targetPage;
      this.pageCount = res.pagecount > 0 ? res.pagecount : this.page;
      this.items = append ? this.items.concat(res.list) : res.list;
      this.statusText = `${cat.sortName} · ${this.items.length} 条 (${this.page}/${this.pageCount})`;
    } catch (error) {
      if (seq === this.requestSeq) {
        this.statusText = `加载失败：${errorMessage(error)}`;
      }
    } finally {
      if (seq === this.requestSeq) {
        this.loading = false;
      }
    }
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): CategoryLabels {
    return appearanceService.categoryLabels();
  }

  selectFilter(key: string, val: string): void {
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.filterSelect)) {
      if (k !== key) {
        next[k] = this.filterSelect[k];
      }
    }
    if (val.length > 0 && this.filterSelect[key] !== val) {
      next[key] = val;
    }
    this.filterSelect = next;
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        Row({ space: 10 }) {
          Row() {
            Image($r('app.media.v_back'))
              .width(20)
              .height(20)
              .fillColor('#FFFFFF')
          }
          .width(34)
          .height(34)
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000')
          .borderRadius(17)
          .onClick(() => router.back())

          Row().width(4).height(22).backgroundColor(this.theme().primary).borderRadius(2)
          Text(this.source !== null ? this.source.name : this.labels().title)
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Blank()
          Text(this.statusText)
            .fontSize(12)
            .fontColor('#CCFFFFFF')
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 12, bottom: 6 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.categories, (cat: MovieSort, idx: number) => {
              Row({ space: 4 }) {
                Text(cat.sortName)
                  .fontSize(15)
                  .fontWeight(this.selectedCategoryIndex === idx ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.selectedCategoryIndex === idx ? '#FFFFFF' : '#B3FFFFFF')
                if (cat.filters.length > 0 && this.selectedCategoryIndex === idx) {
                  Image($r('app.media.icon_filter'))
                    .width(14)
                    .height(14)
                    .fillColor(Object.keys(this.filterSelect).length > 0 ? this.theme().primary : '#FFFFFF')
                }
              }
              .height(34)
              .padding({ left: 14, right: 14 })
              .backgroundColor(this.selectedCategoryIndex === idx ? this.theme().primary40 : Color.Transparent)
              .borderRadius(17)
              .border(this.selectedCategoryIndex === idx ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
              .onClick(() => {
                if (this.selectedCategoryIndex === idx) {
                  if (cat.filters.length > 0) {
                    this.filterDialogVisible = true;
                  }
                } else {
                  this.selectedCategoryIndex = idx;
                  this.filterSelect = {};
                  this.loadPage(1, false);
                }
              })
            }, (cat: MovieSort) => `${cat.sortId}_${cat.sortName}`)
          }
          .padding({ left: 24, right: 24 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(40)

        Grid() {
          ForEach(this.items, (vod: VodInfo, idx: number) => {
            GridItem() {
              VodPosterCard({
                item: vod,
                cardWidth: 0,
                cardHeight: 176,
                topBadge: vod.year !== undefined && vod.year > 0 ? `${vod.year}` : (vod.area || ''),
                secondaryBadge: vod.lang || '',
                accentColor: this.theme().primary,
                onCardClick: () => {
                  if (vod.id.startsWith('msearch:') || vod.id.length === 0) {
                    const fastMode = settingsStore.isReady()
                      ? settingsStore.getSync<boolean>(HawkConfig.FAST_SEARCH_MODE, false)
                      : false;
                    const keyword = vod.id.startsWith('msearch:') ? vod.id.substring(8) : vod.name;
                    router.pushUrl({ url: fastMode ? 'pages/FastSearch' : 'pages/Search', params: { keyword } });
                    return;
                  }
                  router.pushUrl({
                    url: 'pages/Detail',
                    params: { sourceKey: this.source?.key || '', vodId: vod.id, vodName: vod.name, vodPic: vod.pic || '' }
                  });
                },
                onCardLongPress: () => {
                  const fastMode = settingsStore.isReady()
                    ? settingsStore.getSync<boolean>(HawkConfig.FAST_SEARCH_MODE, false)
                    : false;
                  router.pushUrl({ url: fastMode ? 'pages/FastSearch' : 'pages/Search', params: { keyword: vod.name } });
                }
              })
            }
          }, (vod: VodInfo, idx: number) => `cat_${vod.id}_${idx}`)
        }
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
        .columnsGap(14)
        .rowsGap(14)
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 24, right: 24, top: 8, bottom: 16 })
        .onReachEnd(() => {
          if (!this.loading && this.page < this.pageCount) {
            this.loadPage(this.page + 1, true);
          } else if (!this.loading && this.items.length > 0) {
            promptAction.showToast({ message: '没有更多内容了' });
          }
        })
      }
      .width('100%')
      .height('100%')

      if (this.filterDialogVisible && this.currentCategory() !== undefined) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#80000000')
            .onClick(() => this.filterDialogVisible = false)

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
                .height(30).fontSize(12).backgroundColor('#803D3D3D').fontColor('#FFFFFF').margin({ right: 8 })
                .onClick(() => {
                  this.filterSelect = {};
                  this.filterDialogVisible = false;
                  this.loadPage(1, false);
                })
              Button('确定')
                .height(30).fontSize(12).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(() => {
                  this.filterDialogVisible = false;
                  this.loadPage(1, false);
                })
            }
            .width('100%')
            .margin({ bottom: 12 })

            Scroll() {
              Column({ space: 10 }) {
                ForEach(this.currentCategory()!.filters, (filter: SortFilter) => {
                  Row({ space: 8 }) {
                    Text(filter.name).fontSize(13).fontColor('#CCFFFFFF').width(64)
                    Scroll() {
                      Row({ space: 6 }) {
                        ForEach(filter.values, (val: SortFilterValue) => {
                          Text(val.name)
                            .fontSize(12)
                            .fontColor('#FFFFFF')
                            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                            .backgroundColor(this.filterSelect[filter.key] === val.value ? this.theme().primary70 : '#803D3D3D')
                            .borderRadius(12)
                            .onClick(() => this.selectFilter(filter.key, val.value))
                        }, (val: SortFilterValue) => `${filter.key}_${val.value}`)
                      }
                    }
                    .scrollable(ScrollDirection.Horizontal)
                    .scrollBar(BarState.Off)
                    .layoutWeight(1)
                  }.width('100%')
                }, (filter: SortFilter) => filter.key)
              }
            }
            .layoutWeight(1)
            .width('100%')
          }
          .width('76%')
          .height('68%')
          .padding(18)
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
