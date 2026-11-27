import UIAbility from '@ohos.app.ability.UIAbility';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import Want from '@ohos.app.ability.Want';
import hilog from '@ohos.hilog';
import window from '@ohos.window';
import { jsSpiderService } from '../services/JsSpiderService';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, 'TVBox', 'EntryAbility onCreate');
    jsSpiderService.init(this.context);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow((winErr, mainWindow) => {
      if (!winErr && mainWindow !== undefined) {
        mainWindow.setWindowKeepScreenOn(true).catch(() => {});
        mainWindow.setWindowSystemBarProperties({
          statusBarColor: '#09090b',
          statusBarContentColor: '#ffffff',
          navigationBarColor: '#09090b',
          navigationBarContentColor: '#ffffff'
        }).catch(() => {});
      }
    });
    windowStage.loadContent('pages/Home', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'TVBox', 'load Home failed: %{public}s', JSON.stringify(err));
      }
    });
  }
}
