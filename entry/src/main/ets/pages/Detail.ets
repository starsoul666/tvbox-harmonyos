import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import pasteboard from '@ohos.pasteboard';
import { HawkConfig } from '../constants/HawkConfig';
import { PlayerSurface } from '../components/player/PlayerSurface';
import { MediaSourceRequest } from '../domain/playback/PlaybackModels';
import { PlaybackSession } from '../domain/playback/PlaybackSession';
import { visibleOrder, toSourceIndex } from '../domain/playback/PlaybackOrder';
import { SourceBean, SourceSearchResult, VodInfo, VodSeries, VodSeriesFlag } from '../models/TvBoxModels';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, DetailLabels, ThemePalette } from '../services/AppearanceService';
import { HttpClient } from '../services/HttpClient';
import { playbackService } from '../services/PlaybackService';
import { searchSourceStore } from '../services/SearchSourceStore';
import { settingsStore } from '../services/SettingsStore';
import { sourceService } from '../services/SourceService';
import { vodDataStore } from '../services/VodDataStore';
import { errorMessage } from '../utils/ErrorUtil';

/** One "change source" candidate found by quick search on another site. */
class SourceCandidate {
  sourceKey: string;
  sourceName: string;
  vodId: string;
  vodName: string;
  note: string;

  constructor(sourceKey: string, sourceName: string, vodId: string, vodName: string, note: string) {
    this.sourceKey = sourceKey;
    this.sourceName = sourceName;
    this.vodId = vodId;
    this.vodName = vodName;
    this.note = note;
  }
}

interface SeriesGroupRange {
  label: string;
  start: number;
  end: number;
}

@Entry
@Component
struct Detail {
  private readonly httpClient: HttpClient = new HttpClient();
  private previewSession: PlaybackSession = new PlaybackSession();
  private quickSearchToken: number = 0;
  private previewToken: number = 0;

  @State sourceKey: string = '';
  @State vodId: string = '';
  @State sourceName: string = '';
  @State vod: VodInfo | null = null;
  @State loading: boolean = false;
  @State statusText: string = '';
  @State isCollect: boolean = false;
  @State flagIndex: number = 0;
  @State seriesGroupIndex: number = 0;
  @State reverseSort: boolean = false;
  @State descDialogVisible: boolean = false;
  @State candidates: SourceCandidate[] = [];
  @State quickWordTokens: string[] = [];
  @State quickActiveWord: string = '';
  @State searchingSources: boolean = false;
  @State showCandidates: boolean = false;
  @State showPushDialog: boolean = false;
  @State pushAddr: string = '';
  @State pushPort: string = '9978';
  @State pushSending: boolean = false;
  @State lastPlayIndex: number = -1;
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;
  @State showPreview: boolean = true;
  @State previewActive: boolean = false;
  @State previewStatus: string = '';
  @State previewUrl: string = '';

  aboutToAppear(): void {
    this.bindPreviewSession();
    this.initPage();
  }

  aboutToDisappear(): void {
    this.quickSearchToken++;
    this.previewToken++;
    this.previewSession.release();
  }

  onPageShow(): void {
    this.themeSelect = settingsStore.getSync<number>(HawkConfig.THEME_SELECT, this.themeSelect);
    this.localeSelect = settingsStore.getSync<number>(HawkConfig.HOME_LOCALE, this.localeSelect);
    if (this.vod !== null) {
      this.restoreHistoryPosition(this.vod);
    }
  }

  onPageHide(): void {
    if (this.previewActive) {
      this.previewSession.pause();
    }
  }

  onBackPress(): boolean {
    if (this.showCandidates) {
      this.quickSearchToken++;
      this.searchingSources = false;
      this.showCandidates = false;
      return true;
    }
    if (this.descDialogVisible) {
      this.descDialogVisible = false;
      return true;
    }
    if (this.showPushDialog) {
      this.showPushDialog = false;
      return true;
    }
    return false;
  }

  private bindPreviewSession(): void {
    this.previewSession.onStateChange = (state: string) => {
      if (state === 'playing') {
        this.previewStatus = this.localeSelect === 1 ? 'Previewing' : '预览播放中';
      }
    };
    this.previewSession.onError = (message: string) => {
      this.previewStatus = message;
    };
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.showPreview = await settingsStore.get<boolean>(HawkConfig.SHOW_PREVIEW, true);
    this.pushAddr = await settingsStore.get<string>(HawkConfig.PUSH_TO_ADDR, '');
    this.pushPort = await settingsStore.get<string>(HawkConfig.PUSH_TO_PORT, '9978');
    this.statusText = this.labels().waitingParams;
    const rawParams = router.getParams();
    const params = rawParams === undefined ? {} as Record<string, string> : rawParams as Record<string, string>;
    this.sourceKey = params['sourceKey'] === undefined ? '' : String(params['sourceKey']);
    this.vodId = params['vodId'] === undefined ? '' : String(params['vodId']);
    if (this.sourceKey.length === 0 || this.vodId.length === 0) {
      this.statusText = this.labels().missingParams;
      return;
    }

    if (Object.keys(apiConfigService.state.sourceBeanList).length === 0) {
      try {
        await apiConfigService.loadConfigFromSettings(true);
      } catch (error) {
        this.statusText = `${this.labels().configLoadFailedPrefix}${errorMessage(error as Error)}`;
        return;
      }
    }

    if (this.vodId.startsWith('push://') && apiConfigService.state.sourceBeanList['push_agent'] !== undefined) {
      this.sourceKey = 'push_agent';
    }
    const source = apiConfigService.state.sourceBeanList[this.sourceKey];
    if (source === undefined) {
      this.statusText = `${this.labels().sourceNotFoundPrefix}${this.sourceKey}`;
      return;
    }
    this.sourceName = source.name;
    await this.loadDetail(source);
  }

  async loadDetail(source: SourceBean): Promise<void> {
    this.loading = true;
    this.previewActive = false;
    this.previewStatus = '';
    this.statusText = `${this.labels().loadingDetailPrefix}${this.sourceName}`;
    try {
      const detail = await sourceService.getDetail(source, this.vodId);
      if (detail === undefined) {
        this.vod = null;
        this.statusText = this.labels().detailEmpty;
      } else {
        this.vod = detail;
        this.flagIndex = 0;
        this.seriesGroupIndex = 0;
        this.isCollect = vodDataStore.isVodCollect(this.sourceKey, detail.id);
        this.statusText = `${this.labels().loadedPrefix}${this.sourceName}`;
        this.restoreHistoryPosition(detail);
        if (this.showPreview && this.currentSeries().length > 0) {
          this.startPreviewForCurrent();
        }
      }
    } catch (error) {
      this.vod = null;
      this.statusText = `${this.labels().detailLoadFailedPrefix}${errorMessage(error as Error)}`;
    } finally {
      this.loading = false;
    }
  }

  /** Android restores playFlag, playIndex, reverseSort, and jumps to the matching series page group. */
  restoreHistoryPosition(detail: VodInfo): void {
    const saved = vodDataStore.getVodInfo(this.sourceKey, detail.id);
    if (saved === undefined) {
      this.lastPlayIndex = -1;
      return;
    }
    if (saved.reverseSort !== undefined) {
      this.reverseSort = saved.reverseSort;
    }
    if (saved.playFlag !== undefined) {
      const flagPosition = detail.seriesFlags.findIndex((flag: VodSeriesFlag) => flag.name === saved.playFlag);
      if (flagPosition >= 0) {
        this.flagIndex = flagPosition;
      }
    }
    this.lastPlayIndex = saved.playIndex;
    this.syncSeriesGroupToLastPlayed();
  }

  private syncSeriesGroupToLastPlayed(): void {
    const series = this.currentSeries();
    if (series.length === 0 || this.lastPlayIndex < 0) {
      this.seriesGroupIndex = 0;
      return;
    }
    const visIdx = this.reverseSort ? (series.length - 1 - this.lastPlayIndex) : this.lastPlayIndex;
    const chunkSize = this.seriesChunkSize(series.length);
    const pageIdx = Math.floor(visIdx / chunkSize);
    this.seriesGroupIndex = pageIdx >= 0 ? pageIdx : 0;
  }

  /** Android `DetailActivity` adaptive series chunk sizes: 20/30/50/100/150/200/300. */
  private seriesChunkSize(total: number): number {
    if (total <= 40) {
      return 20;
    }
    if (total <= 120) {
      return 30;
    }
    if (total <= 300) {
      return 50;
    }
    if (total <= 600) {
      return 100;
    }
    if (total <= 1200) {
      return 150;
    }
    return 200;
  }

  seriesGroups(): SeriesGroupRange[] {
    const series = this.currentSeries();
    const total = series.length;
    const chunk = this.seriesChunkSize(total);
    if (total <= chunk) {
      return [];
    }
    const ranges: SeriesGroupRange[] = [];
    for (let start = 0; start < total; start += chunk) {
      const end = Math.min(start + chunk, total);
      let label: string;
      if (this.reverseSort) {
        const hi = total - start;
        const lo = total - end + 1;
        label = `${hi}-${lo}`;
      } else {
        label = `${start + 1}-${end}`;
      }
      ranges.push({ label, start, end });
    }
    return ranges;
  }

  pagedVisibleSeries(): VodSeries[] {
    const all = this.visibleSeries();
    const groups = this.seriesGroups();
    if (groups.length === 0) {
      return all;
    }
    const idx = this.seriesGroupIndex >= 0 && this.seriesGroupIndex < groups.length ? this.seriesGroupIndex : 0;
    return all.slice(groups[idx].start, groups[idx].end);
  }

  pagedVisibleOffset(): number {
    const groups = this.seriesGroups();
    if (groups.length === 0) {
      return 0;
    }
    const idx = this.seriesGroupIndex >= 0 && this.seriesGroupIndex < groups.length ? this.seriesGroupIndex : 0;
    return groups[idx].start;
  }

  toggleReverseSort(): void {
    this.reverseSort = !this.reverseSort;
    this.seriesGroupIndex = 0;
    // Android persists reverseSort immediately to VodRecord.
    if (this.vod !== null) {
      const existing = vodDataStore.getVodInfo(this.sourceKey, this.vod.id);
      if (existing !== undefined) {
        existing.reverseSort = this.reverseSort;
        vodDataStore.insertVodRecord(this.sourceKey, existing);
      }
    }
    this.syncSeriesGroupToLastPlayed();
  }

  private async startPreviewForCurrent(): Promise<void> {
    const flag = this.currentFlag();
    const series = this.currentSeries();
    if (flag === undefined || series.length === 0) {
      return;
    }
    const targetIdx = this.lastPlayIndex >= 0 && this.lastPlayIndex < series.length ? this.lastPlayIndex : 0;
    const ep = series[targetIdx];
    const token = ++this.previewToken;
    this.previewActive = true;
    this.previewStatus = this.localeSelect === 1 ? 'Loading preview...' : '加载预览...';
    try {
      const resolved = await playbackService.resolve(this.sourceKey, flag.name, ep.url, '');
      if (token !== this.previewToken) {
        return;
      }
      this.previewUrl = resolved.url;
      const saved = this.vod !== null ? vodDataStore.getVodInfo(this.sourceKey, this.vod.id) : undefined;
      const resumeMs = saved !== undefined && saved.playIndex === targetIdx && saved.progress !== undefined && saved.progress > 0
        ? saved.progress
        : 0;
      await this.previewSession.setSource(
        new MediaSourceRequest(resolved.url, resolved.headers || {}, resumeMs)
      );
    } catch (error) {
      if (token === this.previewToken) {
        this.previewStatus = errorMessage(error as Error);
      }
    }
  }

  playDefaultOrCurrent(): void {
    const series = this.currentSeries();
    if (series.length === 0) {
      return;
    }
    const targetSourceIndex = this.lastPlayIndex >= 0 && this.lastPlayIndex < series.length ? this.lastPlayIndex : 0;
    const visibleIdx = this.reverseSort ? (series.length - 1 - targetSourceIndex) : targetSourceIndex;
    this.openPlay(visibleIdx);
  }

  toggleCollect(): void {
    if (this.vod === null) {
      return;
    }
    if (this.isCollect) {
      vodDataStore.deleteVodCollectByVod(this.sourceKey, this.vod.id);
      this.isCollect = false;
      promptAction.showToast({ message: this.labels().collectRemoved });
    } else {
      vodDataStore.insertVodCollect(this.sourceKey, this.vod);
      this.isCollect = true;
      promptAction.showToast({ message: this.labels().collectAdded });
    }
  }

  currentFlag(): VodSeriesFlag | undefined {
    if (this.vod === null || this.vod.seriesFlags.length === 0) {
      return undefined;
    }
    const index = this.flagIndex >= 0 && this.flagIndex < this.vod.seriesFlags.length ? this.flagIndex : 0;
    return this.vod.seriesFlags[index];
  }

  currentSeries(): VodSeries[] {
    const flag = this.currentFlag();
    if (flag === undefined || this.vod === null) {
      return [];
    }
    const series = this.vod.seriesMap[flag.name];
    return series === undefined ? [] : series;
  }

  visibleSeries(): VodSeries[] {
    return visibleOrder(this.currentSeries(), this.reverseSort);
  }

  isLastPlayed(visibleIndex: number): boolean {
    if (this.lastPlayIndex < 0) {
      return false;
    }
    return toSourceIndex(visibleIndex, this.currentSeries().length, this.reverseSort) === this.lastPlayIndex;
  }

  openPlay(visibleIndex: number): void {
    const flag = this.currentFlag();
    if (this.vod === null || flag === undefined) {
      return;
    }
    const series = this.currentSeries();
    const sourceIndex = toSourceIndex(visibleIndex, series.length, this.reverseSort);
    if (sourceIndex < 0 || sourceIndex >= series.length) {
      return;
    }
    if (this.previewActive) {
      this.previewSession.pause();
    }
    const episode = series[sourceIndex];
    const snapshot = JSON.parse(JSON.stringify(this.vod)) as VodInfo;
    snapshot.playFlag = flag.name;
    snapshot.playIndex = sourceIndex;
    snapshot.playGroup = this.flagIndex;
    snapshot.playNote = episode.name;
    snapshot.rawUrl = episode.url;
    snapshot.last = episode.url;
    snapshot.reverseSort = this.reverseSort;
    if (this.previewActive && this.previewSession.currentPositionMs > 0 && sourceIndex === (this.lastPlayIndex >= 0 ? this.lastPlayIndex : 0)) {
      snapshot.progress = this.previewSession.currentPositionMs;
    }
    vodDataStore.insertVodRecord(this.sourceKey, snapshot);
    this.lastPlayIndex = sourceIndex;
    router.pushUrl({
      url: 'pages/Play',
      params: {
        sourceKey: this.sourceKey,
        vodId: snapshot.id,
        playFlag: flag.name,
        playIndex: `${sourceIndex}`,
        playUrl: episode.url,
        rawUrl: episode.url,
        episodeName: episode.name,
        episodesJson: JSON.stringify(series)
      }
    });
  }

  /** Android `QuickSearchDialog` streaming change-source with word-split chips. */
  async openQuickSearch(customKeyword?: string): Promise<void> {
    if (this.vod === null) {
      return;
    }
    this.showCandidates = true;
    const tokens = sourceService.splitTitleWords(this.vod.name);
    this.quickWordTokens = tokens;
    const keyword = customKeyword !== undefined && customKeyword.trim().length > 0
      ? customKeyword.trim()
      : this.vod.name;
    this.quickActiveWord = keyword;

    const token = ++this.quickSearchToken;
    this.searchingSources = true;
    this.candidates = [];
    this.statusText = `${this.labels().searchingOtherPrefix}${keyword}`;
    const checkedKeys = await searchSourceStore.getCheckedKeys();
    try {
      await sourceService.searchStream(
        keyword,
        false,
        checkedKeys.length > 0 ? checkedKeys : undefined,
        (group: SourceSearchResult) => {
          if (token !== this.quickSearchToken || (group.error !== undefined && group.error.length > 0)) {
            return;
          }
          const added: SourceCandidate[] = [];
          for (const item of group.result.list) {
            if (group.source.key === this.sourceKey && item.id === this.vodId) {
              continue;
            }
            added.push(new SourceCandidate(
              group.source.key,
              group.source.name,
              item.id,
              item.name,
              item.note === undefined ? '' : item.note
            ));
          }
          if (added.length > 0) {
            this.candidates = this.candidates.concat(added);
          }
        },
        () => token !== this.quickSearchToken
      );
      if (token === this.quickSearchToken) {
        this.statusText = this.candidates.length > 0
          ? `${this.labels().otherFoundPrefix}${this.candidates.length}`
          : this.labels().otherNoResult;
      }
    } catch (error) {
      if (token === this.quickSearchToken) {
        this.statusText = `${this.labels().changeSourceFailedPrefix}${errorMessage(error as Error)}`;
      }
    } finally {
      if (token === this.quickSearchToken) {
        this.searchingSources = false;
      }
    }
  }

  async switchToCandidate(candidate: SourceCandidate): Promise<void> {
    const source = apiConfigService.state.sourceBeanList[candidate.sourceKey];
    if (source === undefined) {
      return;
    }
    this.quickSearchToken++;
    this.showCandidates = false;
    this.sourceKey = candidate.sourceKey;
    this.sourceName = source.name;
    this.vodId = candidate.vodId;
    this.reverseSort = false;
    await this.loadDetail(source);
  }

  async sendMirrorPush(): Promise<void> {
    const addr = this.pushAddr.trim();
    const port = this.pushPort.trim().length > 0 ? this.pushPort.trim() : '9978';
    if (addr.length === 0) {
      promptAction.showToast({ message: this.localeSelect === 1 ? 'Enter target IP' : '请输入目标设备 IP' });
      return;
    }
    await settingsStore.put(HawkConfig.PUSH_TO_ADDR, addr);
    await settingsStore.put(HawkConfig.PUSH_TO_PORT, port);
    const base = addr.startsWith('http://') || addr.startsWith('https://')
      ? addr
      : `http://${addr}:${port}`;
    this.pushSending = true;
    try {
      await this.httpClient.postFormText(`${base}/action`, {
        do: 'mirror',
        id: this.vodId,
        sourceKey: this.sourceKey
      });
      this.showPushDialog = false;
      promptAction.showToast({ message: this.localeSelect === 1 ? 'Mirrored to remote TVBox' : '已推送详情到远端 TVBox' });
    } catch (error) {
      promptAction.showToast({ message: `${this.localeSelect === 1 ? 'Push failed: ' : '推送失败：'}${errorMessage(error as Error)}` });
    } finally {
      this.pushSending = false;
    }
  }

  openPushPage(): void {
    const series = this.currentSeries();
    const idx = this.lastPlayIndex >= 0 && this.lastPlayIndex < series.length ? this.lastPlayIndex : 0;
    this.showPushDialog = false;
    router.pushUrl({
      url: 'pages/Push',
      params: { url: series.length > 0 ? series[idx].url : '' }
    });
  }

  copyText(text: string, hint: string): void {
    if (text.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setDataSync(data);
      promptAction.showToast({ message: hint });
    } catch (_error) {
    }
  }

  stripHtml(text: string | undefined): string {
    if (text === undefined || text.length === 0) {
      return '';
    }
    return text.replace(/<[^>]+>/g, '').replace(/&nbsp;/gi, ' ').trim();
  }

  valueOrEmpty(value: string | undefined): string {
    return value === undefined ? '' : value;
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): DetailLabels {
    appearanceService.setLocale(this.localeSelect);
    return appearanceService.detailLabels();
  }

  @Builder
  quickSearchDialog() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          this.quickSearchToken++;
          this.searchingSources = false;
          this.showCandidates = false;
        })

      Column() {
        Row() {
          Row()
            .width(5)
            .height(20)
            .backgroundColor(this.theme().primary)
            .borderRadius(3)
          Text(`${this.labels().candidatesPrefix}${this.candidates.length}`)
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .margin({ left: 10 })
            .layoutWeight(1)
          if (this.searchingSources) {
            LoadingProgress().width(18).height(18).color(this.theme().primary).margin({ right: 10 })
          }
          Button(this.labels().close)
            .height(32)
            .fontSize(13)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => {
              this.quickSearchToken++;
              this.searchingSources = false;
              this.showCandidates = false;
            })
        }
        .width('100%')

        if (this.quickWordTokens.length > 0) {
          Scroll() {
            Row() {
              ForEach(this.quickWordTokens, (word: string) => {
                Text(word)
                  .fontSize(12)
                  .fontColor(this.theme().text)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .margin({ right: 8 })
                  .backgroundColor(this.quickActiveWord === word ? this.theme().primary : this.theme().fieldBg)
                  .borderRadius(12)
                  .onClick(() => this.openQuickSearch(word))
              }, (word: string) => word)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .height(34)
          .margin({ top: 10 })
        }

        List() {
          ForEach(this.candidates, (candidate: SourceCandidate) => {
            ListItem() {
              Row() {
                Text(candidate.sourceName)
                  .fontSize(13)
                  .fontColor(this.theme().primarySoft)
                  .width(120)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(candidate.vodName)
                  .fontSize(14)
                  .fontColor(this.theme().text)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(candidate.note)
                  .fontSize(12)
                  .fontColor(this.theme().mutedText)
                  .width(100)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .backgroundColor(this.theme().fieldBg)
              .borderRadius(8)
              .margin({ top: 6 })
              .focusable(true)
              .onClick(() => this.switchToCandidate(candidate))
            }
          }, (candidate: SourceCandidate, idx: number) => `${candidate.sourceKey}:${candidate.vodId}:${idx}`)
        }
        .width('100%')
        .layoutWeight(1)
        .margin({ top: 8 })
      }
      .width('74%')
      .height('78%')
      .padding(20)
      .backgroundColor(this.theme().cardBg)
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  descModalDialog() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => this.descDialogVisible = false)

      Column() {
        Row() {
          Text(this.vod !== null ? this.vod.name : '')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Button(this.localeSelect === 1 ? 'Copy' : '复制')
            .height(32)
            .fontSize(12)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.copyText(
              this.stripHtml(this.vod?.des),
              this.localeSelect === 1 ? 'Description copied' : '简介已复制'
            ))
          Button(this.labels().close)
            .height(32)
            .fontSize(12)
            .margin({ left: 8 })
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .onClick(() => this.descDialogVisible = false)
        }
        .width('100%')

        Scroll() {
          Text(this.stripHtml(this.vod?.des) || this.labels().noDesc)
            .fontSize(15)
            .lineHeight(24)
            .fontColor(this.theme().text)
            .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .margin({ top: 14 })
      }
      .width('70%')
      .height('68%')
      .padding(20)
      .backgroundColor(this.theme().cardBg)
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  pushMirrorDialog() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => this.showPushDialog = false)

      Column() {
        Text(this.localeSelect === 1 ? 'Push to Remote TVBox' : '推送到远端 TVBox')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().text)
        Row() {
          TextInput({ text: this.pushAddr, placeholder: '192.168.1.x' })
            .height(42)
            .fontSize(14)
            .fontColor(this.theme().text)
            .backgroundColor(this.theme().fieldBg)
            .borderRadius(8)
            .layoutWeight(1)
            .onChange((v: string) => this.pushAddr = v)
          TextInput({ text: this.pushPort, placeholder: '9978' })
            .height(42)
            .fontSize(14)
            .fontColor(this.theme().text)
            .backgroundColor(this.theme().fieldBg)
            .borderRadius(8)
            .width(88)
            .margin({ left: 8 })
            .onChange((v: string) => this.pushPort = v)
        }
        .width('100%')
        .margin({ top: 14 })
        Row() {
          Button(this.localeSelect === 1 ? 'URL Push Page' : '打开推送页')
            .height(38)
            .layoutWeight(1)
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .onClick(() => this.openPushPage())
          Button(this.pushSending ? '...' : (this.localeSelect === 1 ? 'Mirror Push' : '镜像推送'))
            .height(38)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .enabled(!this.pushSending)
            .onClick(() => this.sendMirrorPush())
        }
        .width('100%')
        .margin({ top: 16 })
      }
      .width(420)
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
        // Header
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
          Text(this.labels().title)
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
            .margin({ left: 10 })
          Text(this.sourceName)
            .fontSize(13)
            .fontColor(this.theme().primarySoft)
            .margin({ left: 10 })
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Button(this.localeSelect === 1 ? 'Play' : '播放')
            .height(34)
            .backgroundColor(this.theme().primary)
            .fontColor('#ffffff')
            .enabled(this.vod !== null && this.currentSeries().length > 0)
            .onClick(() => this.playDefaultOrCurrent())
          Button(this.searchingSources ? this.labels().searching : this.labels().changeSource)
            .height(34)
            .margin({ left: 8 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.vod !== null)
            .onClick(() => this.openQuickSearch())
          Button(this.labels().push)
            .height(34)
            .margin({ left: 8 })
            .backgroundColor(this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.vod !== null)
            .onClick(() => this.showPushDialog = true)
          Button(this.isCollect ? this.labels().uncollect : this.labels().collect)
            .height(34)
            .margin({ left: 8 })
            .backgroundColor(this.isCollect ? this.theme().cardActiveBg : this.theme().panelBg)
            .fontColor(this.theme().text)
            .enabled(this.vod !== null)
            .onClick(() => this.toggleCollect())
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.loading) {
          Column() {
            LoadingProgress().width(44).height(44).color(this.theme().primary)
            Text(this.statusText).fontSize(15).fontColor(this.theme().mutedText).margin({ top: 10 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.vod === null) {
          Column() {
            Text(this.statusText || this.labels().empty).fontSize(16).fontColor(this.theme().mutedText)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column() {
              // Top Metadata + Embedded Preview / Poster
              Row() {
                if (this.previewActive) {
                  Stack({ alignContent: Alignment.BottomEnd }) {
                    Column() {
                      PlayerSurface({ session: this.previewSession })
                    }
                    .width(268)
                    .height(164)
                    .borderRadius(10)
                    .clip(true)
                    .backgroundColor(Color.Black)

                    Row() {
                      Text(this.previewStatus)
                        .fontSize(11)
                        .fontColor('#ffffff')
                        .maxLines(1)
                        .layoutWeight(1)
                      Text(this.localeSelect === 1 ? 'Fullscreen' : '全屏')
                        .fontSize(11)
                        .fontWeight(FontWeight.Bold)
                        .fontColor('#ffffff')
                        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                        .backgroundColor(this.theme().primary)
                        .borderRadius(6)
                    }
                    .width('100%')
                    .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                    .backgroundColor('#88000000')
                  }
                  .width(268)
                  .height(164)
                  .onClick(() => this.playDefaultOrCurrent())
                } else {
                  Stack({ alignContent: Alignment.Bottom }) {
                    if (this.vod.pic !== undefined && this.vod.pic.length > 0) {
                      Image(this.valueOrEmpty(this.vod.pic))
                        .width(126)
                        .height(176)
                        .borderRadius(10)
                        .objectFit(ImageFit.Cover)
                        .alt($r('app.media.app_icon'))
                    } else {
                      Column() {
                        Text(this.labels().noCover).fontSize(14).fontColor(this.theme().mutedText)
                      }
                      .width(126)
                      .height(176)
                      .borderRadius(10)
                      .justifyContent(FlexAlign.Center)
                      .backgroundColor(this.theme().fieldBg)
                    }
                    Text(this.localeSelect === 1 ? 'Tap to Play' : '点击播放')
                      .fontSize(11)
                      .fontColor('#ffffff')
                      .width('100%')
                      .textAlign(TextAlign.Center)
                      .padding({ top: 4, bottom: 4 })
                      .backgroundColor('#88000000')
                      .borderRadius({ bottomLeft: 10, bottomRight: 10 })
                  }
                  .width(126)
                  .height(176)
                  .onClick(() => this.playDefaultOrCurrent())
                }

                Column() {
                  Text(this.vod.name)
                    .fontSize(24)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.theme().text)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .onClick(() => this.copyText(
                      this.vod ? this.vod.name : '',
                      this.localeSelect === 1 ? 'Title copied' : '片名已复制'
                    ))

                  Text(`${this.valueOrEmpty(this.vod.type)}  ${this.vod.year !== undefined ? `${this.vod.year}` : ''}  ${this.valueOrEmpty(this.vod.area)}  ${this.valueOrEmpty(this.vod.lang)}`.trim())
                    .fontSize(13)
                    .fontColor(this.theme().mutedText)
                    .margin({ top: 8 })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  if (this.valueOrEmpty(this.vod.note).length > 0) {
                    Text(this.valueOrEmpty(this.vod.note))
                      .fontSize(13)
                      .fontColor(this.theme().primarySoft)
                      .margin({ top: 5 })
                  }
                  if (this.valueOrEmpty(this.vod.director).length > 0) {
                    Text(`${this.labels().directorPrefix}${this.valueOrEmpty(this.vod.director)}`)
                      .fontSize(13)
                      .fontColor(this.theme().text)
                      .margin({ top: 6 })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  if (this.valueOrEmpty(this.vod.actor).length > 0) {
                    Text(`${this.labels().actorPrefix}${this.valueOrEmpty(this.vod.actor)}`)
                      .fontSize(13)
                      .fontColor(this.theme().text)
                      .margin({ top: 4 })
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  if (this.stripHtml(this.vod.des).length > 0) {
                    Text(this.stripHtml(this.vod.des))
                      .fontSize(13)
                      .fontColor(this.theme().mutedText)
                      .margin({ top: 6 })
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .onClick(() => this.descDialogVisible = true)
                      .gesture(
                        LongPressGesture({ repeat: false })
                          .onAction(() => this.copyText(
                            this.stripHtml(this.vod?.des),
                            this.localeSelect === 1 ? 'Description copied' : '简介已复制'
                          ))
                      )
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: 18 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)

              // Play List Header
              Row() {
                Text(this.labels().playList)
                  .fontSize(18)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.theme().text)
                  .layoutWeight(1)
                if (this.previewUrl.length > 0) {
                  Button(this.localeSelect === 1 ? 'Copy URL' : '复制地址')
                    .height(30)
                    .fontSize(12)
                    .margin({ right: 8 })
                    .backgroundColor(this.theme().panelBg)
                    .fontColor(this.theme().text)
                    .onClick(() => this.copyText(
                      this.previewUrl,
                      this.localeSelect === 1 ? 'Play URL copied' : '播放地址已复制'
                    ))
                }
                Text(`${this.currentSeries().length}${this.labels().episodeSuffix}`)
                  .fontSize(13)
                  .fontColor(this.theme().mutedText)
                  .margin({ right: 10 })
                Button(this.reverseSort ? this.labels().ascending : this.labels().descending)
                  .height(32)
                  .fontSize(12)
                  .backgroundColor(this.theme().panelBg)
                  .fontColor(this.theme().text)
                  .enabled(this.currentSeries().length > 1)
                  .onClick(() => this.toggleReverseSort())
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .margin({ top: 18 })

              if (this.vod.seriesFlags.length === 0) {
                Text(this.labels().noPlayUrl)
                  .fontSize(15)
                  .fontColor(this.theme().mutedText)
                  .margin({ top: 12 })
                  .width('100%')
              } else {
                // Flag tabs
                Scroll() {
                  Row() {
                    ForEach(this.vod.seriesFlags, (flag: VodSeriesFlag, index: number) => {
                      Text(flag.name)
                        .fontSize(14)
                        .fontColor(this.theme().text)
                        .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                        .margin({ right: 8 })
                        .backgroundColor(this.flagIndex === index ? this.theme().primary : this.theme().panelBg)
                        .borderRadius(8)
                        .focusable(true)
                        .onClick(() => {
                          this.flagIndex = index;
                          this.seriesGroupIndex = 0;
                        })
                    }, (flag: VodSeriesFlag) => flag.name)
                  }
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
                .width('100%')
                .margin({ top: 10 })

                // Series Range Pagination Groups (Android `mSeriesGroupView`)
                if (this.seriesGroups().length > 0) {
                  Scroll() {
                    Row() {
                      ForEach(this.seriesGroups(), (group: SeriesGroupRange, idx: number) => {
                        Text(group.label)
                          .fontSize(12)
                          .fontColor(this.seriesGroupIndex === idx ? '#ffffff' : this.theme().mutedText)
                          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                          .margin({ right: 8 })
                          .backgroundColor(this.seriesGroupIndex === idx ? this.theme().cardActiveBg : this.theme().fieldBg)
                          .borderRadius(6)
                          .onClick(() => this.seriesGroupIndex = idx)
                      }, (group: SeriesGroupRange) => `${group.label}:${this.reverseSort}`)
                    }
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .width('100%')
                  .margin({ top: 10 })
                }

                // Episodes Grid
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.pagedVisibleSeries(), (episode: VodSeries, idx: number) => {
                    Text(episode.name)
                      .fontSize(13)
                      .fontColor(this.isLastPlayed(this.pagedVisibleOffset() + idx) ? '#fbbf24' : this.theme().text)
                      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                      .margin({ right: 8, top: 8 })
                      .backgroundColor(this.isLastPlayed(this.pagedVisibleOffset() + idx) ? this.theme().cardActiveBg : this.theme().panelBg)
                      .borderRadius(8)
                      .focusable(true)
                      .onClick(() => this.openPlay(this.pagedVisibleOffset() + idx))
                  }, (episode: VodSeries, idx: number) => `${this.flagIndex}:${this.seriesGroupIndex}:${idx}:${episode.url}`)
                }
                .width('100%')
                .margin({ bottom: 24 })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .layoutWeight(1)
          .margin({ top: 12 })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 32, right: 32, top: 20, bottom: 16 })

      if (this.showCandidates) {
        this.quickSearchDialog()
      }
      if (this.descDialogVisible) {
        this.descModalDialog()
      }
      if (this.showPushDialog) {
        this.pushMirrorDialog()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
