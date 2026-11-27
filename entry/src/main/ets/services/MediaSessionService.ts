import common from '@ohos.app.ability.common';
import avSession from '@ohos.multimedia.avsession';
import PiPWindow from '@ohos.PiPWindow';

export interface MediaSessionCallbacks {
  onPlay: () => void;
  onPause: () => void;
  onNext: () => void;
  onPrevious: () => void;
  onSeek: (timeMs: number) => void;
}

/**
 * Manages HarmonyOS AVSession (background media notification & lockscreen controls,
 * replacing Android `PlayService`) and PiPWindow (Picture-in-Picture, replacing Android PiP).
 */
export class MediaSessionService {
  private session?: avSession.AVSession;
  private pipController?: PiPWindow.PiPController;
  private callbacks?: MediaSessionCallbacks;

  async initSession(context: common.Context, callbacks: MediaSessionCallbacks): Promise<void> {
    this.callbacks = callbacks;
    if (this.session !== undefined) {
      return;
    }
    try {
      const s = await avSession.createAVSession(context, 'TVBoxPlayer', 'video');
      this.session = s;
      s.on('play', () => this.callbacks?.onPlay());
      s.on('pause', () => this.callbacks?.onPause());
      s.on('playNext', () => this.callbacks?.onNext());
      s.on('playPrevious', () => this.callbacks?.onPrevious());
      s.on('seek', (time: number) => this.callbacks?.onSeek(time));
      await s.activate();
    } catch (_error) {
      // AVSession may be unavailable on previewer or restricted devices.
    }
  }

  async updateMetadata(assetId: string, title: string, subtitle: string, durationMs: number): Promise<void> {
    if (this.session === undefined) {
      return;
    }
    try {
      await this.session.setAVMetadata({
        assetId: assetId.length > 0 ? assetId : 'tvbox_vod',
        title: title.length > 0 ? title : 'TVBox',
        artist: subtitle,
        duration: durationMs > 0 ? durationMs : 0
      });
    } catch (_error) {
    }
  }

  async updatePlaybackState(isPlaying: boolean, positionMs: number, speed: number): Promise<void> {
    if (this.session === undefined) {
      return;
    }
    try {
      await this.session.setAVPlaybackState({
        state: isPlaying ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        position: {
          elapsedTime: positionMs > 0 ? positionMs : 0,
          updateTime: Date.now()
        },
        speed: speed > 0 ? speed : 1.0
      });
    } catch (_error) {
    }
  }

  async startPiP(
    config: PiPWindow.PiPConfiguration,
    autoStartOnBackground: boolean
  ): Promise<boolean> {
    try {
      if (!PiPWindow.isPiPEnabled()) {
        return false;
      }
      if (this.pipController === undefined) {
        this.pipController = await PiPWindow.create(config);
        this.pipController.setAutoStartEnabled(autoStartOnBackground);
      }
      await this.pipController.startPiP();
      return true;
    } catch (_error) {
      return false;
    }
  }

  async stopPiP(): Promise<void> {
    if (this.pipController !== undefined) {
      try {
        await this.pipController.stopPiP();
      } catch (_error) {
      }
      this.pipController = undefined;
    }
  }

  async release(): Promise<void> {
    await this.stopPiP();
    if (this.session !== undefined) {
      try {
        await this.session.deactivate();
        await this.session.destroy();
      } catch (_error) {
      }
      this.session = undefined;
    }
    this.callbacks = undefined;
  }
}

export const mediaSessionService = new MediaSessionService();
