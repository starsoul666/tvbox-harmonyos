import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { HawkConfig } from '../constants/HawkConfig';
import { AppLaunchItem } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { appDataStore } from '../services/AppDataStore';
import { AppQueryResult, appLaunchService } from '../services/AppLaunchService';
import { appearanceService, AppsLabels, ThemePalette } from '../services/AppearanceService';
import { settingsStore } from '../services/SettingsStore';

/**
 * 1:1 Android `AppsActivity` (`activity_apps.xml` + `item_apps.xml`):
 * - Full-bleed `AppBackdrop`
 * - Top bar: `[Back] [4vp theme bar | "应用"] ... [Delete tip | Add(+) | Trash]`
 * - Full-width 5-column App Icon Grid with glass cards, long-press delete mode, and Add App modal
 */
@Entry
@Component
struct Apps {
  @State apps: AppLaunchItem[] = [];
  @State deleteMode: boolean = false;
  @State addModalVisible: boolean = false;
  @State editingId: number = 0;
  @State appName: string = '';
  @State bundleName: string = '';
  @State abilityName: string = '';
  @State moduleName: string = '';
  @State themeSelect: number = 0;

  aboutToAppear(): void {
    this.initPage();
  }

  onBackPress(): boolean {
    if (this.addModalVisible) {
      this.addModalVisible = false;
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
    this.refreshApps();
  }

  refreshApps(): void {
    this.apps = appDataStore.getAll();
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): AppsLabels {
    return appearanceService.appsLabels();
  }

  openAddModal(): void {
    this.editingId = 0;
    this.appName = '';
    this.bundleName = '';
    this.abilityName = '';
    this.moduleName = '';
    this.addModalVisible = true;
  }

  saveManual(): void {
    const item = appLaunchService.createManualItem(this.appName, this.bundleName, this.abilityName, this.moduleName);
    if (item.bundleName.length === 0) {
      promptAction.showToast({ message: '请输入应用包名 (bundleName)' });
      return;
    }
    item.id = this.editingId;
    appDataStore.save(item);
    this.addModalVisible = false;
    this.refreshApps();
    promptAction.showToast({ message: `已添加 ${item.name}` });
  }

  async queryAndSave(): Promise<void> {
    const result: AppQueryResult = await appLaunchService.queryBundle(this.bundleName, this.abilityName);
    if (result.item === undefined) {
      promptAction.showToast({ message: result.message });
      return;
    }
    result.item.id = this.editingId;
    if (this.appName.trim().length > 0) {
      result.item.name = this.appName.trim();
      result.item.iconText = result.item.name.substring(0, 1).toUpperCase();
    }
    if (this.moduleName.trim().length > 0) {
      result.item.moduleName = this.moduleName.trim();
    }
    appDataStore.save(result.item);
    this.addModalVisible = false;
    this.refreshApps();
    promptAction.showToast({ message: `已解析并保存 ${result.item.name}` });
  }

  async onAppClick(item: AppLaunchItem): Promise<void> {
    if (this.deleteMode) {
      appDataStore.delete(item.id);
      this.refreshApps();
      promptAction.showToast({ message: `已移除 ${item.name}` });
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const msg = await appLaunchService.launch(ctx, item);
    if (msg.length > 0) {
      promptAction.showToast({ message: msg });
    }
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        Row({ space: 10 }) {
          Row() {
            Image($r('app.media.v_back')).width(18).height(18).fillColor('#FFFFFF')
          }
          .width(34).height(34).justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000').borderRadius(17)
          .onClick(() => router.back())

          Row().width(4).height(24).backgroundColor(this.theme().primary).borderRadius(2)
          Text(this.labels().title).fontSize(22).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          Blank()
          if (this.deleteMode) {
            Text('点击图标即可移除，返回键退出').fontSize(13).fontColor('#FCA5A5')
          }
          Row() {
            Image($r('app.media.icon_circle_plus')).width(20).height(20).fillColor('#FFFFFF')
          }
          .width(36).height(36).justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000').borderRadius(18)
          .onClick(() => this.openAddModal())

          Row() {
            Image($r('app.media.icon_delete')).width(20).height(20).fillColor('#FFFFFF')
          }
          .width(36).height(36).justifyContent(FlexAlign.Center)
          .backgroundColor(this.deleteMode ? this.theme().primary70 : '#55000000').borderRadius(18)
          .border(this.deleteMode ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
          .onClick(() => this.deleteMode = !this.deleteMode)
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 14, bottom: 10 })
        .alignItems(VerticalAlign.Center)

        if (this.apps.length === 0) {
          Column({ space: 10 }) {
            Image($r('app.media.hm_drawer')).width(52).height(52).fillColor('#80FFFFFF')
            Text('暂无快捷应用，点击右上角 + 添加鸿蒙应用包名快速启动')
              .fontSize(14).fontColor('#CCFFFFFF')
          }
          .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          Grid() {
            ForEach(this.apps, (item: AppLaunchItem) => {
              GridItem() {
                Stack({ alignContent: Alignment.Center }) {
                  Column({ space: 8 }) {
                    Text(item.iconText)
                      .width(52).height(52).fontSize(24).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
                      .textAlign(TextAlign.Center).backgroundColor(this.theme().primary70).borderRadius(14)
                    Text(item.name)
                      .fontSize(13).fontColor('#FFFFFF').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%').height(112).justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
                  .padding(8).backgroundColor('#803D3D3D').borderRadius(12)

                  if (this.deleteMode) {
                    Column() {
                      Image($r('app.media.icon_delete')).width(34).height(34).fillColor('#FFFFFF')
                    }
                    .width('100%').height(112).justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
                    .backgroundColor('#99601216').borderRadius(12)
                  }
                }
                .onClick(() => this.onAppClick(item))
                .gesture(LongPressGesture().onAction(() => this.deleteMode = !this.deleteMode))
              }
            }, (item: AppLaunchItem) => `${item.id}`)
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
          .columnsGap(14).rowsGap(14)
          .width('100%').layoutWeight(1).padding({ left: 32, right: 32, top: 8, bottom: 18 })
        }
      }
      .width('100%')
      .height('100%')

      if (this.addModalVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.addModalVisible = false)
          Column({ space: 10 }) {
            Text('添加快捷应用').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            TextInput({ text: this.appName, placeholder: '应用名称' })
              .height(38).width('100%').fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
              .backgroundColor('#66000000').borderRadius(6)
              .onChange((v: string) => this.appName = v)
            TextInput({ text: this.bundleName, placeholder: '包名 (如 com.huawei.hmos.settings)' })
              .height(38).width('100%').fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
              .backgroundColor('#66000000').borderRadius(6)
              .onChange((v: string) => this.bundleName = v)
            Row({ space: 8 }) {
              TextInput({ text: this.abilityName, placeholder: 'Ability (默认 EntryAbility)' })
                .height(38).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(6)
                .onChange((v: string) => this.abilityName = v)
              TextInput({ text: this.moduleName, placeholder: 'Module (可选)' })
                .height(38).width(110).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(6)
                .onChange((v: string) => this.moduleName = v)
            }.width('100%')
            Row({ space: 8 }) {
              Button('取消').height(36).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.addModalVisible = false)
              Button('查询保存').height(36).layoutWeight(1).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.queryAndSave())
              Button('直接保存').height(36).layoutWeight(1).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(() => this.saveManual())
            }.width('100%').margin({ top: 4 })
          }
          .width('56%').padding(20)
          .backgroundColor(this.theme().dialogBg).borderRadius(12).border({ width: 1, color: '#33FFFFFF' })
        }.width('100%').height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }
}
