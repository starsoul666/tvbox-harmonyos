import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceSearchResult, VodInfo, VodSeries, VodSeriesFlag } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { PlayerSurface } from '../components/player/PlayerSurface';
import { MediaSourceRequest } from '../domain/playback/PlaybackModels';
import { PlaybackSession } from '../domain/playback/PlaybackSession';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, DetailLabels, ThemePalette } from '../services/AppearanceService';
import { playbackService } from '../services/PlaybackService';
import { pushService } from '../services/PushService';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { vodDataStore } from '../services/VodDataStore';
import { errorMessage } from '../utils/ErrorUtil';
import { localServerService } from '../services/LocalServerService';
import { resolveImageDisplayUrl } from '../utils/UrlUtil';

interface SeriesRangeGroup {
  label: string;
  start: number;
  end: number;
}

interface QuickSearchEntry {
  sourceKey: string;
  sourceName: string;
  vod: VodInfo;
}

/**
 * 1:1 Android `DetailActivity` (`activity_detail.xml`):
 * - Full-bleed `AppBackdrop`
 * - Top 2-pane: Left Poster (or 16:9 embedded `PlayerSurface` preview when `SHOW_PREVIEW`),
 *   Right Title + Metadata + Actor/Director + 3-line Desc + 6 rounded pill buttons + Copy Link icon
 * - Bottom: Play Flag tabs + Adaptive Series Group range tabs + 6-column Episode grid
 * - Modals: `QuickSearchDialog`, `DescDialog`, `PushDialog`
 */
@Entry
@Component
struct Detail {
  private previewSession: PlaybackSession = new PlaybackSession();
  private previewController: XComponentController = new XComponentController();
  private quickSearchSeq: number = 0;
  private previewClockTimer: number = -1;

  @State sourceKey: string = '';
  @State sourceName: string = '';
  @State vodId: string = '';
  @State vod: VodInfo | null = null;
  @State loading: boolean = false;
  @State statusText: string = '';
  @State selectedFlag: string = '';
  @State reverseSort: boolean = false;
  @State selectedGroupIndex: number = 0;
  @State lastPlayedFlag: string = '';
  @State lastPlayedIndex: number = -1;
  @State isFavorite: boolean = false;
  @State showPreview: boolean = true;
  @State previewActive: boolean = false;
  @State previewPosMs: number = 0;
  @State previewDurMs: number = 0;
  @State previewClock: string = '';
  @State themeSelect: number = 0;

  // Modals
  @State descDialogVisible: boolean = false;
  @State quickSearchVisible: boolean = false;
  @State quickSearchWords: string[] = [];
  @State quickSearchKeyword: string = '';
  @State quickSearchLoading: boolean = false;
  @State quickSearchResults: QuickSearchEntry[] = [];
  @State pushDialogVisible: boolean = false;
  @State pushHost: string = '';
  @State pushPort: string = '9978';

  aboutToAppear(): void {
    this.updatePreviewClock();
    this.previewClockTimer = setInterval(() => {
      this.updatePreviewClock();
    }, 1000);
    this.previewSession.onTimeUpdate = (posMs: number) => {
      this.previewPosMs = posMs;
    };
    this.previewSession.onDurationUpdate = (durMs: number) => {
      this.previewDurMs = durMs;
    };
    this.initPage();
  }

  aboutToDisappear(): void {
    this.quickSearchSeq++;
    if (this.previewClockTimer !== -1) {
      clearInterval(this.previewClockTimer);
      this.previewClockTimer = -1;
    }
    this.previewSession.release();
  }

  private updatePreviewClock(): void {
    const now = new Date();
    const h24 = now.getHours();
    const suffix = h24 >= 12 ? 'PM' : 'AM';
    const h12 = h24 % 12 === 0 ? 12 : h24 % 12;
    const hh = h12 < 10 ? `0${h12}` : `${h12}`;
    const mm = now.getMinutes() < 10 ? `0${now.getMinutes()}` : `${now.getMinutes()}`;
    this.previewClock = `${hh}:${mm} ${suffix}`;
  }

  private formatPreviewTime(ms: number): string {
    const totalSec = Math.max(0, Math.floor(ms / 1000));
    const h = Math.floor(totalSec / 3600);
    const m = Math.floor((totalSec % 3600) / 60);
    const s = totalSec % 60;
    const mm = m < 10 ? `0${m}` : `${m}`;
    const ss = s < 10 ? `0${s}` : `${s}`;
    return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  onPageShow(): void {
    if (this.sourceKey.length > 0 && this.vodId.length > 0) {
      this.syncHistoryAndFavorite();
    }
  }

  onBackPress(): boolean {
    if (this.descDialogVisible) {
      this.descDialogVisible = false;
      return true;
    }
    if (this.quickSearchVisible) {
      this.quickSearchSeq++;
      this.quickSearchVisible = false;
      return true;
    }
    if (this.pushDialogVisible) {
      this.pushDialogVisible = false;
      return true;
    }
    return false;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.showPreview = await settingsStore.get<boolean>(HawkConfig.SHOW_PREVIEW, true);
    this.pushHost = await settingsStore.get<string>(HawkConfig.PUSH_TO_ADDR, '');
    const savedPort = await settingsStore.get<number>(HawkConfig.PUSH_TO_PORT, 9978);
    this.pushPort = `${savedPort > 0 ? savedPort : 9978}`;

    const params = router.getParams() as Record<string, string> | undefined;
    if (params !== undefined) {
      this.sourceKey = params['sourceKey'] !== undefined ? String(params['sourceKey']) : '';
      this.vodId = params['vodId'] !== undefined ? String(params['vodId']) : '';
      const fallbackName = params['vodName'] !== undefined ? String(params['vodName']) : '';
      const fallbackPic = params['vodPic'] !== undefined ? String(params['vodPic']) : '';
      if (fallbackName.length > 0) {
        this.vod = {
          id: this.vodId,
          tid: 0,
          name: fallbackName,
          pic: fallbackPic,
          sourceKey: this.sourceKey,
          seriesFlags: [],
          seriesMap: {},
          playIndex: 0,
          playGroup: 0,
          playGroupCount: 0
        };
      }
    }
    await this.loadDetail();
  }

  async loadDetail(): Promise<void> {
    const source = apiConfigService.state.sourceBeanList[this.sourceKey];
    this.sourceName = source !== undefined ? source.name : this.sourceKey;
    if (source === undefined || this.vodId.length === 0) {
      this.statusText = '未找到数据源或影片 ID';
      return;
    }
    this.loading = true;
    this.statusText = '正在加载影片详情...';
    this.previewActive = false;
    this.previewSession.release();
    try {
      const detail = await sourceService.getDetail(source, this.vodId);
      if (detail === undefined) {
        this.statusText = '未获取到影片详情';
        return;
      }
      this.vod = detail;
      this.syncHistoryAndFavorite();
      if (this.selectedFlag.length === 0 || detail.seriesMap[this.selectedFlag] === undefined) {
        this.selectedFlag = detail.seriesFlags.length > 0 ? detail.seriesFlags[0].name : '';
      }
      this.selectedGroupIndex = 0;
      this.statusText = '';
      if (this.showPreview) {
        this.startPreviewPlayback();
      }
    } catch (error) {
      this.statusText = `加载失败：${errorMessage(error)}`;
    } finally {
      this.loading = false;
    }
  }

  syncHistoryAndFavorite(): void {
    this.isFavorite = vodDataStore.isVodCollect(this.sourceKey, this.vodId);
    const saved = vodDataStore.getVodInfo(this.sourceKey, this.vodId);
    if (saved !== undefined) {
      this.reverseSort = saved.reverseSort === true;
      this.lastPlayedFlag = saved.playFlag || '';
      this.lastPlayedIndex = saved.playIndex;
      if (this.vod !== null && this.lastPlayedFlag.length > 0 && this.vod.seriesMap[this.lastPlayedFlag] !== undefined) {
        this.selectedFlag = this.lastPlayedFlag;
      }
    }
  }

  async startPreviewPlayback(): Promise<void> {
    const eps = this.rawEpisodes();
    if (eps.length === 0) {
      return;
    }
    const idx = this.selectedFlag === this.lastPlayedFlag && this.lastPlayedIndex >= 0 && this.lastPlayedIndex < eps.length
      ? this.lastPlayedIndex
      : 0;
    const ep = eps[idx];
    try {
      const resolved = await playbackService.resolve(this.sourceKey, this.selectedFlag, ep.url);
      if (resolved.url.length > 0) {
        this.previewActive = true;
        await this.previewSession.setSource(new MediaSourceRequest(resolved.url, resolved.headers || {}, 0));
      }
    } catch (_error) {
      this.previewActive = false;
    }
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): DetailLabels {
    return appearanceService.detailLabels();
  }

  cleanDesc(): string {
    if (this.vod === null || this.vod.des === undefined) {
      return '';
    }
    return this.vod.des
      .replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
  }

  rawEpisodes(): VodSeries[] {
    if (this.vod === null || this.selectedFlag.length === 0) {
      return [];
    }
    return this.vod.seriesMap[this.selectedFlag] || [];
  }

  orderedEpisodes(): VodSeries[] {
    const raw = this.rawEpisodes();
    return this.reverseSort ? raw.slice().reverse() : raw;
  }

  rangeGroups(): SeriesRangeGroup[] {
    const total = this.rawEpisodes().length;
    if (total === 0) {
      return [];
    }
    const step = total > 200 ? 50 : 20;
    const groups: SeriesRangeGroup[] = [];
    for (let start = 0; start < total; start += step) {
      const end = Math.min(total, start + step);
      if (this.reverseSort) {
        const hi = total - start;
        const lo = total - end + 1;
        groups.push({ label: `${hi}-${lo}`, start, end });
      } else {
        groups.push({ label: `${start + 1}-${end}`, start, end });
      }
    }
    return groups;
  }

  visibleEpisodes(): VodSeries[] {
    const all = this.orderedEpisodes();
    const groups = this.rangeGroups();
    if (groups.length === 0) {
      return all;
    }
    const idx = this.selectedGroupIndex >= 0 && this.selectedGroupIndex < groups.length ? this.selectedGroupIndex : 0;
    return all.slice(groups[idx].start, groups[idx].end);
  }

  originalIndexOf(ep: VodSeries): number {
    const raw = this.rawEpisodes();
    return raw.findIndex((item: VodSeries) => item.name === ep.name && item.url === ep.url);
  }

  isEpisodeActive(ep: VodSeries): boolean {
    const idx = this.originalIndexOf(ep);
    if (this.lastPlayedFlag.length > 0 && this.lastPlayedIndex >= 0) {
      return this.selectedFlag === this.lastPlayedFlag && idx === this.lastPlayedIndex;
    }
    return idx === 0;
  }

  toggleReverseSort(): void {
    this.reverseSort = !this.reverseSort;
    this.selectedGroupIndex = 0;
    if (this.vod !== null) {
      const copy: VodInfo = JSON.parse(JSON.stringify(this.vod)) as VodInfo;
      copy.reverseSort = this.reverseSort;
      copy.sourceKey = this.sourceKey;
      vodDataStore.insertVodRecord(this.sourceKey, copy);
    }
  }

  toggleFavorite(): void {
    if (this.vod === null) {
      return;
    }
    if (this.isFavorite) {
      vodDataStore.deleteVodCollectByVod(this.sourceKey, this.vod.id);
      this.isFavorite = false;
      promptAction.showToast({ message: '已取消收藏' });
    } else {
      vodDataStore.insertVodCollect(this.sourceKey, this.vod);
      this.isFavorite = true;
      promptAction.showToast({ message: '已加入收藏' });
    }
  }

  playEpisode(ep?: VodSeries): void {
    if (this.vod === null) {
      return;
    }
    const raw = this.rawEpisodes();
    if (raw.length === 0) {
      promptAction.showToast({ message: '暂无可播放剧集' });
      return;
    }
    let idx = 0;
    if (ep !== undefined) {
      const found = this.originalIndexOf(ep);
      idx = found >= 0 ? found : 0;
    } else if (this.selectedFlag === this.lastPlayedFlag && this.lastPlayedIndex >= 0 && this.lastPlayedIndex < raw.length) {
      idx = this.lastPlayedIndex;
    }
    const target = raw[idx];
    this.previewSession.pause();
    const record: VodInfo = JSON.parse(JSON.stringify(this.vod)) as VodInfo;
    record.playFlag = this.selectedFlag;
    record.playIndex = idx;
    record.playNote = target.name;
    record.rawUrl = target.url;
    record.reverseSort = this.reverseSort;
    record.sourceKey = this.sourceKey;
    vodDataStore.insertVodRecord(this.sourceKey, record);

    router.pushUrl({
      url: 'pages/Play',
      params: {
        sourceKey: this.sourceKey,
        vodId: this.vod.id,
        vodName: this.vod.name,
        playFlag: this.selectedFlag,
        playIndex: `${idx}`,
        playUrl: target.url,
        rawUrl: target.url,
        episodeName: target.name,
        episodesJson: JSON.stringify(raw)
      }
    });
  }

  copyText(text: string, hint: string): void {
    if (text.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        promptAction.showToast({ message: hint });
      }).catch(() => {});
    } catch (_error) {
    }
  }

  copyCurrentPlayUrl(): void {
    const raw = this.rawEpisodes();
    if (raw.length === 0) {
      return;
    }
    const idx = this.selectedFlag === this.lastPlayedFlag && this.lastPlayedIndex >= 0 && this.lastPlayedIndex < raw.length
      ? this.lastPlayedIndex
      : 0;
    this.copyText(raw[idx].url, '已复制播放地址');
  }

  openQuickSearch(): void {
    if (this.vod === null) {
      return;
    }
    this.quickSearchWords = sourceService.splitTitleWords(this.vod.name);
    this.quickSearchVisible = true;
    this.runQuickSearch(this.vod.name);
  }

  async runQuickSearch(keyword: string): Promise<void> {
    const seq = ++this.quickSearchSeq;
    this.quickSearchKeyword = keyword;
    this.quickSearchResults = [];
    this.quickSearchLoading = true;
    try {
      await sourceService.searchStream(keyword, true, undefined, (item: SourceSearchResult) => {
        if (seq !== this.quickSearchSeq || item.result.list.length === 0) {
          return;
        }
        const next = this.quickSearchResults.slice();
        for (const v of item.result.list) {
          next.push({ sourceKey: item.source.key, sourceName: item.source.name, vod: v });
        }
        this.quickSearchResults = next;
      }, () => seq !== this.quickSearchSeq);
    } finally {
      if (seq === this.quickSearchSeq) {
        this.quickSearchLoading = false;
      }
    }
  }

  async sendMirrorPush(): Promise<void> {
    if (this.vod === null || this.pushHost.trim().length === 0) {
      promptAction.showToast({ message: '请输入目标设备 IP' });
      return;
    }
    const port = parseInt(this.pushPort, 10) || 9978;
    await settingsStore.put(HawkConfig.PUSH_TO_ADDR, this.pushHost.trim());
    await settingsStore.put(HawkConfig.PUSH_TO_PORT, port);
    try {
      await pushService.pushMirror(this.pushHost.trim(), port, this.vod.id, this.sourceKey);
      this.pushDialogVisible = false;
      promptAction.showToast({ message: '已推送至目标设备' });
    } catch (error) {
      promptAction.showToast({ message: `推送失败：${errorMessage(error)}` });
    }
  }

  @Builder
  actionPill(text: string, highlight: boolean, onTap: () => void) {
    Text(text)
      .height(34)
      .constraintSize({ minWidth: 68 })
      .padding({ left: 16, right: 16 })
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(highlight ? this.theme().primarySoft : '#F2FFFFFF')
      .textAlign(TextAlign.Center)
      .backgroundColor('#99242426')
      .borderRadius(17)
      .border({ width: 0.5, color: '#1AFFFFFF' })
      .focusable(true)
      .onClick(() => onTap())
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        // --- Top 2-pane (`topLayout` in `activity_detail.xml`) ---
        Row({ space: 18 }) {
          // Left: Wide 16:9 embedded preview player (when `showPreview`) or portrait poster
          Stack({ alignContent: Alignment.TopEnd }) {
            if (this.showPreview && this.previewActive) {
              PlayerSurface({
                session: this.previewSession,
                controller: this.previewController
              })
                .width('100%')
                .height('100%')
            } else if (this.vod !== null && this.vod.pic !== undefined && this.vod.pic.length > 0) {
              Image(resolveImageDisplayUrl(this.vod.pic, localServerService.isRunning() ? localServerService.getLocalBaseUrl() : ''))
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
            } else {
              Column() {
                Image($r('app.media.icon_film'))
                  .width(46)
                  .height(46)
                  .fillColor('#66FFFFFF')
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .backgroundColor('#CC181A1E')
            }

            if (this.showPreview && this.previewActive) {
              Row({ space: 6 }) {
                Text(`${this.formatPreviewTime(this.previewPosMs)} | ${this.formatPreviewTime(this.previewDurMs)}`)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
                Text(this.previewClock)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
              }
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .margin({ top: 6, right: 6 })
              .backgroundColor('#99000000')
              .borderRadius(10)
            }
          }
          .width(this.showPreview ? '43%' : 136)
          .height(190)
          .backgroundColor('#000000')
          .borderRadius(6)
          .clip(true)
          .focusable(true)
          .onClick(() => this.playEpisode())

          // Right: Title, metadata, actors, synopsis, 5 action pills + link icon
          Column() {
            Text(this.vod !== null ? this.vod.name : '加载中...')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')

            // Metadata inline row (site / year / area)
            Row({ space: 12 }) {
              if (this.sourceName.length > 0) {
                Text(this.sourceName).fontSize(12.5).fontColor('#E6FFFFFF')
              }
              if (this.vod !== null && this.vod.year !== undefined && this.vod.year > 0) {
                Text(`年份: ${this.vod.year}`).fontSize(12.5).fontColor('#E6FFFFFF')
              }
              if (this.vod !== null && this.vod.area !== undefined && this.vod.area.length > 0) {
                Text(`地区: ${this.vod.area}`).fontSize(12.5).fontColor('#E6FFFFFF')
              }
            }
            .width('100%')
            .margin({ top: 6 })

            if (this.vod !== null && this.vod.actor !== undefined && this.vod.actor.length > 0) {
              Text(`演员: ${this.vod.actor}`)
                .fontSize(12.5)
                .fontColor('#D9FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: 4 })
            }

            Text(this.cleanDesc().length > 0 ? this.cleanDesc() : (this.statusText || '暂无简介'))
              .fontSize(12.5)
              .fontColor('#D9FFFFFF')
              .maxLines(4)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .lineHeight(18)
              .width('100%')
              .margin({ top: 4 })
              .onClick(() => {
                if (this.cleanDesc().length > 0) {
                  this.descDialogVisible = true;
                }
              })

            Blank()

            // 5 Android `button_detail_all` pills + Link Copy icon (matches screenshot 1:1)
            Scroll() {
              Row({ space: 10 }) {
                this.actionPill('快搜', false, () => this.openQuickSearch())
                this.actionPill(this.reverseSort ? '正序' : '倒序', false, () => this.toggleReverseSort())
                this.actionPill('推送', false, () => this.pushDialogVisible = true)
                this.actionPill('简介', false, () => this.descDialogVisible = true)
                this.actionPill(this.isFavorite ? '★ 已收藏' : '☆ 收藏', this.isFavorite, () => this.toggleFavorite())

                Row() {
                  Image($r('app.media.button_detail_link'))
                    .width(20)
                    .height(20)
                    .fillColor('#FFFFFF')
                }
                .width(34)
                .height(34)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(Color.Transparent)
                .borderRadius(17)
                .focusable(true)
                .onClick(() => this.copyCurrentPlayUrl())
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }
          .height(190)
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 28, right: 28, top: 16, bottom: 10 })

        // --- Bottom Playlist Section (`mGridViewFlag`, `mSeriesGroupView`, `mGridView`) ---
        if (this.vod === null || this.vod.seriesFlags.length === 0) {
          Column({ space: 8 }) {
            Image($r('app.media.icon_empty'))
              .width(50)
              .height(50)
              .fillColor('#80FFFFFF')
            Text(this.loading ? '正在获取播放列表...' : '暂无播放数据')
              .fontSize(14)
              .fontColor('#CCFFFFFF')
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          // 1. Play flags (`mGridViewFlag`): dark pills with red bottom underline on selected
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.vod.seriesFlags, (flag: VodSeriesFlag) => {
                Column() {
                  Text(flag.name)
                    .fontSize(13.5)
                    .fontWeight(this.selectedFlag === flag.name ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(this.selectedFlag === flag.name ? '#FFFFFF' : '#CCFFFFFF')
                    .maxLines(1)
                  Row()
                    .width(this.selectedFlag === flag.name ? 36 : 0)
                    .height(2.5)
                    .margin({ top: 3 })
                    .backgroundColor(this.theme().primary)
                    .borderRadius(1.5)
                }
                .height(38)
                .padding({ left: 14, right: 14 })
                .justifyContent(FlexAlign.Center)
                .alignItems(HorizontalAlign.Center)
                .backgroundColor('#99242426')
                .borderRadius(8)
                .focusable(true)
                .onClick(() => {
                  this.selectedFlag = flag.name;
                  this.selectedGroupIndex = 0;
                })
              }, (flag: VodSeriesFlag) => flag.name)
            }
            .padding({ left: 28, right: 28 })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .height(42)

          // 2. Series range groups (`mSeriesGroupView`): compact dark pills with red underline
          if (this.rangeGroups().length > 0) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.rangeGroups(), (grp: SeriesRangeGroup, gIdx: number) => {
                  Column() {
                    Text(grp.label)
                      .fontSize(12.5)
                      .fontColor(this.selectedGroupIndex === gIdx ? '#FFFFFF' : '#CCFFFFFF')
                    Row()
                      .width(this.selectedGroupIndex === gIdx ? 18 : 0)
                      .height(2.5)
                      .margin({ top: 2 })
                      .backgroundColor(this.theme().primary)
                      .borderRadius(1.5)
                  }
                  .height(32)
                  .padding({ left: 12, right: 12 })
                  .justifyContent(FlexAlign.Center)
                  .alignItems(HorizontalAlign.Center)
                  .backgroundColor('#99242426')
                  .borderRadius(6)
                  .focusable(true)
                  .onClick(() => this.selectedGroupIndex = gIdx)
                }, (grp: SeriesRangeGroup) => grp.label)
              }
              .padding({ left: 28, right: 28 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
            .height(36)
            .margin({ top: 6 })
          }

          // 3. 6-column Episode Grid (`mGridView`): dark cards, theme-red text for active episode
          Grid() {
            ForEach(this.visibleEpisodes(), (ep: VodSeries, idx: number) => {
              GridItem() {
                Text(ep.name)
                  .width('100%')
                  .height(38)
                  .fontSize(13.5)
                  .fontWeight(this.isEpisodeActive(ep) ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.isEpisodeActive(ep) ? this.theme().primary : '#E6FFFFFF')
                  .textAlign(TextAlign.Center)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: 8, right: 8 })
                  .backgroundColor('#99242426')
                  .borderRadius(8)
                  .border({ width: 0.5, color: '#1AFFFFFF' })
                  .focusable(true)
                  .onClick(() => this.playEpisode(ep))
              }
            }, (ep: VodSeries, idx: number) => `${this.selectedFlag}_${ep.name}_${idx}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
          .columnsGap(10)
          .rowsGap(10)
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 28, right: 28, top: 8, bottom: 14 })
        }
      }
      .width('100%')
      .height('100%')

      // --- Modal 1: Android `DescDialog` ---
      if (this.descDialogVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.descDialogVisible = false)
          Column({ space: 12 }) {
            Row() {
              Row().width(4).height(18).backgroundColor(this.theme().primary).borderRadius(2)
              Text(this.vod !== null ? this.vod.name : '简介')
                .fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').margin({ left: 8 }).layoutWeight(1)
              Text('关闭').fontSize(13).fontColor('#CCFFFFFF').onClick(() => this.descDialogVisible = false)
            }.width('100%')
            Scroll() {
              Text(this.cleanDesc().length > 0 ? this.cleanDesc() : '暂无详细介绍')
                .fontSize(14).fontColor('#E6FFFFFF').lineHeight(22).width('100%')
            }.layoutWeight(1).width('100%')
            Row({ space: 10 }) {
              Button('复制片名')
                .height(34).fontSize(13).backgroundColor('#803D3D3D').fontColor('#FFFFFF').layoutWeight(1)
                .onClick(() => this.copyText(this.vod?.name || '', '已复制片名'))
              Button('复制简介')
                .height(34).fontSize(13).backgroundColor(this.theme().primary).fontColor('#FFFFFF').layoutWeight(1)
                .onClick(() => this.copyText(this.cleanDesc(), '已复制简介'))
            }.width('100%')
          }
          .width('64%').height('66%').padding(20)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 2: Android `QuickSearchDialog` ---
      if (this.quickSearchVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => {
            this.quickSearchSeq++;
            this.quickSearchVisible = false;
          })
          Column({ space: 10 }) {
            Row() {
              Row().width(4).height(18).backgroundColor(this.theme().primary).borderRadius(2)
              Text(`快速换源 · ${this.quickSearchKeyword} (${this.quickSearchResults.length})`)
                .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').margin({ left: 8 }).layoutWeight(1)
              if (this.quickSearchLoading) {
                Text('搜索中...').fontSize(12).fontColor(this.theme().warningText).margin({ right: 10 })
              }
              Text('关闭').fontSize(13).fontColor('#CCFFFFFF').onClick(() => {
                this.quickSearchSeq++;
                this.quickSearchVisible = false;
              })
            }.width('100%')

            Scroll() {
              Row({ space: 6 }) {
                ForEach(this.quickSearchWords, (w: string) => {
                  Text(w)
                    .fontSize(12).fontColor('#FFFFFF')
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .backgroundColor(w === this.quickSearchKeyword ? this.theme().primary70 : '#803D3D3D')
                    .borderRadius(10)
                    .onClick(() => this.runQuickSearch(w))
                }, (w: string) => w)
              }
            }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').height(30)

            List({ space: 6 }) {
              ForEach(this.quickSearchResults, (entry: QuickSearchEntry, idx: number) => {
                ListItem() {
                  Row({ space: 10 }) {
                    Text(entry.vod.name)
                      .fontSize(14).fontColor('#FFFFFF').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                    if (entry.vod.note !== undefined && entry.vod.note.length > 0) {
                      Text(entry.vod.note).fontSize(12).fontColor('#B3FFFFFF').maxLines(1)
                    }
                    Text(entry.sourceName)
                      .fontSize(12).fontColor('#FFFFFF')
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .backgroundColor(this.theme().primary40).borderRadius(6)
                  }
                  .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
                  .backgroundColor('#733D3D3D').borderRadius(8)
                  .onClick(() => {
                    this.quickSearchSeq++;
                    this.quickSearchVisible = false;
                    this.sourceKey = entry.sourceKey;
                    this.vodId = entry.vod.id;
                    this.loadDetail();
                  })
                }
              }, (entry: QuickSearchEntry, idx: number) => `${entry.sourceKey}_${entry.vod.id}_${idx}`)
            }.layoutWeight(1).width('100%')
          }
          .width('76%').height('76%').padding(18)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }

      // --- Modal 3: Android `PushDialog` ---
      if (this.pushDialogVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.pushDialogVisible = false)
          Column({ space: 12 }) {
            Text('推送至其他 TVBox 设备')
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            Row({ space: 8 }) {
              TextInput({ text: this.pushHost, placeholder: '目标设备 IP（如 192.168.1.8）' })
                .height(40).fontSize(14).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(8).layoutWeight(1)
                .onChange((v: string) => this.pushHost = v)
              TextInput({ text: this.pushPort, placeholder: '9978' })
                .height(40).width(78).fontSize(14).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(8)
                .onChange((v: string) => this.pushPort = v)
            }.width('100%')
            Row({ space: 10 }) {
              Button('取消').height(36).layoutWeight(1).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.pushDialogVisible = false)
              Button('发送推送').height(36).layoutWeight(1).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(() => this.sendMirrorPush())
            }.width('100%')
          }
          .width('48%').padding(20)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }
}
