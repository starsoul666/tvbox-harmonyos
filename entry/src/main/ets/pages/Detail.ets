import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import statistics from '@ohos.net.statistics';
import { HawkConfig } from '../constants/HawkConfig';
import { SourceSearchResult, VodInfo, VodSeries, VodSeriesFlag } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { PlayerSurface } from '../components/player/PlayerSurface';
import { SniffResult, WebSniffer } from '../components/player/WebSniffer';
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
  private previewResolveSeq: number = 0;
  private previewClockTimer: number = -1;
  private lastRxBytes: number = -1;
  private lastRxTimeMs: number = 0;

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
  @State previewSpeedText: string = '';
  @State previewSniffUrl: string = '';
  @State previewSniffHeadersJson: string = '';
  @State previewClickSelector: string = '';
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
      if (this.showPreview && this.previewActive) {
        this.samplePreviewNetSpeed();
      }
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
    this.previewResolveSeq++;
    this.previewSniffUrl = '';
    if (this.previewClockTimer !== -1) {
      clearInterval(this.previewClockTimer);
      this.previewClockTimer = -1;
    }
    this.previewSession.release();
  }

  private samplePreviewNetSpeed(): void {
    try {
      statistics.getAllRxBytes().then((bytes: number) => {
        const now = Date.now();
        if (this.lastRxBytes >= 0 && bytes >= this.lastRxBytes && now > this.lastRxTimeMs) {
          const dtSec = (now - this.lastRxTimeMs) / 1000;
          const bytesPerSec = (bytes - this.lastRxBytes) / dtSec;
          this.previewSpeedText = this.formatNetSpeed(bytesPerSec);
        }
        this.lastRxBytes = bytes;
        this.lastRxTimeMs = now;
      }).catch(() => {});
    } catch (_error) {
    }
  }

  private formatNetSpeed(bytesPerSec: number): string {
    if (!Number.isFinite(bytesPerSec) || bytesPerSec <= 0) {
      return '';
    }
    const mbps = (bytesPerSec * 8) / 1000000;
    if (mbps >= 1.0) {
      return `${mbps.toFixed(2)}Mbps`;
    }
    const kbps = bytesPerSec / 1024;
    return `${Math.max(1, Math.round(kbps))}KB/s`;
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
      if (this.showPreview && this.previewActive) {
        this.previewSession.play();
      }
    }
  }

  onPageHide(): void {
    this.previewResolveSeq++;
    this.previewSniffUrl = '';
    if (this.previewActive) {
      this.previewSession.pause();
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
    const seq = ++this.previewResolveSeq;
    this.previewSniffUrl = '';
    this.previewSpeedText = '';
    this.lastRxBytes = -1;
    const idx = this.selectedFlag === this.lastPlayedFlag && this.lastPlayedIndex >= 0 && this.lastPlayedIndex < eps.length
      ? this.lastPlayedIndex
      : 0;
    const ep = eps[idx];
    try {
      const resolved = await playbackService.resolve(this.sourceKey, this.selectedFlag, ep.url);
      if (seq !== this.previewResolveSeq) {
        return;
      }
      if (resolved.url.length > 0) {
        this.previewActive = true;
        await this.previewSession.setSource(new MediaSourceRequest(resolved.url, resolved.headers || {}, 0));
      } else if (resolved.sniffUrl !== undefined && resolved.sniffUrl.length > 0) {
        const src = apiConfigService.state.sourceBeanList[this.sourceKey];
        this.previewClickSelector = src !== undefined ? src.clickSelector : '';
        this.previewSniffHeadersJson = JSON.stringify(resolved.sniffHeaders || {});
        this.previewSniffUrl = resolved.sniffUrl;
      } else {
        this.previewActive = false;
      }
    } catch (_error) {
      if (seq === this.previewResolveSeq) {
        this.previewActive = false;
      }
    }
  }

  private async onPreviewSniffSuccess(result: SniffResult): Promise<void> {
    const seq = this.previewResolveSeq;
    this.previewSniffUrl = '';
    if (result.url.length === 0) {
      return;
    }
    try {
      const processed = await playbackService.postProcessPlayback({
        url: result.url,
        headers: result.headers,
        parseName: '预览嗅探',
        status: ''
      });
      if (seq !== this.previewResolveSeq || processed.url.length === 0) {
        return;
      }
      this.previewActive = true;
      await this.previewSession.setSource(new MediaSourceRequest(processed.url, processed.headers || result.headers, 0));
    } catch (_error) {
    }
  }

  private buildMetaSummary(): string {
    const parts: string[] = [];
    if (this.sourceName.length > 0) {
      parts.push(this.sourceName);
    }
    if (this.vod !== null && this.vod.year !== undefined && this.vod.year > 0) {
      parts.push(`年份: ${this.vod.year}`);
    }
    if (this.vod !== null && this.vod.area !== undefined && this.vod.area.trim().length > 0) {
      parts.push(`地区: ${this.vod.area.trim()}`);
    }
    if (this.vod !== null && this.vod.type !== undefined && this.vod.type.trim().length > 0) {
      parts.push(`类型: ${this.vod.type.trim()}`);
    }
    return parts.join('  ');
  }

  private hasActorOrDirector(): boolean {
    if (this.vod === null) {
      return false;
    }
    const hasActor = this.vod.actor !== undefined && this.vod.actor.trim().length > 0;
    const hasDirector = this.vod.director !== undefined && this.vod.director.trim().length > 0;
    return hasActor || hasDirector;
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
    this.previewResolveSeq++;
    this.previewSniffUrl = '';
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
      .height(30)
      .constraintSize({ minWidth: 52 })
      .padding({ left: 12, right: 12 })
      .fontSize(12.5)
      .fontWeight(FontWeight.Medium)
      .fontColor(highlight ? this.theme().primarySoft : '#F2FFFFFF')
      .textAlign(TextAlign.Center)
      .backgroundColor('#B3242426')
      .borderRadius(15)
      .border({ width: 0.5, color: '#26FFFFFF' })
      .focusable(true)
      .onClick(() => onTap())
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        // --- Top 2-pane (`topLayout` in `activity_detail.xml`) ---
        Row({ space: 16 }) {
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
                  .width(42)
                  .height(42)
                  .fillColor('#66FFFFFF')
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .backgroundColor('#CC181A1E')
            }

            if (this.showPreview && this.previewActive) {
              Row({ space: 7 }) {
                if (this.previewSpeedText.length > 0) {
                  Text(this.previewSpeedText)
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#FFFFFF')
                }
                Text(`${this.formatPreviewTime(this.previewPosMs)} | ${this.formatPreviewTime(this.previewDurMs)}`)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
                Text(this.previewClock)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
              }
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
              .margin({ top: 4, right: 4 })
              .backgroundColor('#66000000')
              .borderRadius(4)
            }
          }
          .width(this.showPreview ? '42%' : 132)
          .height('100%')
          .backgroundColor('#000000')
          .borderRadius(4)
          .clip(true)
          .focusable(true)
          .onClick(() => this.playEpisode())

          // Right: Title, metadata (site/year/area/type), actor, director, 5 action pills + link icon
          Column() {
            Text(this.vod !== null ? this.vod.name : '加载中...')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .textShadow({ radius: 4, color: '#CC000000', offsetX: 0, offsetY: 1 })
              .width('100%')

            if (this.buildMetaSummary().length > 0) {
              Text(this.buildMetaSummary())
                .fontSize(12)
                .fontColor('#F0FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textShadow({ radius: 3, color: '#CC000000', offsetX: 0, offsetY: 1 })
                .width('100%')
                .margin({ top: 5 })
            }

            if (this.vod !== null && this.vod.actor !== undefined && this.vod.actor.trim().length > 0) {
              Text(`演员: ${this.vod.actor.trim()}`)
                .fontSize(12)
                .fontColor('#E6FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textShadow({ radius: 3, color: '#CC000000', offsetX: 0, offsetY: 1 })
                .width('100%')
                .margin({ top: 4 })
            }

            if (this.vod !== null && this.vod.director !== undefined && this.vod.director.trim().length > 0) {
              Text(`导演: ${this.vod.director.trim()}`)
                .fontSize(12)
                .fontColor('#E6FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textShadow({ radius: 3, color: '#CC000000', offsetX: 0, offsetY: 1 })
                .width('100%')
                .margin({ top: 4 })
            }

            if (!this.hasActorOrDirector() && (this.cleanDesc().length > 0 || this.statusText.length > 0)) {
              Text(this.cleanDesc().length > 0 ? this.cleanDesc() : this.statusText)
                .fontSize(12)
                .fontColor('#E6FFFFFF')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .lineHeight(17)
                .textShadow({ radius: 3, color: '#CC000000', offsetX: 0, offsetY: 1 })
                .width('100%')
                .margin({ top: 4 })
                .onClick(() => {
                  if (this.cleanDesc().length > 0) {
                    this.descDialogVisible = true;
                  }
                })
            }

            Blank()

            // 5 Android `button_detail_all` pills + Link Copy icon (all 6 fit in one row without clipping)
            Scroll() {
              Row({ space: 7 }) {
                this.actionPill('快搜', false, () => this.openQuickSearch())
                this.actionPill(this.reverseSort ? '正序' : '倒序', false, () => this.toggleReverseSort())
                this.actionPill('推送', false, () => this.pushDialogVisible = true)
                this.actionPill('简介', false, () => this.descDialogVisible = true)
                this.actionPill(this.isFavorite ? '★ 已收藏' : '☆ 收藏', this.isFavorite, () => this.toggleFavorite())

                Row() {
                  Image($r('app.media.button_detail_link'))
                    .width(18)
                    .height(18)
                    .fillColor('#FFFFFF')
                }
                .width(30)
                .height(30)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(Color.Transparent)
                .borderRadius(15)
                .focusable(true)
                .onClick(() => this.copyCurrentPlayUrl())
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .align(Alignment.Start)
            .width('100%')
          }
          .height('100%')
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .height('48%')
        .constraintSize({ minHeight: 168, maxHeight: 224 })
        .padding({ left: 28, right: 28, top: 14, bottom: 10 })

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
          // 1. Play flags (`mGridViewFlag`): left-aligned compact dark pills with red bottom underline
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.vod.seriesFlags, (flag: VodSeriesFlag) => {
                Column() {
                  Text(flag.name)
                    .fontSize(12.5)
                    .fontWeight(this.selectedFlag === flag.name ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(this.selectedFlag === flag.name ? '#FFFFFF' : '#CCFFFFFF')
                    .maxLines(1)
                  Row()
                    .width(this.selectedFlag === flag.name ? 28 : 0)
                    .height(2.5)
                    .margin({ top: 2 })
                    .backgroundColor(this.theme().primary)
                    .borderRadius(1.5)
                }
                .height(32)
                .padding({ left: 12, right: 12 })
                .justifyContent(FlexAlign.Center)
                .alignItems(HorizontalAlign.Center)
                .backgroundColor('#B3242426')
                .borderRadius(6)
                .border({ width: 0.5, color: '#1AFFFFFF' })
                .focusable(true)
                .onClick(() => {
                  if (this.selectedFlag !== flag.name) {
                    this.selectedFlag = flag.name;
                    this.selectedGroupIndex = 0;
                    if (this.showPreview) {
                      this.startPreviewPlayback();
                    }
                  }
                })
              }, (flag: VodSeriesFlag) => flag.name)
            }
            .padding({ left: 28, right: 28 })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .align(Alignment.Start)
          .width('100%')
          .height(34)

          // 2. Series range groups (`mSeriesGroupView`): left-aligned compact dark pills with red underline
          if (this.rangeGroups().length > 0) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.rangeGroups(), (grp: SeriesRangeGroup, gIdx: number) => {
                  Column() {
                    Text(grp.label)
                      .fontSize(12)
                      .fontColor(this.selectedGroupIndex === gIdx ? '#FFFFFF' : '#CCFFFFFF')
                    Row()
                      .width(this.selectedGroupIndex === gIdx ? 16 : 0)
                      .height(2.5)
                      .margin({ top: 2 })
                      .backgroundColor(this.theme().primary)
                      .borderRadius(1.5)
                  }
                  .height(28)
                  .padding({ left: 10, right: 10 })
                  .justifyContent(FlexAlign.Center)
                  .alignItems(HorizontalAlign.Center)
                  .backgroundColor('#B3242426')
                  .borderRadius(6)
                  .border({ width: 0.5, color: '#1AFFFFFF' })
                  .focusable(true)
                  .onClick(() => this.selectedGroupIndex = gIdx)
                }, (grp: SeriesRangeGroup) => grp.label)
              }
              .padding({ left: 28, right: 28 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .align(Alignment.Start)
            .width('100%')
            .height(30)
            .margin({ top: 6 })
          }

          // 3. 6-column Episode Grid (`mGridView`): compact dark cards so 2 full rows show on screen
          Grid() {
            ForEach(this.visibleEpisodes(), (ep: VodSeries, idx: number) => {
              GridItem() {
                Text(ep.name)
                  .width('100%')
                  .height(38)
                  .fontSize(13)
                  .fontWeight(this.isEpisodeActive(ep) ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.isEpisodeActive(ep) ? this.theme().primary : '#E6FFFFFF')
                  .textAlign(TextAlign.Center)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: 8, right: 8 })
                  .backgroundColor('#B3242426')
                  .borderRadius(6)
                  .border({ width: 0.5, color: '#1AFFFFFF' })
                  .focusable(true)
                  .onClick(() => this.playEpisode(ep))
              }
            }, (ep: VodSeries, idx: number) => `${this.selectedFlag}_${ep.name}_${idx}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
          .columnsGap(8)
          .rowsGap(8)
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 28, right: 28, top: 8, bottom: 12 })
        }
      }
      .width('100%')
      .height('100%')

      if (this.showPreview && this.previewSniffUrl.length > 0) {
        WebSniffer({
          targetUrl: this.previewSniffUrl,
          clickSelector: this.previewClickSelector,
          customHeadersJson: this.previewSniffHeadersJson,
          debugVisible: false,
          onSniffSuccess: (res: SniffResult) => {
            this.onPreviewSniffSuccess(res);
          },
          onSniffTimeout: () => {
            this.previewSniffUrl = '';
          }
        })
      }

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
