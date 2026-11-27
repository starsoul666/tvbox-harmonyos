import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { VodCollect } from '../models/TvBoxModels';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';

@Entry
@Component
struct Favorites {
  @State collects: VodCollect[] = [];
  @State deleteMode: boolean = false;
  @State confirmClearVisible: boolean = false;
  @State fastSearchMode: boolean = false;
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.fastSearchMode = await settingsStore.get<boolean>(HawkConfig.FAST_SEARCH_MODE, false);
    this.refresh();
  }

  onPageShow(): void {
    this.themeSelect = settingsStore.getSync<number>(HawkConfig.THEME_SELECT, this.themeSelect);
    this.localeSelect = settingsStore.getSync<number>(HawkConfig.HOME_LOCALE, this.localeSelect);
    this.fastSearchMode = settingsStore.getSync<boolean>(HawkConfig.FAST_SEARCH_MODE, this.fastSearchMode);
    this.refresh();
  }

  onBackPress(): boolean {
    if (this.confirmClearVisible) {
      this.confirmClearVisible = false;
      return true;
    }
    if (this.deleteMode) {
      this.deleteMode = false;
      return true;
    }
    return false;
  }

  refresh(): void {
    this.collects = vodDataStore.getAllVodCollect();
  }

  sourceDisplayName(sourceKey: string): string {
    const src = apiConfigService.state.sourceBeanList[sourceKey];
    return src !== undefined ? src.name : sourceKey;
  }

  openDetail(item: VodCollect): void {
    if (this.deleteMode) {
      vodDataStore.deleteVodCollect(item.id);
      this.refresh();
      return;
    }
    // Android `CollectActivity`: if saved source is no longer in config, fall back to Search.
    if (apiConfigService.state.sourceBeanList[item.sourceKey] === undefined) {
      router.pushUrl({
        url: this.fastSearchMode ? 'pages/FastSearch' : 'pages/Search',
        params: { keyword: item.vodName }
      });
      return;
    }
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey: item.sourceKey,
        vodId: item.vodId
      }
    });
  }

  clearAllConfirmed(): void {
    vodDataStore.deleteVodCollectAll();
    this.deleteMode = false;
    this.confirmClearVisible = false;
    this.refresh();
    promptAction.showToast({ message: this.labels().favoritesCleared });
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    appearanceService.setLocale(this.localeSelect);
    return appearanceService.featureLabels();
  }

  @Builder
  confirmClearDialog() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => this.confirmClearVisible = false)

      Column() {
        Text(this.localeSelect === 1 ? 'Clear All Favorites?' : '确定清空全部收藏？')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
        Text(this.localeSelect === 1 ? 'This action cannot be undone.' : '清空后将无法恢复收藏列表。')
          .fontSize(14)
          .fontColor(this.theme().mutedText)
          .margin({ top: 10 })
        Row() {
          Button(this.localeSelect === 1 ? 'Cancel' : '取消')
            .height(38)
            .layoutWeight(1)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.confirmClearVisible = false)
          Button(this.localeSelect === 1 ? 'Clear All' : '确认清空')
            .height(38)
            .layoutWeight(1)
            .margin({ left: 12 })
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .onClick(() => this.clearAllConfirmed())
        }
        .width('100%')
        .margin({ top: 20 })
      }
      .width(360)
      .padding(22)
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
            .margin({ left: 16 })
          Text(this.labels().favoritesTitle)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .margin({ left: 10 })
            .layoutWeight(1)
          Text(`${this.collects.length}${this.labels().countSuffix}`)
            .fontSize(14)
            .fontColor(this.theme().mutedText)
            .margin({ right: 12 })
          Button(this.deleteMode ? this.labels().done : this.labels().delete)
            .height(36)
            .backgroundColor(this.deleteMode ? this.theme().primary : this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.collects.length > 0)
            .onClick(() => this.deleteMode = !this.deleteMode)
          Button(this.labels().clear)
            .height(36)
            .margin({ left: 10 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.collects.length > 0)
            .onClick(() => this.confirmClearVisible = true)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.deleteMode) {
          Text(this.labels().favoritesDeleteHint)
            .fontSize(13)
            .fontColor(this.theme().warningText)
            .margin({ top: 10 })
            .width('100%')
        }

        if (this.collects.length === 0) {
          Column() {
            Text(this.labels().emptyFavorites).fontSize(17).fontColor(this.theme().mutedText)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Grid() {
            ForEach(this.collects, (item: VodCollect) => {
              GridItem() {
                Stack({ alignContent: Alignment.TopStart }) {
                  Column() {
                    if (item.vodPic !== undefined && item.vodPic.length > 0) {
                      Image(item.vodPic)
                        .width('100%')
                        .height(168)
                        .borderRadius({ topLeft: 10, topRight: 10 })
                        .objectFit(ImageFit.Cover)
                        .alt($r('app.media.app_icon'))
                    } else {
                      Column() {
                        Text(this.labels().noCover).fontSize(13).fontColor(this.theme().subtleText)
                      }
                      .width('100%')
                      .height(168)
                      .borderRadius({ topLeft: 10, topRight: 10 })
                      .justifyContent(FlexAlign.Center)
                      .backgroundColor(this.theme().fieldBg)
                    }
                    Text(item.vodName)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().text)
                      .width('100%')
                      .padding({ left: 8, right: 8, top: 8, bottom: 8 })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%')
                  .borderRadius(10)
                  .backgroundColor(this.deleteMode ? '#2f1414' : this.theme().cardBg)

                  if (this.sourceDisplayName(item.sourceKey).length > 0) {
                    Text(this.sourceDisplayName(item.sourceKey))
                      .fontSize(10)
                      .fontColor('#ffffff')
                      .maxLines(1)
                      .padding({ left: 6, right: 6, top: 3, bottom: 3 })
                      .backgroundColor(this.theme().primary)
                      .borderRadius({ topLeft: 10, bottomRight: 8 })
                  }

                  if (this.deleteMode) {
                    Column() {
                      Text(this.labels().clickRemove)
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
                    .borderRadius(10)
                    .justifyContent(FlexAlign.Center)
                    .alignItems(HorizontalAlign.Center)
                  }
                }
                .width('100%')
                .focusable(true)
                .onClick(() => this.openDetail(item))
                .gesture(
                  LongPressGesture({ repeat: false })
                    .onAction(() => {
                      this.deleteMode = !this.deleteMode;
                    })
                )
              }
            }, (item: VodCollect) => item.id)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
          .columnsGap(14)
          .rowsGap(14)
          .width('100%')
          .layoutWeight(1)
          .margin({ top: 14 })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 32, right: 32, top: 24, bottom: 20 })

      if (this.confirmClearVisible) {
        this.confirmClearDialog()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
