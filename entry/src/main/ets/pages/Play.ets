import router from '@ohos.router';
import window from '@ohos.window';
import media from '@ohos.multimedia.media';
import PiPWindow from '@ohos.PiPWindow';
import promptAction from '@ohos.promptAction';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { HawkConfig } from '../constants/HawkConfig';
import { PlayerSurface } from '../components/player/PlayerSurface';
import { DanmuOverlay } from '../components/player/DanmuOverlay';
import { SubtitleOverlay } from '../components/player/SubtitleOverlay';
import { SniffResult, WebSniffer } from '../components/player/WebSniffer';
import { MediaSourceRequest, MediaTrack, ScaleNames, SpeedValues } from '../domain/playback/PlaybackModels';
import { PlaybackSession } from '../domain/playback/PlaybackSession';
import { PlayerConfig } from '../domain/playback/PlayerConfig';
import { nextEpisodeIndex, previousEpisodeIndex } from '../domain/playback/PlaybackOrder';
import { ParseBean, VodInfo, VodSeries } from '../models/TvBoxModels';
import { apiConfigService } from '../services/ApiConfigService';
import { appearanceService, PlayLabels, ThemePalette } from '../services/AppearanceService';
import { PlaybackResolveResult, playbackService } from '../services/PlaybackService';
import { DanmuConfig, DanmuItem, danmuService } from '../services/DanmuService';
import { OnlineSubtitleItem, SubtitleCue, subtitleService } from '../services/SubtitleService';
import { localServerService } from '../services/LocalServerService';
import { mediaSessionService } from '../services/MediaSessionService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';
import { asArray, asRecord, JsonNode, parseJson, safeString } from '../utils/JsonUtil';
import { errorMessage } from '../utils/ErrorUtil';

interface DanmuSpeedOption {
  label: string;
  value: number;
}

@Entry
@Component
struct Play {
  private session: PlaybackSession = new PlaybackSession();
  private xComponentController: XComponentController = new XComponentController();
  private resolveSeq: number = 0;
  private parseManuallySelected: boolean = false;
  private controlsTimer: number = -1;
  private clockTimer: number = -1;
  private hudTimer: number = -1;
  private skipEndArmed: boolean = true;
  private retryAttempted: boolean = false;
  private lastHeaders: Record<string, string> = {};

  // Touch gesture state (phone/tablet)
  private panMode: string = ''; // 'seek' | 'brightness' | 'volume'
  private panStartX: number = 0;
  private panStartY: number = 0;
  private panStartPosMs: number = 0;
  private panStartBrightness: number = 0.5;
  private panStartVolume: number = 0.8;
  private longPressSavedSpeed: number = 1.0;
  private viewWidth: number = 800;
  private viewHeight: number = 400;
  private brightnessLevel: number = 0.5;
  private volumeLevel: number = 0.8;

  private readonly danmuSpeedOptions: DanmuSpeedOption[] = [
    { label: '超慢', value: 2.4 },
    { label: '慢', value: 1.8 },
    { label: '适中', value: 1.5 },
    { label: '快', value: 1.0 }
  ];
  private readonly subtitleStyleNames: string[] = ['白字', '黄字', '绿字', '蓝字', '粉字'];

  @State sourceKey: string = '';
  @State vodId: string = '';
  @State playFlag: string = '';
  @State playIndex: number = 0;
  @State rawUrl: string = '';
  @State playUrl: string = '';
  @State title: string = '';
  @State episodeName: string = '';
  @State currentTimeMs: number = 0;
  @State durationMs: number = 0;
  @State isPlaying: boolean = true;
  @State buffering: boolean = false;
  @State videoWidth: number = 0;
  @State videoHeight: number = 0;
  @State clockText: string = '';
  @State statusText: string = '';
  @State errorText: string = '';
  @State parseStatus: string = '';
  @State parseWarning: string = '';
  @State resolving: boolean = false;
  @State selectedParseName: string = '';
  @State parses: ParseBean[] = [];
  @State recordVod: VodInfo | null = null;
  @State episodes: VodSeries[] = [];
  @State controlsVisible: boolean = true;
  @State locked: boolean = false;
  @State panel: string = '';
  @State gestureHudText: string = '';
  @State boostActive: boolean = false;

  @State playerConfig: PlayerConfig = new PlayerConfig();
  @State speed: number = 1.0;
  @State scaleMode: number = 0;
  @State skipStartSeconds: number = 0;
  @State skipEndSeconds: number = 0;
  @State timeStepSeconds: number = 5;
  @State audioTracks: MediaTrack[] = [];
  @State subtitleTracks: MediaTrack[] = [];
  @State selectedAudioTrack: number = -1;
  @State selectedSubtitleTrack: number = -1;
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;
  @State screenDisplay: boolean = true;

  @State danmuItems: DanmuItem[] = [];
  @State danmuConfig: DanmuConfig = { open: true, maxLine: 3, speed: 1.5, alpha: 0.9, sizeScale: 0.8, randomColor: false };
  @State danmuVisible: boolean = false;
  @State subtitleCues: SubtitleCue[] = [];
  @State subtitleVisible: boolean = true;
  @State subtitleFontSize: number = 24;
  @State subtitleDelayMs: number = 0;
  @State subtitleStyleIndex: number = 0;
  @State subtitleSearchQuery: string = '';
  @State subtitleSearchResults: OnlineSubtitleItem[] = [];
  @State subtitleSearching: boolean = false;
  @State sniffTargetUrl: string = '';
  @State sniffClickSelector: string = '';
  @State sniffHeadersJson: string = '';
  @State debugOpen: boolean = false;
  @State backgroundPlayType: number = 0;

  aboutToAppear(): void {
    this.updateClock();
    this.clockTimer = setInterval(() => this.updateClock(), 5000);
    this.bindSession();
    this.initPage();
  }

  aboutToDisappear(): void {
    this.savePlaybackRecord();
    this.clearControlsTimer();
    this.sniffTargetUrl = '';
    if (this.clockTimer !== -1) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    if (this.hudTimer !== -1) {
      clearTimeout(this.hudTimer);
      this.hudTimer = -1;
    }
    mediaSessionService.release();
    this.session.release();
  }

  onBackPress(): boolean {
    if (this.locked) {
      this.showGestureHud(this.localeSelect === 1 ? 'Screen locked — tap unlock' : '屏幕已锁定，请点击解锁');
      return true;
    }
    if (this.panel.length > 0) {
      this.panel = '';
      return true;
    }
    return false;
  }

  bindSession(): void {
    this.session.onTimeUpdate = (positionMs: number) => {
      if (this.panMode !== 'seek') {
        this.currentTimeMs = positionMs;
      }
      this.applySkipEnd();
    };
    this.session.onDurationUpdate = (durationMs: number) => {
      this.durationMs = durationMs;
    };
    this.session.onVideoSizeChange = (width: number, height: number) => {
      this.videoWidth = width;
      this.videoHeight = height;
    };
    this.session.onBufferingUpdate = (infoType: media.BufferingInfoType, _value: number) => {
      if (infoType === media.BufferingInfoType.BUFFERING_START) {
        this.buffering = true;
      } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
        this.buffering = false;
      }
    };
    this.session.onStateChange = (state: string) => {
      if (state === 'playing') {
        this.isPlaying = true;
        this.buffering = false;
        this.retryAttempted = false;
        this.statusText = this.labels().playing;
        this.errorText = '';
      } else if (state === 'paused') {
        this.isPlaying = false;
        this.buffering = false;
        this.statusText = this.labels().paused;
      } else if (state === 'initialized') {
        this.buffering = true;
      }
    };
    this.session.onEndOfStream = () => {
      this.isPlaying = false;
      this.buffering = false;
      this.statusText = this.labels().ended;
      this.playNextEpisode();
    };
    this.session.onError = (message: string) => {
      this.buffering = false;
      if (!this.retryAttempted && this.playUrl.length > 0) {
        this.retryAttempted = true;
        this.statusText = this.localeSelect === 1 ? 'Retrying playback...' : '播放出错，正在自动重试...';
        this.startPlayback(this.playUrl, this.lastHeaders);
        return;
      }
      this.errorText = `${this.labels().failedPrefix}${message}`;
      this.statusText = this.labels().failed;
      this.isPlaying = false;
    };
    this.session.onTracksReady = (audio: MediaTrack[], subtitle: MediaTrack[]) => {
      this.audioTracks = audio;
      this.subtitleTracks = subtitle;
    };
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.screenDisplay = await settingsStore.get<boolean>(HawkConfig.SCREEN_DISPLAY, true);
    this.timeStepSeconds = await settingsStore.get<number>(HawkConfig.PLAY_TIME_STEP, 5);
    this.debugOpen = await settingsStore.get<boolean>(HawkConfig.DEBUG_OPEN, false);
    this.backgroundPlayType = await settingsStore.get<number>(HawkConfig.BACKGROUND_PLAY_TYPE, 0);
    mediaSessionService.initSession(getContext(this), {
      onPlay: () => this.session.play(),
      onPause: () => this.session.pause(),
      onNext: () => this.playNextEpisode(),
      onPrevious: () => this.playPreviousEpisode(),
      onSeek: (timeMs: number) => this.seekTo(timeMs)
    });
    this.title = this.labels().defaultTitle;
    this.statusText = this.labels().preparing;
    await this.loadDanmuConfig();
    await this.loadSubtitleConfig();
    await this.ensureConfigLoaded();

    const rawParams = router.getParams();
    const params = rawParams === undefined ? {} as Record<string, string> : rawParams as Record<string, string>;
    this.sourceKey = params['sourceKey'] === undefined ? '' : String(params['sourceKey']);
    this.vodId = params['vodId'] === undefined ? '' : String(params['vodId']);
    const paramVodName = params['vodName'] === undefined ? '' : String(params['vodName']);
    this.playFlag = params['playFlag'] === undefined ? '' : String(params['playFlag']);
    this.playIndex = this.toNumber(params['playIndex']);
    this.rawUrl = params['rawUrl'] === undefined ? '' : String(params['rawUrl']);
    const requestedPlayUrl = params['playUrl'] === undefined ? '' : String(params['playUrl']);
    if (this.rawUrl.length === 0) {
      this.rawUrl = requestedPlayUrl;
    }
    const requestedEpisodeName = params['episodeName'] === undefined ? '' : String(params['episodeName']);
    let playerCfgJson = params['playerCfg'] === undefined ? '' : String(params['playerCfg']);
    this.episodes = this.parseEpisodes(params['episodesJson']);

    const saved = this.sourceKey.length > 0 && this.vodId.length > 0
      ? vodDataStore.getVodInfo(this.sourceKey, this.vodId)
      : undefined;
    let resumeMs = 0;
    if (saved !== undefined) {
      this.recordVod = saved;
      this.title = saved.name;
      this.episodeName = requestedEpisodeName.length > 0
        ? requestedEpisodeName
        : saved.playNote === undefined ? this.playFlag : saved.playNote;
      if (this.rawUrl.length === 0 && saved.rawUrl !== undefined) {
        this.rawUrl = saved.rawUrl;
      }
      if (playerCfgJson.length === 0 && saved.playerCfg !== undefined) {
        playerCfgJson = saved.playerCfg;
      }
      if (this.episodes.length === 0 && saved.playFlag !== undefined && saved.seriesMap[saved.playFlag] !== undefined) {
        this.episodes = saved.seriesMap[saved.playFlag];
      }
      const sameEpisode = saved.playIndex === this.playIndex &&
        ((saved.rawUrl !== undefined && saved.rawUrl === this.rawUrl) ||
          saved.last === undefined ||
          saved.last.length === 0 ||
          saved.last === requestedPlayUrl);
      if (sameEpisode && saved.progress !== undefined && saved.progress > 0) {
        resumeMs = saved.progress;
      }
    } else {
      this.recordVod = this.createMinimalVod(paramVodName);
      this.title = this.recordVod.name;
      this.episodeName = requestedEpisodeName.length > 0 ? requestedEpisodeName : this.playFlag;
    }

    this.subtitleSearchQuery = this.title;
    await this.applyPlayerConfig(playerCfgJson);
    // Android enforces max(savedProgress, skipStartSeconds * 1000).
    this.currentTimeMs = Math.max(resumeMs, this.skipStartSeconds * 1000);

    if (this.rawUrl.length === 0 && this.recordVod !== null && this.recordVod.rawUrl !== undefined) {
      this.rawUrl = this.recordVod.rawUrl;
    }
    if (this.rawUrl.length === 0 && this.recordVod !== null && this.recordVod.last !== undefined) {
      this.rawUrl = this.recordVod.last;
    }
    if (this.rawUrl.length === 0) {
      this.statusText = this.labels().missingUrl;
      this.errorText = this.labels().cannotPlayEmpty;
      this.isPlaying = false;
    } else {
      await this.resolveCurrentUrl();
    }
    this.scheduleHideControls();
  }

  async applyPlayerConfig(playerCfgJson: string): Promise<void> {
    const config = PlayerConfig.parse(playerCfgJson);
    if (playerCfgJson.length === 0) {
      config.scale = await settingsStore.get<number>(HawkConfig.PLAY_SCALE, 0);
      config.playerType = await settingsStore.get<number>(HawkConfig.PLAY_TYPE, 1);
      config.renderType = await settingsStore.get<number>(HawkConfig.PLAY_RENDER, 0);
      config.ijkCodec = await settingsStore.get<string>(HawkConfig.IJK_CODEC, '硬解码');
    }
    this.playerConfig = config;
    this.speed = config.speed;
    this.scaleMode = config.scale;
    this.skipStartSeconds = config.skipStartSeconds;
    this.skipEndSeconds = config.skipEndSeconds;
    this.session.setSpeed(this.speed);
    this.session.setScale(this.scaleMode);
  }

  async ensureConfigLoaded(): Promise<void> {
    if (Object.keys(apiConfigService.state.sourceBeanList).length === 0) {
      try {
        await apiConfigService.loadConfigFromSettings(true);
      } catch (_error) {
      }
    }
    this.parses = apiConfigService.state.parseBeanList;
    if (this.selectedParseName.length === 0 && apiConfigService.state.defaultParse !== undefined) {
      this.selectedParseName = apiConfigService.state.defaultParse.name;
    }
  }

  private updateClock(): void {
    const now = new Date();
    const hh = now.getHours() < 10 ? `0${now.getHours()}` : `${now.getHours()}`;
    const mm = now.getMinutes() < 10 ? `0${now.getMinutes()}` : `${now.getMinutes()}`;
    this.clockText = `${hh}:${mm}`;
  }

  estimatedFinishText(): string {
    if (this.durationMs <= 0 || this.currentTimeMs >= this.durationMs) {
      return '';
    }
    const remainMs = (this.durationMs - this.currentTimeMs) / (this.speed > 0 ? this.speed : 1);
    const finish = new Date(Date.now() + remainMs);
    const hh = finish.getHours() < 10 ? `0${finish.getHours()}` : `${finish.getHours()}`;
    const mm = finish.getMinutes() < 10 ? `0${finish.getMinutes()}` : `${finish.getMinutes()}`;
    return this.localeSelect === 1 ? `End ${hh}:${mm}` : `预计 ${hh}:${mm} 结束`;
  }

  toNumber(value: string | undefined): number {
    if (value === undefined || value.length === 0) {
      return 0;
    }
    const parsed = Number(value);
    return Number.isFinite(parsed) ? Math.trunc(parsed) : 0;
  }

  parseEpisodes(value: string | undefined): VodSeries[] {
    if (value === undefined || value.length === 0) {
      return [];
    }
    try {
      const rows: JsonNode[] = asArray(parseJson(value));
      const result: VodSeries[] = [];
      for (const item of rows) {
        const row: Record<string, JsonNode> = asRecord(item);
        const url = safeString(row, 'url');
        if (url.length > 0) {
          result.push({
            name: safeString(row, 'name', `${this.labels().episodeFallbackPrefix}${result.length + 1}${this.labels().episodeFallbackSuffix}`),
            url
          });
        }
      }
      return result;
    } catch (_error) {
      return [];
    }
  }

  createMinimalVod(customName: string): VodInfo {
    return {
      id: this.vodId.length > 0 ? this.vodId : this.rawUrl,
      name: customName.length > 0 ? customName : (this.vodId.length > 0 ? this.vodId : this.labels().externalTitle),
      seriesFlags: [],
      seriesMap: {},
      playIndex: this.playIndex,
      playGroup: 0,
      playGroupCount: 0,
      playFlag: this.playFlag,
      playNote: this.episodeName,
      sourceKey: this.sourceKey
    };
  }

  togglePlay(): void {
    if (this.playUrl.length === 0 || this.resolving) {
      return;
    }
    if (this.isPlaying) {
      this.session.pause();
    } else {
      this.session.play();
    }
  }

  replayFromStart(): void {
    this.currentTimeMs = this.skipStartSeconds * 1000;
    this.retryAttempted = false;
    this.resolveCurrentUrl();
  }

  seekTo(positionMs: number): void {
    const clamped = positionMs < 0 ? 0 : (this.durationMs > 0 && positionMs > this.durationMs ? this.durationMs : positionMs);
    this.currentTimeMs = clamped;
    this.session.seek(clamped);
  }

  seekBy(deltaSeconds: number): void {
    this.seekTo(this.currentTimeMs + deltaSeconds * 1000);
    const sign = deltaSeconds >= 0 ? '+' : '';
    this.showGestureHud(`${sign}${deltaSeconds}s  (${this.formatTime(this.currentTimeMs)})`);
  }

  applySkipEnd(): void {
    if (!this.skipEndArmed || this.skipEndSeconds <= 0 || this.durationMs <= 0 || this.currentTimeMs <= 0) {
      return;
    }
    if (this.currentTimeMs + this.skipEndSeconds * 1000 >= this.durationMs) {
      this.skipEndArmed = false;
      this.currentTimeMs = 0;
      this.playNextEpisode();
    }
  }

  playNextEpisode(): void {
    const next = nextEpisodeIndex(this.playIndex, this.episodes.length);
    if (next >= 0) {
      this.openEpisode(next);
    } else {
      promptAction.showToast({ message: this.localeSelect === 1 ? 'Already last episode' : '已是最后一集' });
    }
  }

  playPreviousEpisode(): void {
    const previous = previousEpisodeIndex(this.playIndex, this.episodes.length);
    if (previous >= 0) {
      this.openEpisode(previous);
    } else {
      promptAction.showToast({ message: this.localeSelect === 1 ? 'Already first episode' : '已是第一集' });
    }
  }

  async openEpisode(index: number): Promise<void> {
    if (index < 0 || index >= this.episodes.length) {
      return;
    }
    const episode = this.episodes[index];
    this.savePlaybackRecord();
    this.playIndex = index;
    this.rawUrl = episode.url;
    this.playUrl = '';
    this.episodeName = episode.name;
    this.currentTimeMs = this.skipStartSeconds * 1000;
    this.durationMs = 0;
    this.videoWidth = 0;
    this.videoHeight = 0;
    this.errorText = '';
    this.parseWarning = '';
    this.parseStatus = '';
    this.isPlaying = true;
    this.retryAttempted = false;
    this.skipEndArmed = true;
    this.audioTracks = [];
    this.subtitleTracks = [];
    this.danmuItems = [];
    this.subtitleCues = [];
    this.danmuVisible = false;
    this.subtitleVisible = false;
    await this.resolveCurrentUrl();
  }

  async selectParse(parse: ParseBean): Promise<void> {
    if (this.resolving) {
      return;
    }
    this.parseManuallySelected = true;
    this.selectedParseName = parse.name;
    await apiConfigService.setDefaultParse(parse);
    this.parses = apiConfigService.state.parseBeanList;
    await this.resolveCurrentUrl();
  }

  async setSpeed(value: number): Promise<void> {
    this.speed = value;
    this.session.setSpeed(value);
    this.playerConfig.speed = value;
    this.savePlaybackRecord();
  }

  async setScale(value: number): Promise<void> {
    this.scaleMode = value;
    this.session.setScale(value);
    this.playerConfig.scale = value;
    await settingsStore.put(HawkConfig.PLAY_SCALE, value);
    this.savePlaybackRecord();
  }

  setSkipStart(seconds: number): void {
    this.skipStartSeconds = seconds < 0 ? 0 : seconds;
    this.playerConfig.skipStartSeconds = this.skipStartSeconds;
    this.savePlaybackRecord();
  }

  setSkipEnd(seconds: number): void {
    this.skipEndSeconds = seconds < 0 ? 0 : seconds;
    this.playerConfig.skipEndSeconds = this.skipEndSeconds;
    this.savePlaybackRecord();
  }

  selectAudioTrack(track: MediaTrack): void {
    this.selectedAudioTrack = track.index;
    this.session.selectTrack(track.index);
  }

  selectSubtitleTrack(track: MediaTrack): void {
    if (this.selectedSubtitleTrack === track.index) {
      this.selectedSubtitleTrack = -1;
      this.session.deselectTrack(track.index);
      return;
    }
    this.selectedSubtitleTrack = track.index;
    this.session.selectTrack(track.index);
  }

  async resolveCurrentUrl(): Promise<void> {
    if (this.rawUrl.length === 0) {
      this.playUrl = '';
      this.statusText = this.labels().missingUrl;
      this.errorText = this.labels().cannotPlayEmpty;
      this.isPlaying = false;
      return;
    }
    const seq = this.resolveSeq + 1;
    this.resolveSeq = seq;
    this.resolving = true;
    this.buffering = true;
    this.playUrl = '';
    this.errorText = '';
    this.parseWarning = '';
    this.parseStatus = '';
    this.statusText = this.labels().resolving;
    try {
      const parseName = this.parseManuallySelected ? this.selectedParseName : '';
      const result = await playbackService.resolve(this.sourceKey, this.playFlag, this.rawUrl, parseName);
      if (seq !== this.resolveSeq) {
        return;
      }
      await this.applyResolveResult(result);
    } catch (error) {
      if (seq !== this.resolveSeq) {
        return;
      }
      this.parseWarning = this.labels().resolveFailedFallback;
      this.parseStatus = errorMessage(error as Error);
      this.errorText = this.parseStatus;
      this.statusText = this.labels().resolveFailed;
      await this.startPlayback(this.rawUrl, {});
    } finally {
      if (seq === this.resolveSeq) {
        this.resolving = false;
      }
    }
  }

  async applyResolveResult(result: PlaybackResolveResult): Promise<void> {
    this.parseStatus = result.status;
    this.parseWarning = result.warning === undefined ? '' : result.warning;
    this.statusText = result.status;
    this.errorText = '';
    if (result.sniffUrl !== undefined && result.sniffUrl.length > 0) {
      const src = apiConfigService.state.sourceBeanList[this.sourceKey];
      this.sniffClickSelector = src !== undefined ? src.clickSelector : '';
      this.sniffHeadersJson = result.sniffHeaders !== undefined ? JSON.stringify(result.sniffHeaders) : '';
      this.sniffTargetUrl = '';
      // Next tick ensures @Watch triggers even when retrying the same URL.
      setTimeout(() => {
        this.sniffTargetUrl = result.sniffUrl || '';
      }, 20);
      await this.loadDanmuAndSubtitle(result);
      return;
    }
    this.sniffTargetUrl = '';
    await this.startPlayback(result.url, result.headers === undefined ? {} : result.headers);
    await this.loadDanmuAndSubtitle(result);
  }

  async onWebSniffSuccess(sniffed: SniffResult): Promise<void> {
    this.sniffTargetUrl = '';
    this.parseStatus = `嗅探成功`;
    this.parseWarning = '';
    this.statusText = '嗅探成功，开始播放';
    const processed = await playbackService.postProcessPlayback({
      url: sniffed.url,
      parseName: 'WebView嗅探',
      status: '嗅探成功',
      headers: sniffed.headers
    });
    await this.startPlayback(processed.url, processed.headers || sniffed.headers);
  }

  onWebSniffTimeout(): void {
    this.sniffTargetUrl = '';
    this.errorText = this.localeSelect === 1 ? 'WebView sniffing timed out' : '网页嗅探超时，请切换其他解析线路';
    this.statusText = this.labels().failed;
    this.buffering = false;
  }

  async enterPiP(): Promise<void> {
    const config: PiPWindow.PiPConfiguration = {
      context: getContext(this),
      componentController: this.xComponentController,
      templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY,
      contentWidth: this.videoWidth > 0 ? this.videoWidth : 16,
      contentHeight: this.videoHeight > 0 ? this.videoHeight : 9,
      controlGroups: [PiPWindow.VideoPlayControlGroup.VIDEO_PREVIOUS_NEXT]
    };
    const ok = await mediaSessionService.startPiP(config, this.backgroundPlayType === 2);
    if (!ok) {
      promptAction.showToast({
        message: this.localeSelect === 1 ? 'PiP not supported on this device' : '当前设备或窗口暂不支持画中画'
      });
    }
  }

  async loadDanmuAndSubtitle(result: PlaybackResolveResult): Promise<void> {
    this.danmuItems = [];
    this.subtitleCues = [];
    this.danmuVisible = false;
    this.subtitleVisible = false;
    const danmuSource = result.danmu === undefined ? '' : result.danmu;
    if (danmuSource.length > 0 && this.danmuConfig.open) {
      try {
        this.danmuItems = await danmuService.load(danmuSource);
        this.danmuVisible = this.danmuItems.length > 0;
      } catch (_error) {
      }
    }
    const subtSource = result.subt === undefined ? '' : result.subt;
    if (subtSource.length > 0) {
      try {
        this.subtitleCues = await subtitleService.load(subtSource);
        this.subtitleVisible = this.subtitleCues.length > 0;
      } catch (_error) {
      }
    }
  }

  async startPlayback(url: string, parseHeaders: Record<string, string>): Promise<void> {
    if (url.length === 0) {
      return;
    }
    this.playUrl = url;
    this.skipEndArmed = true;
    const headers: Record<string, string> = {};
    for (const key of Object.keys(this.playerConfig.headers)) {
      headers[key] = this.playerConfig.headers[key];
    }
    for (const key of Object.keys(parseHeaders)) {
      headers[key] = parseHeaders[key];
    }
    this.lastHeaders = headers;
    const startMs = Math.max(this.currentTimeMs, this.skipStartSeconds * 1000);
    localServerService.setNowPlaying(this.title, this.episodeName);
    mediaSessionService.updateMetadata(this.vodId, this.title, this.episodeName, this.durationMs);
    mediaSessionService.updatePlaybackState(true, startMs, this.speed);
    await this.session.setSource(new MediaSourceRequest(url, headers, startMs));
    this.isPlaying = true;
  }

  isParseSelected(parse: ParseBean): boolean {
    if (this.selectedParseName.length > 0) {
      return parse.name === this.selectedParseName;
    }
    return parse.isDefault;
  }

  savePlaybackRecord(): void {
    if (this.sourceKey.length === 0 || this.vodId.length === 0 || (this.playUrl.length === 0 && this.rawUrl.length === 0)) {
      return;
    }
    const base = this.recordVod === null
      ? this.createMinimalVod(this.title)
      : JSON.parse(JSON.stringify(this.recordVod)) as VodInfo;
    base.id = this.vodId;
    base.playFlag = this.playFlag;
    base.playIndex = this.playIndex;
    base.playNote = this.episodeName;
    base.progress = this.currentTimeMs;
    base.duration = this.durationMs;
    base.rawUrl = this.rawUrl.length > 0 ? this.rawUrl : this.playUrl;
    base.last = this.playUrl.length > 0 ? this.playUrl : this.rawUrl;
    base.sourceKey = this.sourceKey;
    base.playerCfg = this.playerConfig.stringify();
    vodDataStore.insertVodRecord(this.sourceKey, base);
  }

  formatTime(milliseconds: number): string {
    const totalSeconds = Number.isFinite(milliseconds) && milliseconds > 0 ? Math.floor(milliseconds / 1000) : 0;
    const hour = Math.floor(totalSeconds / 3600);
    const minute = Math.floor((totalSeconds % 3600) / 60);
    const second = totalSeconds % 60;
    const mm = minute < 10 ? `0${minute}` : `${minute}`;
    const ss = second < 10 ? `0${second}` : `${second}`;
    return hour > 0 ? `${hour}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  showControls(): void {
    if (this.locked) {
      return;
    }
    this.controlsVisible = true;
    this.scheduleHideControls();
  }

  toggleControls(): void {
    if (this.locked) {
      this.controlsVisible = !this.controlsVisible;
      this.scheduleHideControls();
      return;
    }
    this.controlsVisible = !this.controlsVisible;
    if (this.controlsVisible) {
      this.scheduleHideControls();
    } else {
      this.panel = '';
    }
  }

  scheduleHideControls(): void {
    this.clearControlsTimer();
    this.controlsTimer = setTimeout(() => {
      if (this.panel.length === 0) {
        this.controlsVisible = false;
      }
    }, 5000);
  }

  clearControlsTimer(): void {
    if (this.controlsTimer !== -1) {
      clearTimeout(this.controlsTimer);
      this.controlsTimer = -1;
    }
  }

  showGestureHud(text: string): void {
    this.gestureHudText = text;
    if (this.hudTimer !== -1) {
      clearTimeout(this.hudTimer);
    }
    this.hudTimer = setTimeout(() => {
      this.gestureHudText = '';
      this.hudTimer = -1;
    }, 1200);
  }

  private applyWindowBrightness(level: number): void {
    const clamped = level < 0.05 ? 0.05 : (level > 1.0 ? 1.0 : level);
    this.brightnessLevel = clamped;
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        win.setWindowBrightness(clamped).catch(() => {});
      }).catch(() => {});
    } catch (_error) {
    }
    this.showGestureHud(`☀ ${Math.round(clamped * 100)}%`);
  }

  private applyVolume(level: number): void {
    const clamped = level < 0 ? 0 : (level > 1.0 ? 1.0 : level);
    this.volumeLevel = clamped;
    this.session.setVolume(clamped);
    this.showGestureHud(`🔊 ${Math.round(clamped * 100)}%`);
  }

  togglePanel(name: string): void {
    this.panel = this.panel === name ? '' : name;
    this.showControls();
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): PlayLabels {
    appearanceService.setLocale(this.localeSelect);
    return appearanceService.playLabels();
  }

  async loadDanmuConfig(): Promise<void> {
    this.danmuConfig = {
      open: await settingsStore.get<boolean>(HawkConfig.DANMU_OPEN, true),
      maxLine: await settingsStore.get<number>(HawkConfig.DANMU_MAXLINE, 3),
      speed: await settingsStore.get<number>(HawkConfig.DANMU_SPEED, 1.5),
      alpha: await settingsStore.get<number>(HawkConfig.DANMU_ALPHA, 0.9),
      sizeScale: await settingsStore.get<number>(HawkConfig.DANMU_SIZESCALE, 0.8),
      randomColor: await settingsStore.get<boolean>(HawkConfig.DANMU_COLOR, false)
    };
  }

  async updateDanmuConfig(next: DanmuConfig): Promise<void> {
    this.danmuConfig = next;
    await settingsStore.put(HawkConfig.DANMU_OPEN, next.open);
    await settingsStore.put(HawkConfig.DANMU_MAXLINE, next.maxLine);
    await settingsStore.put(HawkConfig.DANMU_SPEED, next.speed);
    await settingsStore.put(HawkConfig.DANMU_ALPHA, next.alpha);
    await settingsStore.put(HawkConfig.DANMU_SIZESCALE, next.sizeScale);
    await settingsStore.put(HawkConfig.DANMU_COLOR, next.randomColor);
    this.danmuVisible = next.open && this.danmuItems.length > 0;
  }

  async loadSubtitleConfig(): Promise<void> {
    this.subtitleFontSize = await settingsStore.get<number>(HawkConfig.SUBTITLE_TEXT_SIZE, 24);
    this.subtitleDelayMs = await settingsStore.get<number>(HawkConfig.SUBTITLE_TIME_DELAY, 0) * 1000;
    this.subtitleStyleIndex = await settingsStore.get<number>(HawkConfig.SUBTITLE_TEXT_STYLE, 0);
  }

  async setSubtitleSize(size: number): Promise<void> {
    const clamped = size < 12 ? 12 : (size > 56 ? 56 : size);
    this.subtitleFontSize = clamped;
    await settingsStore.put(HawkConfig.SUBTITLE_TEXT_SIZE, clamped);
  }

  async adjustSubtitleDelay(deltaSec: number): Promise<void> {
    const nextSec = Math.round((this.subtitleDelayMs / 1000 + deltaSec) * 10) / 10;
    this.subtitleDelayMs = nextSec * 1000;
    await settingsStore.put(HawkConfig.SUBTITLE_TIME_DELAY, nextSec);
  }

  async setSubtitleStyle(index: number): Promise<void> {
    this.subtitleStyleIndex = index;
    await settingsStore.put(HawkConfig.SUBTITLE_TEXT_STYLE, index);
  }

  async searchOnlineSubtitles(): Promise<void> {
    const q = this.subtitleSearchQuery.trim();
    if (q.length === 0 || this.subtitleSearching) {
      return;
    }
    this.subtitleSearching = true;
    try {
      this.subtitleSearchResults = await subtitleService.searchOnline(q);
      if (this.subtitleSearchResults.length === 0) {
        promptAction.showToast({ message: this.localeSelect === 1 ? 'No subtitles found' : '未搜索到字幕' });
      }
    } finally {
      this.subtitleSearching = false;
    }
  }

  async applyOnlineSubtitle(item: OnlineSubtitleItem): Promise<void> {
    promptAction.showToast({ message: this.localeSelect === 1 ? 'Loading subtitle...' : '正在加载字幕...' });
    try {
      const downloadUrl = await subtitleService.resolveAssrtDownloadUrl(item.url);
      if (downloadUrl.length === 0) {
        promptAction.showToast({ message: this.localeSelect === 1 ? 'No downloadable subtitle link' : '未解析到字幕下载地址' });
        return;
      }
      this.subtitleCues = await subtitleService.load(downloadUrl);
      this.subtitleVisible = this.subtitleCues.length > 0;
      promptAction.showToast({
        message: this.subtitleVisible
          ? (this.localeSelect === 1 ? `Loaded ${this.subtitleCues.length} cues` : `已加载 ${this.subtitleCues.length} 条字幕`)
          : (this.localeSelect === 1 ? 'Empty subtitle file' : '字幕为空或压缩包暂不支持')
      });
    } catch (error) {
      promptAction.showToast({ message: errorMessage(error as Error) });
    }
  }

  toggleScreenDisplay(): void {
    this.screenDisplay = !this.screenDisplay;
    settingsStore.put(HawkConfig.SCREEN_DISPLAY, this.screenDisplay);
  }

  handleKey(event: KeyEvent): void {
    if (event.type !== KeyType.Down) {
      return;
    }
    this.showControls();
    if (event.keyCode === KeyCode.KEYCODE_DPAD_LEFT) {
      this.seekBy(-10);
    } else if (event.keyCode === KeyCode.KEYCODE_DPAD_RIGHT) {
      this.seekBy(10);
    } else if (event.keyCode === KeyCode.KEYCODE_DPAD_UP) {
      this.playPreviousEpisode();
    } else if (event.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
      this.playNextEpisode();
    } else if (
      event.keyCode === KeyCode.KEYCODE_ENTER ||
      event.keyCode === KeyCode.KEYCODE_DPAD_CENTER ||
      event.keyCode === KeyCode.KEYCODE_MEDIA_PLAY_PAUSE
    ) {
      this.togglePlay();
    } else if (event.keyCode === KeyCode.KEYCODE_BACK) {
      if (this.panel.length > 0) {
        this.panel = '';
      } else {
        router.back();
      }
    }
  }

  private isSpeedSelected(value: number): boolean {
    return Math.abs(this.speed - value) < 0.001;
  }

  private isDanmuSpeedSelected(value: number): boolean {
    return Math.abs(this.danmuConfig.speed - value) < 0.05;
  }

  @Builder
  chip(label: string, active: boolean, action: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(this.theme().text)
      .padding({ left: 11, right: 11, top: 6, bottom: 6 })
      .margin({ right: 8, top: 6 })
      .backgroundColor(active ? this.theme().primary : this.theme().panelBg)
      .borderRadius(8)
      .focusable(true)
      .onClick(action)
  }

  @Builder
  settingsPanel() {
    Column() {
      if (this.panel === 'speed') {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(SpeedValues, (value: number) => {
            this.chip(`${value}X`, this.isSpeedSelected(value), () => this.setSpeed(value))
          }, (value: number) => `speed-${value}`)
        }
      } else if (this.panel === 'scale') {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(ScaleNames, (name: string, index: number) => {
            this.chip(name, this.scaleMode === index, () => this.setScale(index))
          }, (name: string) => `scale-${name}`)
        }
      } else if (this.panel === 'skip') {
        Column() {
          Row() {
            Text(`${this.labels().skipStartPrefix}${this.skipStartSeconds}s`).fontSize(13).fontColor(this.theme().text).layoutWeight(1)
            Button(`-${this.timeStepSeconds}s`).height(32).fontSize(12).onClick(() => this.setSkipStart(this.skipStartSeconds - this.timeStepSeconds))
            Button(`+${this.timeStepSeconds}s`).height(32).fontSize(12).margin({ left: 6 }).onClick(() => this.setSkipStart(this.skipStartSeconds + this.timeStepSeconds))
            Button(this.labels().setToCurrent).height(32).fontSize(12).margin({ left: 6 })
              .onClick(() => this.setSkipStart(Math.floor(this.currentTimeMs / 1000)))
          }.width('100%').alignItems(VerticalAlign.Center)
          Row() {
            Text(`${this.labels().skipEndPrefix}${this.skipEndSeconds}s`).fontSize(13).fontColor(this.theme().text).layoutWeight(1)
            Button(`-${this.timeStepSeconds}s`).height(32).fontSize(12).onClick(() => this.setSkipEnd(this.skipEndSeconds - this.timeStepSeconds))
            Button(`+${this.timeStepSeconds}s`).height(32).fontSize(12).margin({ left: 6 }).onClick(() => this.setSkipEnd(this.skipEndSeconds + this.timeStepSeconds))
            Button(this.labels().setToRemaining).height(32).fontSize(12).margin({ left: 6 })
              .onClick(() => this.setSkipEnd(Math.floor((this.durationMs - this.currentTimeMs) / 1000)))
          }.width('100%').alignItems(VerticalAlign.Center).margin({ top: 8 })
          Row({ space: 8 }) {
            Button(this.localeSelect === 1 ? 'Reset (0/0)' : '重置片头片尾')
              .height(30).fontSize(12).backgroundColor(this.theme().panelBg).fontColor(this.theme().text)
              .onClick(() => {
                this.setSkipStart(0);
                this.setSkipEnd(0);
              })
            Button(this.localeSelect === 1 ? 'Preset 110s/150s' : '预设 110s/150s')
              .height(30).fontSize(12).backgroundColor(this.theme().panelBg).fontColor(this.theme().text)
              .onClick(() => {
                this.setSkipStart(110);
                this.setSkipEnd(150);
              })
          }.width('100%').margin({ top: 8 })
        }.width('100%')
      } else if (this.panel === 'danmuSetting') {
        Column() {
          Row({ space: 8 }) {
            this.chip(this.danmuConfig.open ? '弹幕：开' : '弹幕：关', this.danmuConfig.open, () => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: !c.open, maxLine: c.maxLine, speed: c.speed, alpha: c.alpha, sizeScale: c.sizeScale, randomColor: c.randomColor });
            })
            this.chip(this.danmuConfig.randomColor ? '颜色：随机' : '颜色：默认', this.danmuConfig.randomColor, () => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: c.maxLine, speed: c.speed, alpha: c.alpha, sizeScale: c.sizeScale, randomColor: !c.randomColor });
            })
            ForEach(this.danmuSpeedOptions, (opt: DanmuSpeedOption) => {
              this.chip(opt.label, this.isDanmuSpeedSelected(opt.value), () => {
                const c = this.danmuConfig;
                this.updateDanmuConfig({ open: c.open, maxLine: c.maxLine, speed: opt.value, alpha: c.alpha, sizeScale: c.sizeScale, randomColor: c.randomColor });
              })
            }, (opt: DanmuSpeedOption) => opt.label)
          }
          Row({ space: 8 }) {
            Text(`行数 ${this.danmuConfig.maxLine}`).fontSize(12).fontColor(this.theme().mutedText)
            Button('-').height(28).fontSize(12).onClick(() => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: Math.max(1, c.maxLine - 1), speed: c.speed, alpha: c.alpha, sizeScale: c.sizeScale, randomColor: c.randomColor });
            })
            Button('+').height(28).fontSize(12).onClick(() => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: Math.min(15, c.maxLine + 1), speed: c.speed, alpha: c.alpha, sizeScale: c.sizeScale, randomColor: c.randomColor });
            })
            Text(`字号 ${Math.round(this.danmuConfig.sizeScale * 100)}%`).fontSize(12).fontColor(this.theme().mutedText).margin({ left: 8 })
            Button('-').height(28).fontSize(12).onClick(() => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: c.maxLine, speed: c.speed, alpha: c.alpha, sizeScale: Math.max(0.6, Math.round((c.sizeScale - 0.1) * 10) / 10), randomColor: c.randomColor });
            })
            Button('+').height(28).fontSize(12).onClick(() => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: c.maxLine, speed: c.speed, alpha: c.alpha, sizeScale: Math.min(2.0, Math.round((c.sizeScale + 0.1) * 10) / 10), randomColor: c.randomColor });
            })
            Text(`透明 ${Math.round(this.danmuConfig.alpha * 100)}%`).fontSize(12).fontColor(this.theme().mutedText).margin({ left: 8 })
            Button('-').height(28).fontSize(12).onClick(() => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: c.maxLine, speed: c.speed, alpha: Math.max(0.2, Math.round((c.alpha - 0.1) * 10) / 10), sizeScale: c.sizeScale, randomColor: c.randomColor });
            })
            Button('+').height(28).fontSize(12).onClick(() => {
              const c = this.danmuConfig;
              this.updateDanmuConfig({ open: c.open, maxLine: c.maxLine, speed: c.speed, alpha: Math.min(1.0, Math.round((c.alpha + 0.1) * 10) / 10), sizeScale: c.sizeScale, randomColor: c.randomColor });
            })
          }
          .width('100%')
          .margin({ top: 8 })
          .alignItems(VerticalAlign.Center)
        }.width('100%')
      } else if (this.panel === 'subtitleSetting') {
        Column() {
          Row({ space: 8 }) {
            this.chip(this.subtitleVisible ? '字幕：开' : '字幕：关', this.subtitleVisible, () => {
              this.subtitleVisible = !this.subtitleVisible;
            })
            Text(`字号 ${this.subtitleFontSize}`).fontSize(12).fontColor(this.theme().mutedText)
            Button('-2').height(28).fontSize(12).onClick(() => this.setSubtitleSize(this.subtitleFontSize - 2))
            Button('+2').height(28).fontSize(12).onClick(() => this.setSubtitleSize(this.subtitleFontSize + 2))
            Text(`延迟 ${(this.subtitleDelayMs / 1000).toFixed(1)}s`).fontSize(12).fontColor(this.theme().mutedText).margin({ left: 8 })
            Button('-0.5s').height(28).fontSize(12).onClick(() => this.adjustSubtitleDelay(-0.5))
            Button('+0.5s').height(28).fontSize(12).onClick(() => this.adjustSubtitleDelay(0.5))
          }.width('100%').alignItems(VerticalAlign.Center)

          Row({ space: 6 }) {
            ForEach(this.subtitleStyleNames, (name: string, idx: number) => {
              this.chip(name, this.subtitleStyleIndex === idx, () => this.setSubtitleStyle(idx))
            }, (name: string) => name)
          }.width('100%').margin({ top: 4 })

          Row({ space: 8 }) {
            TextInput({ text: this.subtitleSearchQuery, placeholder: '搜索在线字幕 (assrt.net)' })
              .height(34)
              .fontSize(12)
              .fontColor(this.theme().text)
              .backgroundColor(this.theme().fieldBg)
              .borderRadius(8)
              .layoutWeight(1)
              .onChange((v: string) => this.subtitleSearchQuery = v)
              .onSubmit(() => this.searchOnlineSubtitles())
            Button(this.subtitleSearching ? '...' : '搜字幕')
              .height(34)
              .fontSize(12)
              .backgroundColor(this.theme().primary)
              .fontColor('#ffffff')
              .onClick(() => this.searchOnlineSubtitles())
          }.width('100%').margin({ top: 8 })

          if (this.subtitleSearchResults.length > 0) {
            Scroll() {
              Column() {
                ForEach(this.subtitleSearchResults, (item: OnlineSubtitleItem, idx: number) => {
                  Text(item.title)
                    .fontSize(12)
                    .fontColor(this.theme().text)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .margin({ top: 4 })
                    .backgroundColor(this.theme().fieldBg)
                    .borderRadius(6)
                    .onClick(() => this.applyOnlineSubtitle(item))
                }, (item: OnlineSubtitleItem, idx: number) => `assrt-${idx}-${item.url}`)
              }
            }
            .height(92)
            .width('100%')
            .margin({ top: 6 })
          }
        }.width('100%')
      } else if (this.panel === 'track') {
        Column() {
          Text(this.labels().audioTrack).fontSize(13).fontColor(this.theme().mutedText).width('100%')
          if (this.audioTracks.length === 0) {
            Text(this.labels().noAudioTrack).fontSize(12).fontColor(this.theme().subtleText).width('100%').margin({ top: 4 })
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.audioTracks, (track: MediaTrack) => {
                this.chip(track.label, this.selectedAudioTrack === track.index, () => this.selectAudioTrack(track))
              }, (track: MediaTrack) => `audio-${track.index}`)
            }
          }
          Text(this.labels().subtitle).fontSize(13).fontColor(this.theme().mutedText).width('100%').margin({ top: 8 })
          if (this.subtitleTracks.length === 0) {
            Text(this.labels().noSubtitle).fontSize(12).fontColor(this.theme().subtleText).width('100%').margin({ top: 4 })
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.subtitleTracks, (track: MediaTrack) => {
                this.chip(track.label, this.selectedSubtitleTrack === track.index, () => this.selectSubtitleTrack(track))
              }, (track: MediaTrack) => `sub-${track.index}`)
            }
          }
        }.width('100%')
      } else if (this.panel === 'episode') {
        Scroll() {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.episodes, (episode: VodSeries, index: number) => {
              this.chip(episode.name, this.playIndex === index, () => this.openEpisode(index))
            }, (episode: VodSeries, index: number) => `ep-${index}-${episode.url}`)
          }
        }
        .constraintSize({ maxHeight: 140 })
        .width('100%')
      } else if (this.panel === 'parse') {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.parses, (parse: ParseBean) => {
            this.chip(parse.name, this.isParseSelected(parse), () => this.selectParse(parse))
          }, (parse: ParseBean) => `parse-${parse.name}`)
        }
      }
    }
    .width('100%')
    .padding({ top: 8, bottom: 4 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Video surface
      Column() {
        PlayerSurface({ session: this.session, controller: this.xComponentController })
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Black)

      // Hidden WebView Sniffer for Parse Type 0 / SuperParse
      WebSniffer({
        targetUrl: this.sniffTargetUrl,
        clickSelector: this.sniffClickSelector,
        customHeadersJson: this.sniffHeadersJson,
        debugVisible: this.debugOpen,
        onSniffSuccess: (res: SniffResult) => {
          this.onWebSniffSuccess(res);
        },
        onSniffTimeout: () => {
          this.onWebSniffTimeout();
        }
      })

      DanmuOverlay({
        session: this.session,
        items: this.danmuItems,
        config: this.danmuConfig,
        visible: this.danmuVisible
      })

      SubtitleOverlay({
        session: this.session,
        cues: this.subtitleCues,
        visible: this.subtitleVisible,
        fontSize: this.subtitleFontSize,
        delayMs: this.subtitleDelayMs,
        styleIndex: this.subtitleStyleIndex
      })

      // Always-on top-right HUD (Android `mTopRoot2` controlled by SCREEN_DISPLAY)
      if (this.screenDisplay && !this.controlsVisible && !this.locked) {
        Row({ space: 10 }) {
          if (this.videoWidth > 0 && this.videoHeight > 0) {
            Text(`${this.videoWidth}×${this.videoHeight}`)
              .fontSize(11)
              .fontColor('#d1d5db')
          }
          if (this.durationMs > 0) {
            Text(`${this.formatTime(this.currentTimeMs)}/${this.formatTime(this.durationMs)}`)
              .fontSize(11)
              .fontColor('#d1d5db')
          }
          Text(this.clockText)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#ffffff')
        }
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .backgroundColor('#66000000')
        .borderRadius(8)
        .position({ x: '70%', y: 12 })
        .hitTestBehavior(HitTestMode.None)
      }

      // Buffering / Gesture / 3x Boost Center HUD
      if (this.buffering || this.gestureHudText.length > 0 || this.boostActive) {
        Column() {
          if (this.buffering && this.gestureHudText.length === 0 && !this.boostActive) {
            LoadingProgress().width(36).height(36).color(this.theme().primary)
          }
          if (this.boostActive) {
            Text('3.0X >>')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#ffffff')
              .padding({ left: 14, right: 14, top: 6, bottom: 6 })
              .backgroundColor('#99000000')
              .borderRadius(10)
          } else if (this.gestureHudText.length > 0) {
            Text(this.gestureHudText)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#ffffff')
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .backgroundColor('#aa000000')
              .borderRadius(10)
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }

      if (this.playUrl.length === 0) {
        Column() {
          Text(this.resolving ? this.labels().resolvingUrl : this.labels().noUrl)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
          Text(this.errorText.length > 0 ? this.errorText : this.rawUrl)
            .fontSize(14)
            .fontColor('#fca5a5')
            .margin({ top: 10 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }

      // Left-center Lock button (`tv_lock` in Android `player_vod_control_view.xml`)
      if (this.controlsVisible) {
        Row() {
          Image(this.locked ? $r('app.media.icon_lock') : $r('app.media.icon_unlock'))
            .width(22)
            .height(22)
            .fillColor('#FFFFFF')
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.locked ? this.theme().primary70 : '#70000000')
        .borderRadius(20)
        .border(this.locked ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
        .position({ x: 22, y: '44%' })
        .onClick(() => {
          this.locked = !this.locked;
          if (this.locked) {
            this.panel = '';
            this.controlsVisible = false;
          } else {
            this.showControls();
          }
        })
      }

      // Right-center circular Back button (`tvBackButton` in Android `player_vod_control_view.xml`)
      if (this.controlsVisible && !this.locked) {
        Row() {
          Image($r('app.media.v_back'))
            .width(22)
            .height(22)
            .fillColor('#FFFFFF')
        }
        .width(42)
        .height(42)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor('#70000000')
        .borderRadius(21)
        .alignSelf(ItemAlign.End)
        .position({ x: '91%', y: '44%' })
        .onClick(() => router.back())
      }

      // Top & Bottom Gradient Controls Overlay (`player_vod_control_view.xml`)
      if (this.controlsVisible && !this.locked) {
        // --- Top Gradient Bar (`top_container`) ---
        Column({ space: 4 }) {
          Row({ space: 10 }) {
            Row()
              .width(4)
              .height(20)
              .backgroundColor(this.theme().primary)
              .borderRadius(2)

            Text(`${this.title}${this.episodeName.length > 0 ? `  ${this.episodeName}` : ''}`)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            if (this.buffering) {
              LoadingProgress().width(20).height(20).color(this.theme().primary)
            }
            Text(this.statusText)
              .fontSize(12)
              .fontColor(this.errorText.length > 0 ? '#fca5a5' : '#CCFFFFFF')
              .maxLines(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row({ space: 10 }) {
            if (this.videoWidth > 0) {
              Text(`${this.videoWidth}×${this.videoHeight}`)
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor('#E6FFFFFF')
            }
            if (this.playFlag.length > 0) {
              Text(this.playFlag).fontSize(12).fontColor('#CCFFFFFF')
            }
            if (this.parseStatus.length > 0 || this.parseWarning.length > 0) {
              Text(this.parseWarning.length > 0 ? `${this.parseStatus}（${this.parseWarning}）` : this.parseStatus)
                .fontSize(11)
                .fontColor(this.parseWarning.length > 0 ? '#fbbf24' : '#B3FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
          }
          .width('100%')
          .padding({ left: 14 })
        }
        .width('100%')
        .padding({ left: 26, right: 26, top: 14, bottom: 20 })
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['#CC000000', 0.0], ['#00000000', 1.0]]
        })
        .position({ x: 0, y: 0 })

        // --- Bottom Gradient Bar (`bottom_container`) ---
        Column() {
          // Android signature large bottom-right clock + estimated finish time
          if (this.panel.length === 0) {
            Column({ space: 2 }) {
              Text(this.clockText)
                .fontSize(28)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
              if (this.estimatedFinishText().length > 0) {
                Text(this.estimatedFinishText())
                  .fontSize(12)
                  .fontColor('#CCFFFFFF')
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.End)
            .margin({ bottom: 4 })
          }

          if (this.panel.length > 0) {
            this.settingsPanel()
          }

          Row() {
            Text(this.formatTime(this.currentTimeMs))
              .fontSize(13)
              .fontColor('#FFFFFF')
            Slider({
              value: this.currentTimeMs,
              min: 0,
              max: this.durationMs > 0 ? this.durationMs : 1,
              step: 1000
            })
              .layoutWeight(1)
              .margin({ left: 10, right: 10 })
              .selectedColor(this.theme().primary)
              .trackColor('#55FFFFFF')
              .blockColor(Color.White)
              .onChange((value: number, mode: SliderChangeMode) => {
                this.currentTimeMs = value;
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.seekTo(value);
                }
              })
            Text(this.formatTime(this.durationMs))
              .fontSize(13)
              .fontColor('#FFFFFF')
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 4 })

          Scroll() {
            Row({ space: 8 }) {
              Button(this.isPlaying ? this.labels().pause : this.labels().play)
                .height(32).fontSize(12)
                .backgroundColor(this.theme().primary).fontColor('#ffffff')
                .enabled(this.playUrl.length > 0 && !this.resolving)
                .onClick(() => this.togglePlay())
              Button(this.localeSelect === 1 ? 'Replay' : '重播')
                .height(32).fontSize(12)
                .backgroundColor('#803D3D3D').fontColor('#ffffff')
                .onClick(() => this.replayFromStart())
              Button(this.labels().prevEpisode)
                .height(32).fontSize(12)
                .backgroundColor('#803D3D3D').fontColor('#ffffff')
                .enabled(this.playIndex > 0 && this.episodes.length > 0 && !this.resolving)
                .onClick(() => this.playPreviousEpisode())
              Button(this.labels().nextEpisode)
                .height(32).fontSize(12)
                .backgroundColor('#803D3D3D').fontColor('#ffffff')
                .enabled(this.playIndex + 1 < this.episodes.length && !this.resolving)
                .onClick(() => this.playNextEpisode())
              Button(`${this.labels().selectEpisodePrefix}${this.episodes.length}`)
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'episode' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .enabled(this.episodes.length > 0)
                .onClick(() => this.togglePanel('episode'))
              Button(`${this.speed}X`)
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'speed' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.togglePanel('speed'))
              Button(ScaleNames[this.scaleMode])
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'scale' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.togglePanel('scale'))
              Button(this.labels().trackSubtitle)
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'track' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.togglePanel('track'))
              Button(this.localeSelect === 1 ? 'Subtitles' : '字幕')
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'subtitleSetting' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.togglePanel('subtitleSetting'))
              Button(this.localeSelect === 1 ? 'Danmu' : '弹幕')
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'danmuSetting' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.togglePanel('danmuSetting'))
              Button(this.labels().skipIntroOutro)
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'skip' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.togglePanel('skip'))
              Button(this.labels().parse)
                .height(32).fontSize(12)
                .backgroundColor(this.panel === 'parse' ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .enabled(this.parses.length > 0)
                .onClick(() => this.togglePanel('parse'))
              Button(this.localeSelect === 1 ? 'PiP' : '画中画')
                .height(32).fontSize(12)
                .backgroundColor('#803D3D3D').fontColor('#ffffff')
                .onClick(() => this.enterPiP())
              Button(this.labels().screenDisplay)
                .height(32).fontSize(12)
                .backgroundColor(this.screenDisplay ? this.theme().primary70 : '#803D3D3D')
                .fontColor('#ffffff')
                .onClick(() => this.toggleScreenDisplay())
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding({ left: 26, right: 26, top: 22, bottom: 14 })
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['#00000000', 0.0], ['#DD000000', 1.0]]
        })
      }
    }
    .width('100%')
    .height('100%')
    .focusable(true)
    .defaultFocus(true)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w = Number(newVal.width);
      const h = Number(newVal.height);
      if (w > 0) {
        this.viewWidth = w;
      }
      if (h > 0) {
        this.viewHeight = h;
      }
    })
    .onKeyEvent((event: KeyEvent) => this.handleKey(event))
    .gesture(
      GestureGroup(GestureMode.Exclusive,
        // Double tap: left -10s, center play/pause, right +10s
        TapGesture({ count: 2 })
          .onAction((event: GestureEvent) => {
            if (this.locked) {
              return;
            }
            const x = event.fingerList.length > 0 ? event.fingerList[0].localX : this.viewWidth / 2;
            if (x < this.viewWidth / 3) {
              this.seekBy(-10);
            } else if (x > (this.viewWidth * 2) / 3) {
              this.seekBy(10);
            } else {
              this.togglePlay();
              this.showGestureHud(this.isPlaying ? '⏸' : '▶');
            }
          }),
        // Single tap: toggle controls
        TapGesture({ count: 1 })
          .onAction(() => {
            this.toggleControls();
          }),
        // Long press: temporary 3.0x fast-forward while held
        LongPressGesture({ repeat: false, duration: 450 })
          .onAction(() => {
            if (this.locked || !this.isPlaying) {
              return;
            }
            this.longPressSavedSpeed = this.speed;
            this.boostActive = true;
            this.session.setSpeed(3.0);
          })
          .onActionEnd(() => {
            if (this.boostActive) {
              this.boostActive = false;
              this.session.setSpeed(this.longPressSavedSpeed);
            }
          })
          .onActionCancel(() => {
            if (this.boostActive) {
              this.boostActive = false;
              this.session.setSpeed(this.longPressSavedSpeed);
            }
          }),
        // Pan gesture: horizontal = seek, left vertical = brightness, right vertical = volume
        PanGesture({ distance: 12 })
          .onActionStart((event: GestureEvent) => {
            if (this.locked) {
              return;
            }
            this.panMode = '';
            this.panStartX = event.fingerList.length > 0 ? event.fingerList[0].localX : this.viewWidth / 2;
            this.panStartY = event.fingerList.length > 0 ? event.fingerList[0].localY : this.viewHeight / 2;
            this.panStartPosMs = this.currentTimeMs;
            this.panStartBrightness = this.brightnessLevel;
            this.panStartVolume = this.volumeLevel;
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.locked) {
              return;
            }
            const dx = event.offsetX;
            const dy = event.offsetY;
            if (this.panMode.length === 0) {
              if (Math.abs(dx) > Math.abs(dy)) {
                this.panMode = 'seek';
              } else {
                this.panMode = this.panStartX < this.viewWidth / 2 ? 'brightness' : 'volume';
              }
            }
            if (this.panMode === 'seek' && this.durationMs > 0) {
              const deltaMs = Math.round((dx / Math.max(200, this.viewWidth)) * 120000);
              const nextMs = Math.max(0, Math.min(this.durationMs, this.panStartPosMs + deltaMs));
              this.currentTimeMs = nextMs;
              const deltaSec = Math.round((nextMs - this.panStartPosMs) / 1000);
              this.showGestureHud(`${deltaSec >= 0 ? '+' : ''}${deltaSec}s  ${this.formatTime(nextMs)} / ${this.formatTime(this.durationMs)}`);
            } else if (this.panMode === 'brightness') {
              const delta = -dy / Math.max(160, this.viewHeight);
              this.applyWindowBrightness(this.panStartBrightness + delta);
            } else if (this.panMode === 'volume') {
              const delta = -dy / Math.max(160, this.viewHeight);
              this.applyVolume(this.panStartVolume + delta);
            }
          })
          .onActionEnd(() => {
            if (this.panMode === 'seek' && !this.locked) {
              this.seekTo(this.currentTimeMs);
            }
            this.panMode = '';
          })
      )
    )
  }
}
