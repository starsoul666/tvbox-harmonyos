import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { VodCollect, VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { VodPosterCard } from '../components/common/VodPosterCard';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';

/**
 * 1:1 Android `CollectActivity` (`activity_collect.xml`).
 */
@Entry
@Component
struct Favorites {
  @State collects: VodCollect[] = [];
  @State deleteMode: boolean = false;
  @State confirmClearVisible: boolean = false;
  @State themeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  onPageShow(): void {
    this.refreshCollects();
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

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.refreshCollects();
  }

  refreshCollects(): void {
    this.collects = vodDataStore.getAllVodCollect();
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    return appearanceService.featureLabels();
  }

  resolveSourceName(item: VodCollect): string {
    const s = apiConfigService.state.sourceBeanList[item.sourceKey];
    return s !== undefined ? s.name : item.sourceKey;
  }

  toVodCard(item: VodCollect): VodInfo {
    return {
      id: item.vodId,
      tid: 0,
      name: item.vodName,
      pic: item.vodPic,
      note: '',
      sourceKey: item.sourceKey,
      seriesFlags: [],
      seriesMap: {},
      playIndex: 0,
      playGroup: 0,
      playGroupCount: 0
    };
  }

  onCardClick(item: VodCollect): void {
    if (this.deleteMode) {
      vodDataStore.deleteVodCollectByVod(item.sourceKey, item.vodId);
      this.refreshCollects();
      return;
    }
    if (apiConfigService.state.sourceBeanList[item.sourceKey] !== undefined) {
      router.pushUrl({
        url: 'pages/Detail',
        params: { sourceKey: item.sourceKey, vodId: item.vodId, vodName: item.vodName, vodPic: item.vodPic }
      });
      return;
    }
    router.pushUrl({ url: 'pages/FastSearch', params: { keyword: item.vodName } });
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

          Row()
            .width(4)
            .height(24)
            .backgroundColor(this.theme().primary)
            .borderRadius(2)

          Text(this.labels().favoritesTitle)
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')

          Blank()

          if (this.deleteMode) {
            Text('点击卡片即可取消收藏，返回键退出')
              .fontSize(13)
              .fontColor('#FCA5A5')
              .margin({ right: 6 })
          }

          Row() {
            Image($r('app.media.icon_delete'))
              .width(20)
              .height(20)
              .fillColor('#FFFFFF')
          }
          .width(36)
          .height(36)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.deleteMode ? this.theme().primary70 : '#55000000')
          .borderRadius(18)
          .border(this.deleteMode ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
          .onClick(() => this.deleteMode = !this.deleteMode)

          Row() {
            Image($r('app.media.icon_clear'))
              .width(20)
              .height(20)
              .fillColor('#FFFFFF')
          }
          .width(36)
          .height(36)
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000')
          .borderRadius(18)
          .onClick(() => {
            if (this.collects.length > 0) {
              this.confirmClearVisible = true;
            }
          })
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 14, bottom: 10 })
        .alignItems(VerticalAlign.Center)

        if (this.collects.length === 0) {
          Column({ space: 8 }) {
            Image($r('app.media.icon_empty'))
              .width(56)
              .height(56)
              .fillColor('#80FFFFFF')
            Text(this.labels().emptyFavorites)
              .fontSize(15)
              .fontColor('#CCFFFFFF')
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Grid() {
            ForEach(this.collects, (item: VodCollect, idx: number) => {
              GridItem() {
                VodPosterCard({
                  item: this.toVodCard(item),
                  cardWidth: 0,
                  cardHeight: 178,
                  topBadge: this.resolveSourceName(item),
                  deleteMode: this.deleteMode,
                  accentColor: this.theme().primary,
                  onCardClick: () => this.onCardClick(item),
                  onCardLongPress: () => this.deleteMode = !this.deleteMode
                })
              }
            }, (item: VodCollect, idx: number) => `${item.sourceKey}_${item.vodId}_${idx}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
          .columnsGap(14)
          .rowsGap(14)
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 28, right: 28, top: 6, bottom: 18 })
        }
      }
      .width('100%')
      .height('100%')

      if (this.confirmClearVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#80000000')
            .onClick(() => this.confirmClearVisible = false)

          Column({ space: 14 }) {
            Text('清空全部收藏')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text('确定要取消全部影片收藏吗？')
              .fontSize(14)
              .fontColor('#CCFFFFFF')
            Row({ space: 12 }) {
              Button('取消')
                .height(36)
                .layoutWeight(1)
                .backgroundColor('#803D3D3D')
                .fontColor('#FFFFFF')
                .onClick(() => this.confirmClearVisible = false)
              Button('确定清空')
                .height(36)
                .layoutWeight(1)
                .backgroundColor(this.theme().primary)
                .fontColor('#FFFFFF')
                .onClick(() => {
                  vodDataStore.deleteVodCollectAll();
                  this.confirmClearVisible = false;
                  this.deleteMode = false;
                  this.refreshCollects();
                  promptAction.showToast({ message: '已清空收藏' });
                })
            }
            .width('100%')
          }
          .width('42%')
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
