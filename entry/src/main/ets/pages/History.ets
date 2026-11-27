import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { HomeNumValues } from '../constants/AppDefaults';
import { VodInfo } from '../models/TvBoxModels';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';

@Entry
@Component
struct History {
  @State records: VodInfo[] = [];
  @State deleteMode: boolean = false;
  @State confirmClearVisible: boolean = false;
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
    await this.refresh();
  }

  onPageShow(): void {
    this.themeSelect = settingsStore.getSync<number>(HawkConfig.THEME_SELECT, this.themeSelect);
    this.localeSelect = settingsStore.getSync<number>(HawkConfig.HOME_LOCALE, this.localeSelect);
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

  /** Android `HOME_NUM` controls how many history rows are kept visible. */
  async refresh(): Promise<void> {
    const numIndex = await settingsStore.get<number>(HawkConfig.HOME_NUM, 4);
    const limit = numIndex >= 0 && numIndex < HomeNumValues.length ? HomeNumValues[numIndex] : HomeNumValues[0];
    this.records = vodDataStore.getAllVodRecord(limit);
  }

  sourceDisplayName(sourceKey: string | undefined): string {
    if (sourceKey === undefined || sourceKey.length === 0) {
      return '';
    }
    if (sourceKey === '_drive') {
      return this.localeSelect === 1 ? 'Drive' : '网盘';
    }
    const source = apiConfigService.state.sourceBeanList[sourceKey];
    return source !== undefined ? source.name : sourceKey;
  }

  openRecord(item: VodInfo): void {
    if (this.deleteMode) {
      vodDataStore.deleteVodRecord(item.sourceKey || '', item.id);
      this.refresh();
      return;
    }
    // Drive items have no VOD detail page; play directly.
    if (item.sourceKey === '_drive' && item.last !== undefined && item.last.length > 0) {
      router.pushUrl({
        url: 'pages/Play',
        params: {
          sourceKey: '_drive',
          vodId: item.id,
          vodName: item.name,
          playFlag: item.playFlag || 'Drive',
          playIndex: `${item.playIndex}`,
          playUrl: item.last,
          rawUrl: item.rawUrl || item.last,
          episodeName: item.playNote || item.name,
          playerCfg: item.playerCfg || ''
        }
      });
      return;
    }
    // Android `HistoryActivity` opens `DetailActivity` so all episodes/flags are loaded.
    const sourceKey = item.sourceKey || '';
    if (sourceKey.length > 0 && apiConfigService.state.sourceBeanList[sourceKey] === undefined) {
      router.pushUrl({
        url: 'pages/Search',
        params: { keyword: item.name }
      });
      return;
    }
    router.pushUrl({
      url: 'pages/Detail',
      params: {
        sourceKey,
        vodId: item.id
      }
    });
  }

  clearAllConfirmed(): void {
    vodDataStore.deleteVodRecordAll();
    this.deleteMode = false;
    this.confirmClearVisible = false;
    this.refresh();
    promptAction.showToast({ message: this.labels().historyCleared });
  }

  progressText(item: VodInfo): string {
    const progress = item.progress === undefined ? 0 : item.progress;
    const duration = item.duration === undefined ? 0 : item.duration;
    if (progress <= 0 || duration <= 0) {
      return '';
    }
    const percent = Math.floor((progress / duration) * 100);
    return `${this.labels().watchedPrefix}${percent > 100 ? 100 : percent}%`;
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
        Text(this.localeSelect === 1 ? 'Clear All History?' : '确定清空全部观看历史？')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
        Text(this.localeSelect === 1 ? 'This action cannot be undone.' : '清空后将无法恢复观看记录。')
          .fontSize(14)
          .fontColor(this.theme().mutedText)
          .margin({ top: 10 })
        Row() {
          Button(this.localeSelect === 1 ? 'Cancel' : '取消')
            .height(40)
            .layoutWeight(1)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.confirmClearVisible = false)
          Button(this.localeSelect === 1 ? 'Clear All' : '确认清空')
            .height(40)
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
          Text(this.labels().historyTitle)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .margin({ left: 10 })
            .layoutWeight(1)
          Text(`${this.records.length}${this.labels().countSuffix}`)
            .fontSize(14)
            .fontColor(this.theme().mutedText)
            .margin({ right: 12 })
          Button(this.deleteMode ? this.labels().done : this.labels().delete)
            .height(36)
            .backgroundColor(this.deleteMode ? this.theme().primary : this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.records.length > 0)
            .onClick(() => this.deleteMode = !this.deleteMode)
          Button(this.labels().clear)
            .height(36)
            .margin({ left: 10 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.records.length > 0)
            .onClick(() => this.confirmClearVisible = true)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.deleteMode) {
          Text(this.labels().historyDeleteHint)
            .fontSize(13)
            .fontColor(this.theme().warningText)
            .margin({ top: 10 })
            .width('100%')
        }

        if (this.records.length === 0) {
          Column() {
            Text(this.labels().emptyHistory).fontSize(17).fontColor(this.theme().mutedText)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Grid() {
            ForEach(this.records, (item: VodInfo) => {
              GridItem() {
                Stack({ alignContent: Alignment.TopStart }) {
                  Column() {
                    Stack({ alignContent: Alignment.BottomStart }) {
                      if (item.pic !== undefined && item.pic.length > 0) {
                        Image(item.pic)
                          .width('100%')
                          .height(168)
                          .borderRadius({ topLeft: 10, topRight: 10 })
                          .objectFit(ImageFit.Cover)
                          .alt($r('app.media.app_icon'))
                      } else {
                        Column() {
                          Text(item.name.length > 0 ? item.name.substring(0, 1) : '▶')
                            .fontSize(28)
                            .fontWeight(FontWeight.Bold)
                            .fontColor(this.theme().mutedText)
                        }
                        .width('100%')
                        .height(168)
                        .backgroundColor(this.theme().panelBg)
                        .borderRadius({ topLeft: 10, topRight: 10 })
                        .justifyContent(FlexAlign.Center)
                      }
                      if ((item.playNote || '').length > 0 || this.progressText(item).length > 0) {
                        Text(`${item.playNote || ''} ${this.progressText(item)}`.trim())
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

                    Text(item.name)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.theme().text)
                      .width('100%')
                      .padding({ left: 8, right: 8, top: 8, bottom: 8 })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%')
                  .backgroundColor(this.deleteMode ? '#2f1414' : this.theme().cardBg)
                  .borderRadius(10)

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
                      Text(this.labels().remove)
                        .fontSize(14)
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
                .onClick(() => this.openRecord(item))
                .gesture(
                  LongPressGesture({ repeat: false })
                    .onAction(() => {
                      this.deleteMode = !this.deleteMode;
                    })
                )
              }
            }, (item: VodInfo) => `${item.sourceKey || ''}:${item.id}:${item.playNote || ''}`)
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
