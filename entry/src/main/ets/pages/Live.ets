import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { HawkConfig } from '../constants/HawkConfig';
import { LiveTimeoutOptions, LiveTimeoutSeconds } from '../constants/AppDefaults';
import { LiveChannelGroup, LiveChannelItem } from '../models/TvBoxModels';
import { apiConfigService } from '../services/ApiConfigService';
import { epgAliasService } from '../services/EpgAliasService';
import { EpgDateOption, EpgProgram, epgService } from '../services/EpgService';
import { liveHeaderService, LiveHeaderMatch } from '../services/LiveHeaderService';
import { PlayerSurface } from '../components/player/PlayerSurface';
import { MediaSourceRequest, ScaleNames } from '../domain/playback/PlaybackModels';
import { PlaybackSession } from '../domain/playback/PlaybackSession';
import { appearanceService, LiveLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';
import { errorMessage } from '../utils/ErrorUtil';

class ChannelPosition {
  groupIndex: number;
  channelIndex: number;

  constructor(groupIndex: number, channelIndex: number) {
    this.groupIndex = groupIndex;
    this.channelIndex = channelIndex;
  }
}

@Entry
@Component
struct Live {
  private session: PlaybackSession = new PlaybackSession();
  private liveHeaders: Record<string, string> = {};
  private channelNumberJumpTimer: number = -1;
  private clockTimer: number = -1;
  private infoBarTimer: number = -1;
  private connectTimeoutTimer: number = -1;
  private failedSourcesForChannel: number = 0;
  private lastBackPressMs: number = 0;
  private viewWidth: number = 800;

  @State groups: LiveChannelGroup[] = [];
  @State selectedGroupIndex: number = 0;
  @State selectedChannelIndex: number = 0;
  @State selectedSourceIndex: number = 0;
  @State playUrl: string = '';
  @State statusText: string = '';
  @State errorText: string = '';
  @State groupName: string = '';
  @State channelName: string = '';
  @State sourceName: string = '';
  @State isPlaying: boolean = true;
  @State loading: boolean = false;
  @State videoWidth: number = 0;
  @State videoHeight: number = 0;
  @State currentTimeMs: number = 0;
  @State durationMs: number = 0;

  // Overlay drawer states (Android: fullscreen video + auto-hiding left channel drawer / bottom info / right settings drawer)
  @State showChannelDrawer: boolean = false;
  @State showSettingsDrawer: boolean = false;
  @State showInfoBar: boolean = true;
  @State settingsTab: number = 0; // 0=Sources, 1=Scale, 2=Timeout, 3=Prefs, 4=LiveHistory

  @State liveUrl: string = '';
  @State liveHistory: string[] = [];
  @State epgUrl: string = '';
  @State epgDateOffset: number = 0;
  @State epgDateText: string = '';
  @State epgDateOptions: EpgDateOption[] = [];
  @State epgPrograms: EpgProgram[] = [];
  @State epgStatus: string = '';
  @State epgLoading: boolean = false;
  @State unlockedGroupNames: string[] = [];
  @State showPasswordPanel: boolean = false;
  @State pendingGroupIndex: number = -1;
  @State groupPasswordInput: string = '';
  @State groupPasswordError: string = '';
  @State liveChannelReverse: boolean = false;
  @State liveCrossGroup: boolean = false;
  @State liveConnectTimeout: number = 1;
  @State scaleMode: number = 0;
  @State channelNumberInput: string = '';
  @State currentLogoUrl: string = '';
  @State timeShiftProgramIndex: number = -1;
  @State timeShiftDateText: string = '';
  @State timeShiftLabel: string = '';
  @State liveHeaderNotice: string = '';
  @State liveSkipPassword: boolean = false;
  @State liveShowTime: boolean = false;
  @State liveShowNetSpeed: boolean = false;
  @State clockText: string = '';
  @State themeSelect: number = 0;
  @State localeSelect: number = 0;

  aboutToAppear(): void {
    this.bindSession();
    this.initPage();
  }

  aboutToDisappear(): void {
    this.session.release();
    this.clearClock();
    this.clearChannelNumberTimer();
    this.clearInfoBarTimer();
    this.clearConnectTimeout();
  }

  onBackPress(): boolean {
    if (this.showPasswordPanel) {
      this.cancelGroupPassword();
      return true;
    }
    if (this.showChannelDrawer) {
      this.showChannelDrawer = false;
      return true;
    }
    if (this.showSettingsDrawer) {
      this.showSettingsDrawer = false;
      return true;
    }
    const now = Date.now();
    if (now - this.lastBackPressMs > 2000) {
      this.lastBackPressMs = now;
      promptAction.showToast({
        message: this.localeSelect === 1 ? 'Press back again to exit Live' : '再按一次退出直播'
      });
      return true;
    }
    return false;
  }

  bindSession(): void {
    this.session.onStateChange = (state: string) => {
      if (state === 'playing') {
        this.isPlaying = true;
        this.errorText = '';
        this.failedSourcesForChannel = 0;
        this.clearConnectTimeout();
        this.statusText = this.currentPlayStatus();
      } else if (state === 'paused') {
        this.isPlaying = false;
      }
    };
    this.session.onVideoSizeChange = (width: number, height: number) => {
      this.videoWidth = width;
      this.videoHeight = height;
    };
    this.session.onTimeUpdate = (posMs: number) => {
      this.currentTimeMs = posMs;
    };
    this.session.onDurationUpdate = (durMs: number) => {
      this.durationMs = durMs;
    };
    this.session.onError = (message: string) => {
      this.clearConnectTimeout();
      this.errorText = `${this.labels().failedPrefix}${message}`;
      this.statusText = this.labels().playFailed;
      this.isPlaying = false;
      this.handleSourceFailure();
    };
  }

  /** Android `mConnectTimeoutChangeSourceRun`: tries next source, then advances channel when exhausted. */
  private handleSourceFailure(): void {
    const channel = this.getCurrentChannel();
    if (channel === undefined) {
      return;
    }
    this.failedSourcesForChannel++;
    if (channel.sourceUrls.length > 1 && this.failedSourcesForChannel < channel.sourceUrls.length) {
      promptAction.showToast({
        message: this.localeSelect === 1 ? 'Switching to next stream source...' : '当前线路失败，自动切换下一线路...'
      });
      this.switchSource(1);
    } else if (this.canSwitchChannel() && this.failedSourcesForChannel <= channel.sourceUrls.length) {
      this.failedSourcesForChannel = 0;
      promptAction.showToast({
        message: this.localeSelect === 1 ? 'All sources failed, switching channel...' : '所有线路不可用，自动切换下一频道...'
      });
      this.switchChannel(1);
    }
  }

  private startConnectTimeout(): void {
    this.clearConnectTimeout();
    const sec = this.liveConnectTimeout >= 0 && this.liveConnectTimeout < LiveTimeoutSeconds.length
      ? LiveTimeoutSeconds[this.liveConnectTimeout]
      : 10;
    if (sec <= 0) {
      return;
    }
    this.connectTimeoutTimer = setTimeout(() => {
      this.connectTimeoutTimer = -1;
      if (!this.session.isPlaying && this.playUrl.length > 0) {
        this.handleSourceFailure();
      }
    }, sec * 1000);
  }

  private clearConnectTimeout(): void {
    if (this.connectTimeoutTimer !== -1) {
      clearTimeout(this.connectTimeoutTimer);
      this.connectTimeoutTimer = -1;
    }
  }

  private flashInfoBar(): void {
    this.showInfoBar = true;
    this.clearInfoBarTimer();
    this.infoBarTimer = setTimeout(() => {
      this.showInfoBar = false;
      this.infoBarTimer = -1;
    }, 5000);
  }

  private clearInfoBarTimer(): void {
    if (this.infoBarTimer !== -1) {
      clearTimeout(this.infoBarTimer);
      this.infoBarTimer = -1;
    }
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.localeSelect = await settingsStore.get<number>(HawkConfig.HOME_LOCALE, 0);
    this.epgDateOptions = epgService.getDateOptions(this.localeSelect === 1);
    this.statusText = this.labels().initializing;
    this.epgStatus = this.labels().epgNotLoaded;
    await epgAliasService.init(getContext(this).resourceManager);
    this.liveChannelReverse = await settingsStore.get<boolean>(HawkConfig.LIVE_CHANNEL_REVERSE, false);
    this.liveCrossGroup = await settingsStore.get<boolean>(HawkConfig.LIVE_CROSS_GROUP, false);
    this.liveSkipPassword = await settingsStore.get<boolean>(HawkConfig.LIVE_SKIP_PASSWORD, false);
    this.liveShowTime = await settingsStore.get<boolean>(HawkConfig.LIVE_SHOW_TIME, false);
    this.liveShowNetSpeed = await settingsStore.get<boolean>(HawkConfig.LIVE_SHOW_NET_SPEED, false);
    this.liveConnectTimeout = await settingsStore.get<number>(HawkConfig.LIVE_CONNECT_TIMEOUT, 1);
    this.scaleMode = await settingsStore.get<number>(HawkConfig.PLAY_SCALE, 0);
    this.session.setScale(this.scaleMode);
    const rawLiveHistory = await settingsStore.get<string>(HawkConfig.LIVE_HISTORY, '');
    this.liveHistory = rawLiveHistory.length > 0 ? rawLiveHistory.split('\n').filter((s: string) => s.trim().length > 0) : [];
    this.startClock();
    await this.ensureConfigLoaded();

    this.liveUrl = apiConfigService.state.liveSourceUrl;
    this.epgUrl = apiConfigService.state.liveEpgUrl;
    if (this.liveUrl.length === 0) {
      this.liveUrl = await settingsStore.get<string>(HawkConfig.LIVE_URL, '');
    } else if ((await settingsStore.get<string>(HawkConfig.LIVE_URL, '')).length === 0) {
      await settingsStore.put(HawkConfig.LIVE_URL, this.liveUrl);
    }
    if (this.epgUrl.length === 0) {
      this.epgUrl = await settingsStore.get<string>(HawkConfig.EPG_URL, '');
    } else if ((await settingsStore.get<string>(HawkConfig.EPG_URL, '')).length === 0) {
      await settingsStore.put(HawkConfig.EPG_URL, this.epgUrl);
    }
    if (this.epgUrl.length === 0) {
      this.epgUrl = epgService.defaultEpgUrl;
    }

    this.groups = apiConfigService.state.liveChannelGroupList;
    if (this.groups.length === 0 && this.liveUrl.length > 0) {
      await this.loadSubscription(this.liveUrl);
    }
    this.restoreSelection();
    await this.openSelectedChannel(false);
    this.flashInfoBar();
  }

  async ensureConfigLoaded(): Promise<void> {
    if (Object.keys(apiConfigService.state.sourceBeanList).length === 0 &&
      apiConfigService.state.liveChannelGroupList.length === 0) {
      try {
        await apiConfigService.loadConfigFromSettings(true);
      } catch (error) {
        this.errorText = `${this.labels().configLoadFailedPrefix}${errorMessage(error as Error)}`;
      }
    }
  }

  async loadSubscription(url: string): Promise<void> {
    this.loading = true;
    this.statusText = this.labels().loadingSubscription;
    try {
      this.groups = await apiConfigService.loadLiveSubscription(url);
      this.statusText = `${this.labels().loadedGroupsPrefix}${this.groups.length}`;
    } catch (error) {
      this.errorText = `${this.labels().subscriptionFailedPrefix}${errorMessage(error as Error)}`;
      this.statusText = this.labels().subscriptionLoadFailed;
    } finally {
      this.loading = false;
    }
  }

  async switchLiveSubscriptionUrl(url: string): Promise<void> {
    this.liveUrl = url;
    await settingsStore.put(HawkConfig.LIVE_URL, url);
    this.showSettingsDrawer = false;
    await this.loadSubscription(url);
    this.selectedGroupIndex = 0;
    this.selectedChannelIndex = 0;
    this.selectedSourceIndex = 0;
    await this.openSelectedChannel(true);
  }

  restoreSelection(): void {
    if (this.groups.length === 0) {
      return;
    }
    const savedGroup = settingsStore.getSync<string>(HawkConfig.LIVE_CHANNEL_GROUP, '');
    const savedChannel = settingsStore.getSync<string>(HawkConfig.LIVE_CHANNEL, '');
    let groupIndex = savedGroup.length > 0
      ? this.groups.findIndex((group: LiveChannelGroup) => group.groupName === savedGroup)
      : 0;
    if (groupIndex < 0) {
      groupIndex = 0;
    }
    this.selectedGroupIndex = groupIndex;
    const channels = this.getChannels(groupIndex);
    let channelIndex = savedChannel.length > 0
      ? channels.findIndex((channel: LiveChannelItem) => channel.channelName === savedChannel)
      : 0;
    if (channelIndex < 0) {
      channelIndex = 0;
    }
    this.selectedChannelIndex = channelIndex;
    this.selectedSourceIndex = 0;
  }

  getChannels(groupIndex: number): LiveChannelItem[] {
    if (groupIndex < 0 || groupIndex >= this.groups.length) {
      return [];
    }
    return this.groups[groupIndex].liveChannels;
  }

  getCurrentChannel(): LiveChannelItem | undefined {
    const channels = this.getChannels(this.selectedGroupIndex);
    if (this.selectedChannelIndex < 0 || this.selectedChannelIndex >= channels.length) {
      return undefined;
    }
    return channels[this.selectedChannelIndex];
  }

  async selectGroup(index: number): Promise<void> {
    if (index < 0 || index >= this.groups.length) {
      return;
    }
    const group = this.groups[index];
    if (!this.isGroupUnlocked(group)) {
      this.pendingGroupIndex = index;
      this.groupPasswordInput = '';
      this.groupPasswordError = '';
      this.showPasswordPanel = true;
      return;
    }
    this.selectedGroupIndex = index;
    this.selectedChannelIndex = 0;
    this.selectedSourceIndex = 0;
  }

  isGroupUnlocked(group: LiveChannelGroup): boolean {
    if (group.groupPassword === undefined || group.groupPassword.length === 0) {
      return true;
    }
    if (this.liveSkipPassword) {
      return true;
    }
    return this.unlockedGroupNames.includes(group.groupName);
  }

  startClock(): void {
    if (this.clockTimer !== -1) {
      return;
    }
    this.updateClock();
    this.clockTimer = setInterval(() => this.updateClock(), 1000);
  }

  updateClock(): void {
    const now = new Date();
    const hh = now.getHours() < 10 ? `0${now.getHours()}` : `${now.getHours()}`;
    const mm = now.getMinutes() < 10 ? `0${now.getMinutes()}` : `${now.getMinutes()}`;
    const ss = now.getSeconds() < 10 ? `0${now.getSeconds()}` : `${now.getSeconds()}`;
    this.clockText = `${hh}:${mm}:${ss}`;
  }

  clearClock(): void {
    if (this.clockTimer !== -1) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
  }

  async submitGroupPassword(): Promise<void> {
    if (this.pendingGroupIndex < 0 || this.pendingGroupIndex >= this.groups.length) {
      this.showPasswordPanel = false;
      return;
    }
    const group = this.groups[this.pendingGroupIndex];
    if (group.groupPassword === undefined || this.groupPasswordInput === group.groupPassword) {
      this.unlockedGroupNames = this.unlockedGroupNames.concat([group.groupName]);
      this.showPasswordPanel = false;
      this.selectedGroupIndex = this.pendingGroupIndex;
      this.selectedChannelIndex = 0;
      this.selectedSourceIndex = 0;
      return;
    }
    this.groupPasswordError = this.labels().passwordError;
  }

  cancelGroupPassword(): void {
    this.showPasswordPanel = false;
    this.pendingGroupIndex = -1;
    this.groupPasswordInput = '';
    this.groupPasswordError = '';
  }

  async selectChannel(index: number): Promise<void> {
    const channels = this.getChannels(this.selectedGroupIndex);
    if (index < 0 || index >= channels.length) {
      return;
    }
    this.selectedChannelIndex = index;
    this.selectedSourceIndex = 0;
    this.failedSourcesForChannel = 0;
    this.showChannelDrawer = false;
    await this.openSelectedChannel(true);
  }

  async selectSource(index: number): Promise<void> {
    const channel = this.getCurrentChannel();
    if (channel === undefined || index < 0 || index >= channel.sourceUrls.length) {
      return;
    }
    this.selectedSourceIndex = index;
    this.showSettingsDrawer = false;
    await this.openSelectedChannel(true);
  }

  async openSelectedChannel(saveSelection: boolean): Promise<void> {
    if (this.groups.length === 0) {
      this.statusText = this.errorText.length > 0 ? this.labels().liveUnavailable : this.labels().noChannels;
      this.playUrl = '';
      return;
    }
    const group = this.groups[this.selectedGroupIndex];
    const channel = this.getCurrentChannel();
    if (channel === undefined || channel.sourceUrls.length === 0) {
      this.statusText = this.labels().noPlayableChannel;
      this.playUrl = '';
      return;
    }
    if (this.selectedSourceIndex >= channel.sourceUrls.length) {
      this.selectedSourceIndex = 0;
    }
    this.groupName = group.groupName;
    this.channelName = channel.channelName;
    this.sourceName = this.getSourceLabel(channel, this.selectedSourceIndex);
    const epgInfo = epgAliasService.getEpgInfo(channel.channelName);
    this.currentLogoUrl = epgInfo === undefined ? '' : epgInfo.logo;
    const sourceUrl = channel.sourceUrls[this.selectedSourceIndex];
    channel.includeBack = this.isTimeShiftSource(sourceUrl);
    this.updateLiveHeaderNotice(sourceUrl);
    this.timeShiftProgramIndex = -1;
    this.timeShiftDateText = '';
    this.timeShiftLabel = '';
    this.videoWidth = 0;
    this.videoHeight = 0;
    this.durationMs = 0;
    this.currentTimeMs = 0;
    this.errorText = '';
    this.statusText = this.currentPlayStatus();
    this.flashInfoBar();
    await this.startLivePlayback(sourceUrl);
    if (saveSelection) {
      await settingsStore.put(HawkConfig.LIVE_CHANNEL_GROUP, this.groupName);
      await settingsStore.put(HawkConfig.LIVE_CHANNEL, this.channelName);
    }
    await this.loadCurrentEpg(0);
  }

  async loadCurrentEpg(dateOffset: number = this.epgDateOffset): Promise<void> {
    const channel = this.getCurrentChannel();
    if (channel === undefined) {
      this.epgPrograms = [];
      this.epgStatus = this.labels().epgNoChannel;
      return;
    }
    this.epgDateOffset = dateOffset;
    this.epgLoading = true;
    this.epgStatus = this.labels().epgLoading;
    try {
      const result = await epgService.loadPrograms(this.epgUrl, this.epgChannelName(channel), dateOffset);
      this.epgDateText = result.dateText;
      this.epgPrograms = result.programs;
      this.epgStatus = result.programs.length > 0
        ? `${this.labels().epgLoadedPrefix}${result.dateText}${this.labels().epgLoadedMiddle}${result.programs.length}`
        : `${this.labels().epgLoadedPrefix}${result.dateText}${this.labels().epgEmpty}`;
    } catch (error) {
      this.epgPrograms = [];
      this.epgStatus = `${this.labels().epgLoadFailedPrefix}${errorMessage(error as Error)}`;
    } finally {
      this.epgLoading = false;
    }
  }

  currentAndNextEpgSummary(): string {
    const idx = this.epgPrograms.findIndex((p: EpgProgram) => p.isCurrent);
    if (idx < 0) {
      return '';
    }
    const cur = this.epgPrograms[idx];
    const next = idx + 1 < this.epgPrograms.length ? this.epgPrograms[idx + 1] : undefined;
    return next !== undefined
      ? `正在播放: ${cur.start} ${cur.title}  |  即将播放: ${next.start} ${next.title}`
      : `正在播放: ${cur.start} ${cur.title}`;
  }

  epgChannelName(channel: LiveChannelItem): string {
    if (channel.epgNames.length > 0 && channel.epgNames[0].length > 0) {
      return channel.epgNames[0];
    }
    const epgInfo = epgAliasService.getEpgInfo(channel.channelName);
    if (epgInfo !== undefined && epgInfo.epgId.length > 0) {
      return epgInfo.epgId;
    }
    return channel.channelName;
  }

  isTimeShiftSource(url: string): boolean {
    return url.includes('PLTV/8888');
  }

  updateLiveHeaderNotice(url: string): void {
    const match: LiveHeaderMatch = liveHeaderService.match(apiConfigService.state.livePlayHeaders, url);
    this.liveHeaders = match.headers;
    const keys = Object.keys(match.headers);
    this.liveHeaderNotice = match.matched
      ? `${this.labels().headerMatchedPrefix}${keys.join(', ')}`
      : `${this.labels().headerDefaultPrefix}${match.headers['User-Agent']}`;
  }

  async startLivePlayback(url: string): Promise<void> {
    this.playUrl = url;
    if (url.length === 0) {
      return;
    }
    this.startConnectTimeout();
    await this.session.setSource(new MediaSourceRequest(url, this.liveHeaders, 0));
    this.isPlaying = true;
  }

  async playEpgProgram(program: EpgProgram): Promise<void> {
    const channel = this.getCurrentChannel();
    if (channel === undefined || channel.sourceUrls.length === 0) {
      return;
    }
    if (!channel.includeBack) {
      promptAction.showToast({ message: this.labels().noTimeShift });
      return;
    }
    if (program.isFuture) {
      promptAction.showToast({ message: this.labels().futureProgram });
      return;
    }
    if (program.playSeekStart.length === 0 || program.playSeekEnd.length === 0) {
      promptAction.showToast({ message: this.labels().epgFormatUnsupported });
      return;
    }
    const sourceUrl = channel.sourceUrls[this.selectedSourceIndex];
    this.showChannelDrawer = false;
    if (program.isCurrent) {
      this.timeShiftProgramIndex = -1;
      this.timeShiftDateText = '';
      this.timeShiftLabel = '';
      this.statusText = `${this.labels().backToLivePrefix}${program.title}`;
      await this.startLivePlayback(sourceUrl);
    } else {
      this.timeShiftProgramIndex = program.index;
      this.timeShiftDateText = this.epgDateText;
      this.timeShiftLabel = `${this.labels().timeShiftPrefix}${program.title}`;
      this.statusText = this.currentPlayStatus();
      await this.startLivePlayback(`${sourceUrl}?playseek=${program.playSeekStart}-${program.playSeekEnd}`);
    }
    this.flashInfoBar();
  }

  async switchChannel(offset: number): Promise<void> {
    const next = this.resolveNextChannel(offset);
    if (next === undefined) {
      return;
    }
    this.selectedGroupIndex = next.groupIndex;
    this.selectedChannelIndex = next.channelIndex;
    this.selectedSourceIndex = 0;
    this.failedSourcesForChannel = 0;
    await this.openSelectedChannel(true);
  }

  resolveNextChannel(offset: number): ChannelPosition | undefined {
    const direction = offset >= 0 ? 1 : -1;
    const channels = this.getChannels(this.selectedGroupIndex);
    if (channels.length === 0) {
      return undefined;
    }
    const channelIndex = this.selectedChannelIndex + direction;
    if (channelIndex >= 0 && channelIndex < channels.length) {
      return new ChannelPosition(this.selectedGroupIndex, channelIndex);
    }
    if (!this.liveCrossGroup) {
      return new ChannelPosition(this.selectedGroupIndex, direction > 0 ? 0 : channels.length - 1);
    }
    const groupIndex = this.findNextOpenGroup(this.selectedGroupIndex, direction);
    const targetChannels = this.getChannels(groupIndex);
    if (targetChannels.length === 0) {
      return new ChannelPosition(this.selectedGroupIndex, direction > 0 ? 0 : channels.length - 1);
    }
    return new ChannelPosition(groupIndex, direction > 0 ? 0 : targetChannels.length - 1);
  }

  findNextOpenGroup(currentIndex: number, direction: number): number {
    if (this.groups.length <= 1) {
      return currentIndex;
    }
    let groupIndex = currentIndex;
    for (let step = 0; step < this.groups.length - 1; step++) {
      groupIndex += direction > 0 ? 1 : -1;
      if (groupIndex >= this.groups.length) {
        groupIndex = 0;
      } else if (groupIndex < 0) {
        groupIndex = this.groups.length - 1;
      }
      const group = this.groups[groupIndex];
      if (this.isGroupUnlocked(group) && group.liveChannels.length > 0) {
        return groupIndex;
      }
    }
    return currentIndex;
  }

  async jumpToChannelNumber(clearWhenMissing: boolean = false): Promise<void> {
    this.clearChannelNumberTimer();
    const num = Number(this.channelNumberInput.trim());
    if (Number.isNaN(num) || num <= 0) {
      if (clearWhenMissing) {
        this.channelNumberInput = '';
      }
      return;
    }
    for (let groupIndex = 0; groupIndex < this.groups.length; groupIndex++) {
      const group = this.groups[groupIndex];
      if (!this.isGroupUnlocked(group)) {
        continue;
      }
      for (let channelIndex = 0; channelIndex < group.liveChannels.length; channelIndex++) {
        if (group.liveChannels[channelIndex].channelNum === num) {
          this.selectedGroupIndex = groupIndex;
          this.selectedChannelIndex = channelIndex;
          this.selectedSourceIndex = 0;
          this.channelNumberInput = '';
          this.showChannelDrawer = false;
          await this.openSelectedChannel(true);
          return;
        }
      }
    }
    promptAction.showToast({ message: `${this.labels().channelNotFoundPrefix}${this.channelNumberInput.trim()}` });
    if (clearWhenMissing) {
      this.channelNumberInput = '';
    }
  }

  clearChannelNumberTimer(): void {
    if (this.channelNumberJumpTimer >= 0) {
      clearTimeout(this.channelNumberJumpTimer);
      this.channelNumberJumpTimer = -1;
    }
  }

  scheduleChannelNumberJump(): void {
    this.clearChannelNumberTimer();
    this.channelNumberJumpTimer = setTimeout(() => {
      this.jumpToChannelNumber(true);
    }, 2000);
  }

  appendRemoteDigit(digit: number): void {
    this.channelNumberInput = `${this.channelNumberInput}${digit}`;
    this.scheduleChannelNumberJump();
  }

  remoteDigit(keyCode: number): number {
    if (keyCode >= KeyCode.KEYCODE_0 && keyCode <= KeyCode.KEYCODE_9) {
      return keyCode - KeyCode.KEYCODE_0;
    }
    if (keyCode >= KeyCode.KEYCODE_NUMPAD_0 && keyCode <= KeyCode.KEYCODE_NUMPAD_9) {
      return keyCode - KeyCode.KEYCODE_NUMPAD_0;
    }
    return -1;
  }

  handleRemoteKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const digit = this.remoteDigit(event.keyCode);
    if (digit >= 0) {
      this.appendRemoteDigit(digit);
      return true;
    }
    switch (event.keyCode) {
      case KeyCode.KEYCODE_DPAD_UP:
        this.switchChannel(this.liveChannelReverse ? 1 : -1);
        return true;
      case KeyCode.KEYCODE_DPAD_DOWN:
        this.switchChannel(this.liveChannelReverse ? -1 : 1);
        return true;
      case KeyCode.KEYCODE_DPAD_RIGHT:
        this.switchSource(1);
        return true;
      case KeyCode.KEYCODE_DPAD_LEFT:
        this.showSettingsDrawer = !this.showSettingsDrawer;
        this.showChannelDrawer = false;
        return true;
      case KeyCode.KEYCODE_DPAD_CENTER:
      case KeyCode.KEYCODE_ENTER:
      case KeyCode.KEYCODE_NUMPAD_ENTER:
        if (this.channelNumberInput.trim().length > 0) {
          this.jumpToChannelNumber(true);
        } else {
          this.showChannelDrawer = !this.showChannelDrawer;
          this.showSettingsDrawer = false;
        }
        return true;
      case KeyCode.KEYCODE_MENU:
        this.showSettingsDrawer = !this.showSettingsDrawer;
        this.showChannelDrawer = false;
        return true;
      case KeyCode.KEYCODE_MEDIA_PLAY_PAUSE:
        this.togglePlay();
        return true;
      default:
        return false;
    }
  }

  async switchSource(offset: number): Promise<void> {
    const channel = this.getCurrentChannel();
    if (channel === undefined || channel.sourceUrls.length <= 1) {
      return;
    }
    let index = this.selectedSourceIndex + offset;
    if (index < 0) {
      index = channel.sourceUrls.length - 1;
    } else if (index >= channel.sourceUrls.length) {
      index = 0;
    }
    this.selectedSourceIndex = index;
    await this.openSelectedChannel(true);
  }

  togglePlay(): void {
    if (this.playUrl.length === 0) {
      return;
    }
    if (this.isPlaying) {
      this.session.pause();
      this.isPlaying = false;
    } else {
      this.session.play();
      this.isPlaying = true;
    }
  }

  currentPlayStatus(): string {
    const baseText = `${this.groupName} / ${this.channelName} / ${this.sourceName}`;
    return this.timeShiftLabel.length === 0 ? baseText : `${baseText} / ${this.timeShiftLabel}`;
  }

  getSourceLabel(channel: LiveChannelItem, index: number): string {
    if (index >= 0 && index < channel.sourceNames.length && channel.sourceNames[index].length > 0) {
      return channel.sourceNames[index];
    }
    return `${this.labels().sourceFallbackPrefix}${index + 1}`;
  }

  getCurrentSourceUrls(): string[] {
    const channel = this.getCurrentChannel();
    return channel === undefined ? [] : channel.sourceUrls;
  }

  getCurrentSourceLabel(index: number): string {
    const channel = this.getCurrentChannel();
    return channel === undefined ? `${this.labels().sourceFallbackPrefix}${index + 1}` : this.getSourceLabel(channel, index);
  }

  canSwitchChannel(): boolean {
    if (this.getChannels(this.selectedGroupIndex).length > 1) {
      return true;
    }
    if (!this.liveCrossGroup) {
      return false;
    }
    let openGroupCount = 0;
    for (const group of this.groups) {
      if (this.isGroupUnlocked(group) && group.liveChannels.length > 0) {
        openGroupCount++;
      }
    }
    return openGroupCount > 1;
  }

  channelNumber(channel: LiveChannelItem, index: number): string {
    const num = channel.channelNum > 0 ? channel.channelNum : index + 1;
    return num < 10 ? `00${num}` : num < 100 ? `0${num}` : `${num}`;
  }

  currentChannelSupportsBack(): boolean {
    const channel = this.getCurrentChannel();
    return channel !== undefined && channel.includeBack;
  }

  epgProgramBadge(program: EpgProgram): string {
    if (this.timeShiftProgramIndex === program.index && this.timeShiftDateText === this.epgDateText) {
      return this.labels().badgePlaying;
    }
    if (program.isCurrent) {
      return this.labels().badgeCurrent;
    }
    if (program.isFuture) {
      return this.labels().badgeUpcoming;
    }
    return this.currentChannelSupportsBack() && program.playSeekStart.length > 0
      ? this.labels().badgeTimeShift
      : '';
  }

  epgProgramBackground(program: EpgProgram): string {
    if (this.timeShiftProgramIndex === program.index && this.timeShiftDateText === this.epgDateText) {
      return '#064e3b';
    }
    return program.isCurrent ? this.theme().cardActiveBg : this.theme().fieldBg;
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): LiveLabels {
    appearanceService.setLocale(this.localeSelect);
    return appearanceService.liveLabels();
  }

  @Builder
  leftChannelDrawer() {
    Row() {
      // Groups column
      Column() {
        Text(this.labels().groups)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().mutedText)
          .margin({ bottom: 8 })
        List() {
          ForEach(this.groups, (group: LiveChannelGroup, index: number) => {
            ListItem() {
              Text(`${group.groupName}${group.groupPassword === undefined || group.groupPassword.length === 0 ? '' : ' 🔒'}`)
                .width('100%')
                .fontSize(13)
                .fontColor(this.theme().text)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                .margin({ bottom: 6 })
                .borderRadius(8)
                .backgroundColor(index === this.selectedGroupIndex ? this.theme().primary : this.theme().panelBg)
                .onClick(() => this.selectGroup(index))
            }
          }, (group: LiveChannelGroup, idx: number) => `grp-${idx}-${group.groupName}`)
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width(142)
      .height('100%')
      .padding(12)
      .backgroundColor('#e009090b')

      // Channels column
      Column() {
        Row() {
          Text(this.labels().channels)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().mutedText)
            .layoutWeight(1)
          Text(`${this.getChannels(this.selectedGroupIndex).length}`)
            .fontSize(12)
            .fontColor(this.theme().primarySoft)
        }
        .width('100%')
        .margin({ bottom: 8 })

        List() {
          ForEach(this.getChannels(this.selectedGroupIndex), (channel: LiveChannelItem, index: number) => {
            ListItem() {
              Row() {
                Text(this.channelNumber(channel, index))
                  .fontSize(11)
                  .fontColor(this.theme().primarySoft)
                  .width(34)
                Text(channel.channelName)
                  .fontSize(13)
                  .fontColor(this.theme().text)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                if (channel.sourceUrls.length > 1) {
                  Text(`${channel.sourceUrls.length}`)
                    .fontSize(11)
                    .fontColor(this.theme().mutedText)
                }
              }
              .width('100%')
              .padding({ left: 8, right: 8, top: 8, bottom: 8 })
              .margin({ bottom: 6 })
              .borderRadius(8)
              .backgroundColor(index === this.selectedChannelIndex ? this.theme().primary : this.theme().panelBg)
              .onClick(() => this.selectChannel(index))
            }
          }, (channel: LiveChannelItem, idx: number) => `ch-${this.selectedGroupIndex}-${idx}-${channel.channelName}`)
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width(210)
      .height('100%')
      .padding(12)
      .backgroundColor('#d9111116')

      // 9-day EPG column
      Column() {
        Text('EPG')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme().mutedText)
          .width('100%')
          .margin({ bottom: 6 })
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.epgDateOptions, (opt: EpgDateOption) => {
              Text(opt.label)
                .fontSize(11)
                .fontColor(this.theme().text)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .backgroundColor(this.epgDateOffset === opt.offset ? this.theme().primary : this.theme().panelBg)
                .borderRadius(6)
                .onClick(() => this.loadCurrentEpg(opt.offset))
            }, (opt: EpgDateOption) => `${opt.offset}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(28)
        .margin({ bottom: 6 })

        if (this.epgLoading) {
          LoadingProgress().width(24).height(24).color(this.theme().primary).margin({ top: 18 })
        } else if (this.epgPrograms.length === 0) {
          Text(this.epgStatus).fontSize(12).fontColor(this.theme().mutedText).margin({ top: 12 })
        } else {
          List() {
            ForEach(this.epgPrograms, (program: EpgProgram) => {
              ListItem() {
                Row() {
                  Text(program.start)
                    .fontSize(11)
                    .fontColor(program.isCurrent ? '#fbbf24' : this.theme().mutedText)
                    .width(42)
                  Text(program.title)
                    .fontSize(12)
                    .fontColor(program.isCurrent ? '#fbbf24' : this.theme().text)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (this.epgProgramBadge(program).length > 0) {
                    Text(this.epgProgramBadge(program))
                      .fontSize(10)
                      .fontColor(program.isFuture ? '#94a3b8' : '#86efac')
                      .margin({ left: 4 })
                  }
                }
                .width('100%')
                .padding({ left: 8, right: 8, top: 6, bottom: 6 })
                .margin({ bottom: 5 })
                .borderRadius(6)
                .backgroundColor(this.epgProgramBackground(program))
                .onClick(() => this.playEpgProgram(program))
              }
            }, (program: EpgProgram) => `${this.epgDateText}-${program.index}`)
          }
          .width('100%')
          .layoutWeight(1)
        }
      }
      .width(236)
      .height('100%')
      .padding(12)
      .backgroundColor('#cc14141a')
    }
    .height('100%')
    .alignItems(VerticalAlign.Top)
    .position({ x: 0, y: 0 })
  }

  @Builder
  rightSettingsDrawer() {
    Row() {
      // Setting group tabs (Android 7 groups condensed cleanly)
      Column({ space: 6 }) {
        ForEach(['线路选择', '画面比例', '超时换源', '偏好设置', '直播地址', '退出直播'], (label: string, idx: number) => {
          Text(label)
            .width('100%')
            .fontSize(13)
            .fontColor(this.theme().text)
            .padding({ left: 10, right: 10, top: 9, bottom: 9 })
            .borderRadius(8)
            .backgroundColor(this.settingsTab === idx ? this.theme().primary : this.theme().panelBg)
            .onClick(() => {
              if (idx === 5) {
                router.back();
              } else {
                this.settingsTab = idx;
              }
            })
        }, (label: string) => label)
      }
      .width(108)
      .height('100%')
      .padding(12)
      .backgroundColor('#d9111116')

      // Setting items column
      Scroll() {
        Column({ space: 8 }) {
          if (this.settingsTab === 0) {
            ForEach(this.getCurrentSourceUrls(), (_url: string, idx: number) => {
              Text(this.getCurrentSourceLabel(idx))
                .width('100%')
                .fontSize(13)
                .fontColor(this.theme().text)
                .padding({ left: 12, right: 12, top: 9, bottom: 9 })
                .borderRadius(8)
                .backgroundColor(idx === this.selectedSourceIndex ? this.theme().primary : this.theme().fieldBg)
                .onClick(() => this.selectSource(idx))
            }, (_url: string, idx: number) => `src-${idx}`)
          } else if (this.settingsTab === 1) {
            ForEach(ScaleNames, (name: string, idx: number) => {
              Text(name)
                .width('100%')
                .fontSize(13)
                .fontColor(this.theme().text)
                .padding({ left: 12, right: 12, top: 9, bottom: 9 })
                .borderRadius(8)
                .backgroundColor(this.scaleMode === idx ? this.theme().primary : this.theme().fieldBg)
                .onClick(async () => {
                  this.scaleMode = idx;
                  this.session.setScale(idx);
                  await settingsStore.put(HawkConfig.PLAY_SCALE, idx);
                })
            }, (name: string) => name)
          } else if (this.settingsTab === 2) {
            ForEach(LiveTimeoutOptions, (opt: string, idx: number) => {
              Text(opt)
                .width('100%')
                .fontSize(13)
                .fontColor(this.theme().text)
                .padding({ left: 12, right: 12, top: 9, bottom: 9 })
                .borderRadius(8)
                .backgroundColor(this.liveConnectTimeout === idx ? this.theme().primary : this.theme().fieldBg)
                .onClick(async () => {
                  this.liveConnectTimeout = idx;
                  await settingsStore.put(HawkConfig.LIVE_CONNECT_TIMEOUT, idx);
                })
            }, (opt: string) => opt)
          } else if (this.settingsTab === 3) {
            Text(`${this.labels().reverseTogglePrefix}${this.liveChannelReverse ? this.labels().toggleOn : this.labels().toggleOff}`)
              .width('100%').fontSize(13).fontColor(this.theme().text)
              .padding({ left: 12, right: 12, top: 9, bottom: 9 }).borderRadius(8)
              .backgroundColor(this.liveChannelReverse ? this.theme().primary : this.theme().fieldBg)
              .onClick(async () => {
                this.liveChannelReverse = !this.liveChannelReverse;
                await settingsStore.put(HawkConfig.LIVE_CHANNEL_REVERSE, this.liveChannelReverse);
              })
            Text(`${this.labels().crossGroupTogglePrefix}${this.liveCrossGroup ? this.labels().toggleOn : this.labels().toggleOff}`)
              .width('100%').fontSize(13).fontColor(this.theme().text)
              .padding({ left: 12, right: 12, top: 9, bottom: 9 }).borderRadius(8)
              .backgroundColor(this.liveCrossGroup ? this.theme().primary : this.theme().fieldBg)
              .onClick(async () => {
                this.liveCrossGroup = !this.liveCrossGroup;
                await settingsStore.put(HawkConfig.LIVE_CROSS_GROUP, this.liveCrossGroup);
              })
            Text(`显示时间：${this.liveShowTime ? '开' : '关'}`)
              .width('100%').fontSize(13).fontColor(this.theme().text)
              .padding({ left: 12, right: 12, top: 9, bottom: 9 }).borderRadius(8)
              .backgroundColor(this.liveShowTime ? this.theme().primary : this.theme().fieldBg)
              .onClick(async () => {
                this.liveShowTime = !this.liveShowTime;
                await settingsStore.put(HawkConfig.LIVE_SHOW_TIME, this.liveShowTime);
              })
            Text(`跳过密码：${this.liveSkipPassword ? '开' : '关'}`)
              .width('100%').fontSize(13).fontColor(this.theme().text)
              .padding({ left: 12, right: 12, top: 9, bottom: 9 }).borderRadius(8)
              .backgroundColor(this.liveSkipPassword ? this.theme().primary : this.theme().fieldBg)
              .onClick(async () => {
                this.liveSkipPassword = !this.liveSkipPassword;
                await settingsStore.put(HawkConfig.LIVE_SKIP_PASSWORD, this.liveSkipPassword);
              })
          } else if (this.settingsTab === 4) {
            if (this.liveHistory.length === 0) {
              Text('暂无历史直播地址').fontSize(12).fontColor(this.theme().mutedText)
            } else {
              ForEach(this.liveHistory, (url: string) => {
                Text(url)
                  .width('100%')
                  .fontSize(12)
                  .fontColor(this.theme().text)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                  .borderRadius(8)
                  .backgroundColor(url === this.liveUrl ? this.theme().primary : this.theme().fieldBg)
                  .onClick(() => this.switchLiveSubscriptionUrl(url))
              }, (url: string) => url)
            }
          }
        }
        .width('100%')
      }
      .width(210)
      .height('100%')
      .padding(12)
      .backgroundColor('#e009090b')
    }
    .height('100%')
    .position({ x: Math.max(0, this.viewWidth - 318), y: 0 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Fullscreen Live Video Surface
      Column() {
        PlayerSurface({ session: this.session })
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Black)

      // Top-right persistent Clock / Channel-number OSD
      Row({ space: 12 }) {
        if (this.channelNumberInput.length > 0) {
          Text(this.channelNumberInput)
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor('#fbbf24')
            .padding({ left: 14, right: 14, top: 4, bottom: 4 })
            .backgroundColor('#88000000')
            .borderRadius(8)
        }
        if (this.liveShowTime && this.clockText.length > 0) {
          Text(this.clockText)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#ffffff')
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .backgroundColor('#66000000')
            .borderRadius(8)
        }
      }
      .position({ x: '78%', y: 14 })
      .hitTestBehavior(HitTestMode.None)

      if (this.playUrl.length === 0) {
        Column() {
          Text(this.loading ? this.labels().loadingChannels : this.labels().noLiveUrl)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().text)
          Text(this.errorText.length > 0 ? this.errorText : this.labels().liveUrlHint)
            .fontSize(14)
            .fontColor(this.errorText.length > 0 ? '#fca5a5' : this.theme().mutedText)
            .margin({ top: 10 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }

      // Auto-hiding Bottom Info Bar (Android `mChannelInfoLayout`)
      if (this.showInfoBar && !this.showChannelDrawer && !this.showSettingsDrawer) {
        Column() {
          Row() {
            Text(this.labels().back)
              .fontSize(16)
              .fontColor(this.theme().text)
              .onClick(() => router.back())
            if (this.currentLogoUrl.length > 0) {
              Image(this.currentLogoUrl)
                .width(42)
                .height(42)
                .objectFit(ImageFit.Contain)
                .margin({ left: 14 })
            }
            Column() {
              Row({ space: 8 }) {
                Text(this.channelName.length > 0 ? this.channelName : this.labels().defaultTitle)
                  .fontSize(20)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.theme().text)
                  .maxLines(1)
                Text(`${this.sourceName} (${this.selectedSourceIndex + 1}/${Math.max(1, this.getCurrentSourceUrls().length)})`)
                  .fontSize(12)
                  .fontColor(this.theme().primarySoft)
                if (this.videoWidth > 0 && this.videoHeight > 0) {
                  Text(`${this.videoWidth}×${this.videoHeight}`)
                    .fontSize(11)
                    .fontColor(this.theme().mutedText)
                }
              }
              Text(this.currentAndNextEpgSummary().length > 0 ? this.currentAndNextEpgSummary() : this.statusText)
                .fontSize(12)
                .fontColor(this.errorText.length > 0 ? '#fca5a5' : this.theme().mutedText)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 3 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: 14 })

            Button(this.labels().channels)
              .height(34)
              .fontSize(12)
              .backgroundColor(this.theme().panelBg)
              .fontColor(this.theme().text)
              .onClick(() => {
                this.showChannelDrawer = true;
                this.showSettingsDrawer = false;
              })
            Button(this.labels().switchSource)
              .height(34)
              .fontSize(12)
              .margin({ left: 8 })
              .backgroundColor(this.theme().panelBg)
              .fontColor(this.theme().text)
              .enabled(this.getCurrentSourceUrls().length > 1)
              .onClick(() => this.switchSource(1))
            Button(this.localeSelect === 1 ? 'Settings' : '设置')
              .height(34)
              .fontSize(12)
              .margin({ left: 8 })
              .backgroundColor(this.theme().primary)
              .fontColor('#ffffff')
              .onClick(() => {
                this.showSettingsDrawer = true;
                this.showChannelDrawer = false;
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // VOD-in-Live SeekBar (shown automatically if duration > 0, e.g. time-shift playback)
          if (this.durationMs > 0) {
            Slider({
              value: this.currentTimeMs,
              min: 0,
              max: this.durationMs,
              step: 1000
            })
              .width('100%')
              .margin({ top: 6 })
              .selectedColor(this.theme().primary)
              .onChange((val: number, mode: SliderChangeMode) => {
                this.currentTimeMs = val;
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.session.seek(val);
                }
              })
          }
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 12, bottom: 14 })
        .backgroundColor('#b3000000')
      }

      if (this.showChannelDrawer) {
        this.leftChannelDrawer()
      }

      if (this.showSettingsDrawer) {
        this.rightSettingsDrawer()
      }

      if (this.showPasswordPanel) {
        Stack() {
          Row()
            .width('100%')
            .height('100%')
            .backgroundColor('#99000000')
            .onClick(() => this.cancelGroupPassword())
          Column() {
            Text(this.labels().passwordTitle)
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().text)
            Text(this.pendingGroupIndex >= 0 && this.pendingGroupIndex < this.groups.length
              ? this.groups[this.pendingGroupIndex].groupName
              : '')
              .fontSize(13)
              .fontColor(this.theme().mutedText)
              .margin({ top: 6 })
            TextInput({ text: this.groupPasswordInput, placeholder: this.labels().passwordPlaceholder })
              .height(42)
              .fontSize(14)
              .margin({ top: 14 })
              .onChange((value: string) => {
                this.groupPasswordInput = value;
                this.groupPasswordError = '';
              })
            if (this.groupPasswordError.length > 0) {
              Text(this.groupPasswordError)
                .fontSize(12)
                .fontColor('#fca5a5')
                .margin({ top: 6 })
            }
            Row() {
              Button(this.labels().cancel)
                .height(36)
                .layoutWeight(1)
                .backgroundColor(this.theme().panelBg)
                .onClick(() => this.cancelGroupPassword())
              Button(this.labels().confirm)
                .height(36)
                .layoutWeight(1)
                .margin({ left: 10 })
                .backgroundColor(this.theme().primary)
                .onClick(() => this.submitGroupPassword())
            }
            .width('100%')
            .margin({ top: 14 })
          }
          .width(340)
          .padding(20)
          .backgroundColor(this.theme().cardBg)
          .borderRadius(14)
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .focusable(true)
    .defaultFocus(true)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w = Number(newVal.width);
      if (w > 0) {
        this.viewWidth = w;
      }
    })
    .onKeyEvent((event: KeyEvent) => this.handleRemoteKey(event))
    .gesture(
      GestureGroup(GestureMode.Exclusive,
        // Android Live touch zones: left 2/5 = channel drawer, middle 1/5 = info bar, right 2/5 = settings drawer
        TapGesture({ count: 1 })
          .onAction((event: GestureEvent) => {
            if (this.showChannelDrawer || this.showSettingsDrawer) {
              this.showChannelDrawer = false;
              this.showSettingsDrawer = false;
              return;
            }
            const x = event.fingerList.length > 0 ? event.fingerList[0].localX : this.viewWidth / 2;
            if (x < (this.viewWidth * 2) / 5) {
              this.showChannelDrawer = true;
            } else if (x > (this.viewWidth * 3) / 5) {
              this.showSettingsDrawer = true;
            } else {
              this.flashInfoBar();
            }
          }),
        SwipeGesture({ direction: SwipeDirection.Horizontal })
          .onAction((event: GestureEvent) => {
            if (this.showChannelDrawer || this.showSettingsDrawer) {
              return;
            }
            if (event.angle > -45 && event.angle < 45) {
              this.switchSource(1);
            } else {
              this.switchSource(-1);
            }
          })
      )
    )
  }
}
