import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import picker from '@ohos.file.picker';
import { HawkConfig } from '../constants/HawkConfig';
import { DriveFileItem, DriveType, StorageDrive, VodInfo } from '../models/TvBoxModels';
import { AppBackdrop } from '../components/common/AppBackdrop';
import { PlayerConfig } from '../domain/playback/PlayerConfig';
import { appearanceService, DriveLabels, ThemePalette } from '../services/AppearanceService';
import { driveDataStore } from '../services/DriveDataStore';
import { driveService } from '../services/DriveService';
import { settingsStore } from '../services/SettingsStore';
import { vodDataStore } from '../services/VodDataStore';
import { errorMessage } from '../utils/ErrorUtil';

/**
 * 1:1 Android `DriveActivity` (`activity_drive.xml` + `dialog_alistdrive.xml` / `dialog_webdav.xml`):
 * - Full-bleed `AppBackdrop`
 * - Top bar: `[Back] [4vp theme bar | "聚盘" or current path] ... [Home | Sort | LocalPicker | Add(+) | Trash]`
 * - Full-width clean 4-column Drive / File grid with crisp Android vector icons
 * - Add/Edit Drive modal dialog (Alist / WebDAV / Local)
 */
@Entry
@Component
struct Drive {
  @State drives: StorageDrive[] = [];
  @State items: DriveFileItem[] = [];
  @State allItems: DriveFileItem[] = [];
  @State selectedDrive: StorageDrive | null = null;
  @State currentPath: string = '/';
  @State sortType: number = 0;
  @State deleteMode: boolean = false;
  @State searchKeyword: string = '';
  @State loading: boolean = false;
  @State statusText: string = '';
  @State themeSelect: number = 0;

  // Add/Edit Modal
  @State addDialogVisible: boolean = false;
  @State editDriveId: number = 0;
  @State driveTypeInput: number = DriveType.ALISTWEB;
  @State nameInput: string = '';
  @State urlInput: string = '';
  @State usernameInput: string = '';
  @State passwordInput: string = '';
  @State initPathInput: string = '/';

  aboutToAppear(): void {
    this.initPage();
  }

  onBackPress(): boolean {
    if (this.addDialogVisible) {
      this.addDialogVisible = false;
      return true;
    }
    if (this.deleteMode) {
      this.deleteMode = false;
      return true;
    }
    if (this.selectedDrive !== null) {
      this.goUp();
      return true;
    }
    return false;
  }

  async initPage(): Promise<void> {
    await settingsStore.init(getContext(this));
    await appearanceService.init();
    this.themeSelect = await settingsStore.get<number>(HawkConfig.THEME_SELECT, 0);
    this.sortType = await settingsStore.get<number>(HawkConfig.STORAGE_DRIVE_SORT, 0);
    this.refreshDrives();
  }

  refreshDrives(): void {
    this.drives = driveDataStore.getAll();
  }

  theme(): ThemePalette {
    return appearanceService.themeByIndex(this.themeSelect);
  }

  labels(): DriveLabels {
    return appearanceService.driveLabels();
  }

  openAddModal(): void {
    this.editDriveId = 0;
    this.driveTypeInput = DriveType.ALISTWEB;
    this.nameInput = '';
    this.urlInput = '';
    this.usernameInput = '';
    this.passwordInput = '';
    this.initPathInput = '/';
    this.addDialogVisible = true;
  }

  async saveDrive(): Promise<void> {
    const name = this.nameInput.trim();
    const url = this.urlInput.trim();
    if (name.length === 0 || (this.driveTypeInput !== DriveType.LOCAL && url.length === 0)) {
      promptAction.showToast({ message: '请填写完整名称和地址' });
      return;
    }
    const initPath = this.initPathInput.trim().length === 0 ? '/' : this.initPathInput.trim();
    let configJson = '';
    if (this.driveTypeInput === DriveType.LOCAL) {
      configJson = JSON.stringify({ rootPath: name });
    } else if (this.driveTypeInput === DriveType.WEBDAV) {
      configJson = JSON.stringify({ url, username: this.usernameInput, password: this.passwordInput, initPath });
    } else {
      configJson = JSON.stringify({ url, password: this.passwordInput, initPath });
    }
    const saved = driveDataStore.save({ id: this.editDriveId, name, type: this.driveTypeInput, configJson });
    this.addDialogVisible = false;
    this.refreshDrives();
    await this.openDrive(saved);
  }

  async openDrive(drive: StorageDrive): Promise<void> {
    if (this.deleteMode) {
      driveDataStore.delete(drive.id);
      this.refreshDrives();
      promptAction.showToast({ message: `已删除 ${drive.name}` });
      return;
    }
    this.selectedDrive = drive;
    this.searchKeyword = '';
    if (drive.type === DriveType.LOCAL) {
      this.currentPath = driveService.parseLocalConfig(drive).rootPath;
    } else if (drive.type === DriveType.WEBDAV) {
      this.currentPath = driveService.parseWebDavConfig(drive).initPath;
    } else {
      this.currentPath = driveService.parseAlistConfig(drive).initPath;
    }
    await this.loadCurrentPath();
  }

  async loadCurrentPath(): Promise<void> {
    if (this.selectedDrive === null) {
      return;
    }
    this.loading = true;
    this.statusText = `正在加载 ${this.currentPath}...`;
    try {
      let list: DriveFileItem[] = [];
      if (this.selectedDrive.type === DriveType.LOCAL) {
        list = await driveService.listLocal(this.selectedDrive, this.currentPath);
      } else if (this.selectedDrive.type === DriveType.WEBDAV) {
        list = await driveService.listWebDav(this.selectedDrive, this.currentPath);
      } else {
        list = await driveService.listAlist(this.selectedDrive, this.currentPath);
      }
      this.allItems = driveService.sortItems(list, this.sortType);
      this.applySearchFilter();
      this.statusText = `${this.allItems.length} 项`;
    } catch (error) {
      this.items = [];
      this.allItems = [];
      this.statusText = `加载失败：${errorMessage(error)}`;
    } finally {
      this.loading = false;
    }
  }

  applySearchFilter(): void {
    const q = this.searchKeyword.trim().toLowerCase();
    this.items = q.length === 0
      ? this.allItems
      : this.allItems.filter((item: DriveFileItem) => item.name.toLowerCase().includes(q));
  }

  async goUp(): Promise<void> {
    if (this.selectedDrive === null) {
      return;
    }
    const parent = this.selectedDrive.type === DriveType.LOCAL
      ? driveService.parentLocalPath(this.currentPath, driveService.parseLocalConfig(this.selectedDrive).rootPath)
      : driveService.parentPath(this.currentPath);
    if (parent === this.currentPath) {
      this.selectedDrive = null;
      this.items = [];
      this.allItems = [];
      this.statusText = '';
      return;
    }
    this.currentPath = parent;
    await this.loadCurrentPath();
  }

  async openFileOrDir(item: DriveFileItem): Promise<void> {
    if (this.selectedDrive === null) {
      return;
    }
    if (!item.isFile) {
      this.currentPath = item.path;
      await this.loadCurrentPath();
      return;
    }
    if (!driveService.isVideoFile(item)) {
      promptAction.showToast({ message: '暂仅支持音视频文件直接播放' });
      return;
    }
    let fileUrl = '';
    if (this.selectedDrive.type === DriveType.LOCAL) {
      fileUrl = item.fileUrl;
    } else if (this.selectedDrive.type === DriveType.WEBDAV) {
      fileUrl = driveService.resolveWebDavFileUrl(this.selectedDrive, item);
    } else {
      fileUrl = driveService.resolveAlistFileUrl(this.selectedDrive, item);
    }
    const vod: VodInfo = {
      id: fileUrl,
      name: item.name,
      seriesFlags: [{ name: 'drive' }],
      seriesMap: { drive: [{ name: item.name, url: fileUrl }] },
      playFlag: 'drive',
      playIndex: 0,
      playGroup: 0,
      playGroupCount: 1,
      playNote: item.name,
      rawUrl: fileUrl,
      last: fileUrl,
      sourceKey: '_drive'
    };
    if (this.selectedDrive.type === DriveType.WEBDAV) {
      const auth = driveService.getWebDavAuthorization(this.selectedDrive);
      if (auth.length > 0) {
        const cfg = new PlayerConfig();
        cfg.headers = { 'Authorization': auth };
        vod.playerCfg = cfg.stringify();
      }
    }
    vodDataStore.insertVodRecord('_drive', vod);
    router.pushUrl({
      url: 'pages/Play',
      params: {
        sourceKey: '_drive',
        vodId: fileUrl,
        vodName: item.name,
        playFlag: 'drive',
        playIndex: '0',
        playUrl: fileUrl,
        rawUrl: fileUrl,
        episodeName: item.name,
        playerCfg: vod.playerCfg || '',
        episodesJson: JSON.stringify(vod.seriesMap['drive'])
      }
    });
  }

  async pickLocalVideo(): Promise<void> {
    try {
      const docPicker = new picker.DocumentViewPicker();
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      const uris: string[] = await docPicker.select(opts);
      if (uris.length === 0 || uris[0].length === 0) {
        return;
      }
      const fileUrl = uris[0];
      const parts = decodeURIComponent(fileUrl).split('/');
      const name = parts.length > 0 && parts[parts.length - 1].length > 0 ? parts[parts.length - 1] : '本地视频';
      const vod: VodInfo = {
        id: fileUrl,
        name,
        seriesFlags: [{ name: 'local' }],
        seriesMap: { local: [{ name, url: fileUrl }] },
        playFlag: 'local',
        playIndex: 0,
        playGroup: 0,
        playGroupCount: 1,
        playNote: name,
        rawUrl: fileUrl,
        last: fileUrl,
        sourceKey: '_drive'
      };
      vodDataStore.insertVodRecord('_drive', vod);
      router.pushUrl({
        url: 'pages/Play',
        params: {
          sourceKey: '_drive',
          vodId: fileUrl,
          vodName: name,
          playFlag: 'local',
          playIndex: '0',
          playUrl: fileUrl,
          rawUrl: fileUrl,
          episodeName: name,
          episodesJson: JSON.stringify(vod.seriesMap['local'])
        }
      });
    } catch (error) {
      promptAction.showToast({ message: `选择失败：${errorMessage(error)}` });
    }
  }

  driveIcon(type: number): Resource {
    if (type === DriveType.LOCAL) {
      return $r('app.media.icon_sdcard');
    }
    if (type === DriveType.ALISTWEB) {
      return $r('app.media.icon_alist');
    }
    return $r('app.media.icon_drive');
  }

  @Builder
  toolbarBtn(icon: Resource, active: boolean, onTap: () => void) {
    Row() {
      Image(icon).width(20).height(20).fillColor('#FFFFFF')
    }
    .width(38).height(34).justifyContent(FlexAlign.Center)
    .backgroundColor(active ? this.theme().primary70 : '#803D3D3D')
    .borderRadius(8)
    .border(active ? { width: 1.5, color: '#FFFFFF' } : { width: 0 })
    .onClick(() => onTap())
  }

  build() {
    Stack() {
      AppBackdrop()

      Column() {
        // --- Exact Android `activity_drive.xml` Top Bar ---
        Row({ space: 8 }) {
          Row() {
            Image($r('app.media.v_back')).width(18).height(18).fillColor('#FFFFFF')
          }
          .width(34).height(34).justifyContent(FlexAlign.Center)
          .backgroundColor('#55000000').borderRadius(17)
          .onClick(() => {
            if (this.selectedDrive !== null) {
              this.goUp();
            } else {
              router.back();
            }
          })

          Row().width(4).height(24).backgroundColor(this.theme().primary).borderRadius(2)
          Text(this.selectedDrive !== null ? `${this.selectedDrive.name}  ${this.currentPath}` : this.labels().title)
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)

          if (this.selectedDrive !== null) {
            this.toolbarBtn($r('app.media.icon_home'), false, () => {
              this.selectedDrive = null;
              this.items = [];
              this.allItems = [];
            })
            this.toolbarBtn($r('app.media.icon_sort'), false, async () => {
              this.sortType = (this.sortType + 1) % 4;
              await settingsStore.put(HawkConfig.STORAGE_DRIVE_SORT, this.sortType);
              this.allItems = driveService.sortItems(this.allItems, this.sortType);
              this.applySearchFilter();
              promptAction.showToast({ message: `已切换排序方式 (${this.sortType + 1}/4)` });
            })
          }
          this.toolbarBtn($r('app.media.icon_film'), false, () => this.pickLocalVideo())
          this.toolbarBtn($r('app.media.icon_circle_plus'), false, () => this.openAddModal())
          this.toolbarBtn($r('app.media.icon_trash_solid'), this.deleteMode, () => this.deleteMode = !this.deleteMode)
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 14, bottom: 8 })
        .alignItems(VerticalAlign.Center)

        if (this.selectedDrive !== null) {
          Row({ space: 8 }) {
            TextInput({ text: this.searchKeyword, placeholder: '过滤当前目录文件名...' })
              .height(34).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
              .backgroundColor('#66000000').borderRadius(8)
              .onChange((v: string) => {
                this.searchKeyword = v;
                this.applySearchFilter();
              })
            if (this.statusText.length > 0) {
              Text(this.statusText).fontSize(12).fontColor('#CCFFFFFF')
            }
          }
          .width('100%').padding({ left: 24, right: 24, bottom: 8 })
        }

        // --- Full-width Android Drive / File Grid (`mGridView`) ---
        if (this.selectedDrive === null) {
          if (this.drives.length === 0) {
            Column({ space: 10 }) {
              Image($r('app.media.icon_drive')).width(52).height(52).fillColor('#80FFFFFF')
              Text('暂无挂载网盘，点击右上角 + 添加 Alist / WebDAV / 本地目录，或点击影片图标直接选本地视频')
                .fontSize(14).fontColor('#CCFFFFFF').textAlign(TextAlign.Center)
            }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center).padding(24)
          } else {
            Grid() {
              ForEach(this.drives, (d: StorageDrive) => {
                GridItem() {
                  Column({ space: 8 }) {
                    Image(this.driveIcon(d.type)).width(40).height(40).fillColor('#FFFFFF')
                    Text(d.name).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(d.type === DriveType.ALISTWEB ? 'Alist' : (d.type === DriveType.WEBDAV ? 'WebDAV' : '本地目录'))
                      .fontSize(11).fontColor(this.deleteMode ? '#FCA5A5' : '#99FFFFFF')
                  }
                  .width('100%').height(114).justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
                  .padding(10)
                  .backgroundColor(this.deleteMode ? '#80601216' : '#803D3D3D')
                  .borderRadius(10)
                  .border(this.deleteMode ? { width: 1.5, color: '#EF4444' } : { width: 0 })
                  .onClick(() => this.openDrive(d))
                }
              }, (d: StorageDrive) => `${d.id}`)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr')
            .columnsGap(12).rowsGap(12)
            .width('100%').layoutWeight(1).padding({ left: 24, right: 24, top: 6, bottom: 16 })
          }
        } else {
          Grid() {
            ForEach(this.items, (item: DriveFileItem, idx: number) => {
              GridItem() {
                Row({ space: 10 }) {
                  Image(!item.isFile ? $r('app.media.icon_folder') : (driveService.isVideoFile(item) ? $r('app.media.icon_film') : $r('app.media.icon_file')))
                    .width(28).height(28).fillColor(!item.isFile ? '#FCD34D' : (driveService.isVideoFile(item) ? this.theme().primary : '#CCFFFFFF'))
                  Column({ space: 2 }) {
                    Text(item.name).fontSize(13).fontColor('#FFFFFF').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(!item.isFile ? '文件夹' : (driveService.isVideoFile(item) ? '视频' : '文件')).fontSize(11).fontColor('#99FFFFFF')
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                }
                .width('100%').height(62).padding({ left: 12, right: 12 })
                .backgroundColor('#803D3D3D').borderRadius(8)
                .alignItems(VerticalAlign.Center)
                .onClick(() => this.openFileOrDir(item))
              }
            }, (item: DriveFileItem, idx: number) => `${item.path}_${idx}`)
          }
          .columnsTemplate('1fr 1fr 1fr')
          .columnsGap(10).rowsGap(10)
          .width('100%').layoutWeight(1).padding({ left: 24, right: 24, bottom: 16 })
        }
      }
      .width('100%')
      .height('100%')

      // --- Add Drive Modal (`dialog_alistdrive` / `dialog_webdav`) ---
      if (this.addDialogVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column().width('100%').height('100%').backgroundColor('#80000000').onClick(() => this.addDialogVisible = false)
          Column({ space: 10 }) {
            Text('添加网盘 / 本地目录').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').width('100%')
            Row({ space: 8 }) {
              Button('Alist').height(32).layoutWeight(1)
                .backgroundColor(this.driveTypeInput === DriveType.ALISTWEB ? this.theme().primary : '#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.driveTypeInput = DriveType.ALISTWEB)
              Button('WebDAV').height(32).layoutWeight(1)
                .backgroundColor(this.driveTypeInput === DriveType.WEBDAV ? this.theme().primary : '#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.driveTypeInput = DriveType.WEBDAV)
              Button('本地目录').height(32).layoutWeight(1)
                .backgroundColor(this.driveTypeInput === DriveType.LOCAL ? this.theme().primary : '#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.driveTypeInput = DriveType.LOCAL)
            }.width('100%')

            TextInput({ text: this.nameInput, placeholder: this.driveTypeInput === DriveType.LOCAL ? '本地目录路径' : '名称' })
              .height(38).width('100%').fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
              .backgroundColor('#66000000').borderRadius(6)
              .onChange((v: string) => this.nameInput = v)

            if (this.driveTypeInput !== DriveType.LOCAL) {
              TextInput({ text: this.urlInput, placeholder: '服务器地址 (http(s)://...)' })
                .height(38).width('100%').fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(6)
                .onChange((v: string) => this.urlInput = v)
              Row({ space: 8 }) {
                if (this.driveTypeInput === DriveType.WEBDAV) {
                  TextInput({ text: this.usernameInput, placeholder: '用户名' })
                    .height(38).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                    .backgroundColor('#66000000').borderRadius(6)
                    .onChange((v: string) => this.usernameInput = v)
                }
                TextInput({ text: this.passwordInput, placeholder: '密码 (可选)' })
                  .height(38).layoutWeight(1).fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                  .backgroundColor('#66000000').borderRadius(6)
                  .onChange((v: string) => this.passwordInput = v)
              }.width('100%')
              TextInput({ text: this.initPathInput, placeholder: '初始路径 (默认 /)' })
                .height(38).width('100%').fontSize(13).fontColor('#FFFFFF').placeholderColor('#80FFFFFF')
                .backgroundColor('#66000000').borderRadius(6)
                .onChange((v: string) => this.initPathInput = v)
            }

            Row({ space: 10 }) {
              Button('取消').height(36).layoutWeight(1).backgroundColor('#803D3D3D').fontColor('#FFFFFF')
                .onClick(() => this.addDialogVisible = false)
              Button('保存').height(36).layoutWeight(1).backgroundColor(this.theme().primary).fontColor('#FFFFFF')
                .onClick(() => this.saveDrive())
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
