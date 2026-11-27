import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { VodPosterCard } from '../components/common/VodPosterCard';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, FeatureLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';

/**
 * 1:1 Android `HistoryActivity` (`activity_history.xml`).
 */
@Entry
@Component
struct History {
  @State records: VodInfo[] = [];
  @State deleteMode: boolean = false;
  @State confirmClearVisible: boolean = false;
  @State themeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  onPageShow(): void {
    this.refreshRecords();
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
    this.refreshRecords();
  }

  refreshRecords(): void {
    this.records = vodDataStore.getAllVodRecord(200);
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): FeatureLabels {
    return appearanceService.featureLabels();
  }

  resolveSourceName(item: VodInfo): string {
    if (item.sourceKey === '_drive') {
      return '聚盘';
    }
    if (item.sourceKey !== undefined && item.sourceKey.length > 0) {
      const s = apiConfigService.state.sourceBeanList[item.sourceKey];
      if (s !== undefined) {
        return s.name;
      }
    }
    return '';
  }

  progressNote(item: VodInfo): string {
    const parts: string[] = [];
    if (item.playNote !== undefined && item.playNote.length > 0) {
      parts.push(item.playNote);
    }
    if (item.progress !== undefined && item.duration !== undefined && item.duration > 0) {
      const pct = Math.min(100, Math.max(0, Math.round((item.progress / item.duration) * 100)));
      parts.push(`${pct}%`);
    }
    return parts.join(' · ');
  }

  onCardClick(item: VodInfo): void {
    if (this.deleteMode) {
      if (item.sourceKey !== undefined) {
        vodDataStore.deleteVodRecord(item.sourceKey, item.id);
      }
      this.refreshRecords();
      return;
    }
    if (item.sourceKey === '_drive' && item.rawUrl !== undefined && item.rawUrl.length > 0) {
      router.pushUrl({
        url: 'pages/Play',
        params: {
          sourceKey: '_drive',
          vodId: item.id,
          playFlag: item.playFlag || 'drive',
          playIndex: `${item.playIndex}`,
          playUrl: item.rawUrl,
          rawUrl: item.rawUrl,
          episodeName: item.playNote || item.name
        }
      });
      return;
    }
    const key = item.sourceKey || '';
    if (key.length > 0 && apiConfigService.state.sourceBeanList[key] !== undefined) {
      router.pushUrl({
        url: 'pages/Detail',
        params: { sourceKey: key, vodId: item.id, vodName: item.name, vodPic: item.pic || '' }
      });
      return;
    }
    router.pushUrl({ url: 'pages/FastSearch', params: { keyword: item.name } });
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        // Android `activity_history.xml` Header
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

          Text(this.labels().historyTitle)
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')

          Blank()

          if (this.deleteMode) {
            Text('点击卡片即可删除，返回键退出')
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
            if (this.records.length > 0) {
              this.confirmClearVisible = true;
            }
          })
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 14, bottom: 10 })
        .alignItems(VerticalAlign.Center)

        if (this.records.length === 0) {
          Column({ space: 8 }) {
            Image($r('app.media.icon_empty'))
              .width(56)
              .height(56)
              .fillColor('#80FFFFFF')
            Text(this.labels().emptyHistory)
              .fontSize(15)
              .fontColor('#CCFFFFFF')
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Grid() {
            ForEach(this.records, (item: VodInfo, idx: number) => {
              GridItem() {
                VodPosterCard({
                  item: {
                    id: item.id,
                    tid: item.tid,
                    name: item.name,
                    pic: item.pic,
                    note: this.progressNote(item),
                    seriesFlags: [],
                    seriesMap: {},
                    playIndex: item.playIndex,
                    playGroup: item.playGroup,
                    playGroupCount: item.playGroupCount,
                    sourceKey: item.sourceKey
                  },
                  cardWidth: 0,
                  cardHeight: 178,
                  topBadge: this.resolveSourceName(item),
                  deleteMode: this.deleteMode,
                  accentColor: this.theme().primary,
                  onCardClick: () => this.onCardClick(item),
                  onCardLongPress: () => this.deleteMode = !this.deleteMode
                })
              }
            }, (item: VodInfo, idx: number) => `${item.sourceKey || ''}_${item.id}_${idx}`)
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
            Text('清空观看历史')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text('确定要删除全部观看历史记录吗？')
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
                  vodDataStore.deleteVodRecordAll();
                  this.confirmClearVisible = false;
                  this.deleteMode = false;
                  this.refreshRecords();
                  promptAction.showToast({ message: '已清空观看历史' });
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
