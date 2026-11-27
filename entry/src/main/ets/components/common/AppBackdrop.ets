import { HawkConfig } from '../../constants/HawkConfig';
import { apiConfigService } from '../../services/ApiConfigService';
import { settingsStore } from '../../services/SettingsStore';

/**
 * Full-bleed Android `takagen99/Box` background layer (`app_bg.png` or config/custom wallpaper).
 */
@Component
export struct AppBackdrop {
  @Prop wallpaperUrl: string = '';

  private resolvedWallpaper(): string {
    if (this.wallpaperUrl.length > 0) {
      return this.wallpaperUrl;
    }
    if (settingsStore.isReady()) {
      const custom = settingsStore.getSync<string>(HawkConfig.PIC_IN, '');
      if (custom.length > 0) {
        return custom;
      }
    }
    return apiConfigService.state.wallpaper || '';
  }

  build() {
    Stack() {
      Image($r('app.media.app_bg'))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)

      if (this.resolvedWallpaper().length > 0) {
        Image(this.resolvedWallpaper())
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      }

      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#28000000')
    }
    .width('100%')
    .height('100%')
  }
}
