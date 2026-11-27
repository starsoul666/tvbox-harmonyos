import preferences from '@ohos.data.preferences';
import fs from '@ohos.file.fs';
import common from '@ohos.app.ability.common';
import { AndroidCompatibleDefaults } from '../constants/AppDefaults';
import { HawkConfig } from '../constants/HawkConfig';

interface BackupBundle {
  version: number;
  timestamp: number;
  settings: Record<string, preferences.ValueType>;
  vodRecord: string;
  vodCollect: string;
  searchHistory: string;
  storageDrive?: string;
  appLaunchItems?: string;
}

export class SettingsStore {
  private static readonly storeName: string = 'tvbox_hawk_compatible_settings';
  private pref?: preferences.Preferences;
  private context?: common.Context;

  async init(context: common.Context): Promise<void> {
    this.context = context;
    if (this.pref) {
      return;
    }
    this.pref = await preferences.getPreferences(context, SettingsStore.storeName);
    await this.ensureDefaults();
  }

  async ensureDefaults(): Promise<void> {
    if (!this.pref) {
      return;
    }
    for (const item of AndroidCompatibleDefaults) {
      if (!(await this.pref.has(item.key))) {
        await this.pref.put(item.key, item.value);
      }
    }
    await this.pref.flush();
  }

  async get<T>(key: string, fallback: T): Promise<T> {
    if (!this.pref) {
      return fallback;
    }
    return await this.pref.get(key, fallback as preferences.ValueType) as T;
  }

  getSync<T>(key: string, fallback: T): T {
    if (!this.pref) {
      return fallback;
    }
    return this.pref.getSync(key, fallback as preferences.ValueType) as T;
  }

  isReady(): boolean {
    return this.pref !== undefined;
  }

  async put(key: string, value: preferences.ValueType): Promise<void> {
    if (!this.pref) {
      return;
    }
    await this.pref.put(key, value);
    await this.pref.flush();
  }

  getFilesDir(): string {
    return this.context?.filesDir || '';
  }

  async clearAll(): Promise<void> {
    if (!this.pref) {
      return;
    }
    await this.pref.clear();
    await this.pref.flush();
    await this.ensureDefaults();
  }

  private backupDir(): string {
    const base = this.getFilesDir();
    return base ? `${base}/backup` : '';
  }

  async createBackup(): Promise<string> {
    const dir = this.backupDir();
    if (!dir || !this.pref) {
      return '';
    }
    try {
      fs.mkdirSync(dir);
    } catch (_error) {
      // Directory may already exist.
    }
    const settings: Record<string, preferences.ValueType> = {};
    const allKeys = await this.pref.getAll() as Record<string, preferences.ValueType>;
    const keys = Object.keys(allKeys);
    for (const key of keys) {
      settings[key] = allKeys[key];
    }
    const bundle: BackupBundle = {
      version: 2,
      timestamp: Date.now(),
      settings,
      vodRecord: this.readRawFile('vodRecord.json'),
      vodCollect: this.readRawFile('vodCollect.json'),
      searchHistory: this.readRawFile('searchHistory.json'),
      storageDrive: this.readRawFile('storageDrive.json'),
      appLaunchItems: this.readRawFile('appLaunchItems.json')
    };
    const fileName = `backup_${bundle.timestamp}.json`;
    const filePath = `${dir}/${fileName}`;
    try {
      const file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(bundle));
      } finally {
        fs.closeSync(file);
      }
    } catch (_error) {
      return '';
    }
    // Android `BackupDialog`: keep at most 10 backups.
    const allBackups = this.listBackups();
    for (let i = 10; i < allBackups.length; i++) {
      this.deleteBackup(allBackups[i]);
    }
    return fileName;
  }

  async restoreBackup(fileName: string): Promise<boolean> {
    const dir = this.backupDir();
    if (!dir || !this.pref) {
      return false;
    }
    const filePath = `${dir}/${fileName}`;
    let content: string;
    try {
      content = fs.readTextSync(filePath);
    } catch (_error) {
      return false;
    }
    let bundle: BackupBundle;
    try {
      bundle = JSON.parse(content) as BackupBundle;
    } catch (_error) {
      return false;
    }
    if (!bundle.settings) {
      return false;
    }
    await this.pref.clear();
    const keys = Object.keys(bundle.settings);
    for (const key of keys) {
      await this.pref.put(key, bundle.settings[key]);
    }
    await this.pref.flush();
    if (bundle.vodRecord !== undefined && bundle.vodRecord.length > 0) {
      this.writeRawFile('vodRecord.json', bundle.vodRecord);
    }
    if (bundle.vodCollect !== undefined && bundle.vodCollect.length > 0) {
      this.writeRawFile('vodCollect.json', bundle.vodCollect);
    }
    if (bundle.searchHistory !== undefined && bundle.searchHistory.length > 0) {
      this.writeRawFile('searchHistory.json', bundle.searchHistory);
    }
    if (bundle.storageDrive !== undefined && bundle.storageDrive.length > 0) {
      this.writeRawFile('storageDrive.json', bundle.storageDrive);
    }
    if (bundle.appLaunchItems !== undefined && bundle.appLaunchItems.length > 0) {
      this.writeRawFile('appLaunchItems.json', bundle.appLaunchItems);
    }
    return true;
  }

  /** Deletes persisted app data files (drives, apps, config caches, wallpaper) during full reset. */
  clearAllAppFiles(): void {
    const filesDir = this.getFilesDir();
    if (!filesDir) {
      return;
    }
    const namedFiles: string[] = [
      'vodRecord.json',
      'vodCollect.json',
      'searchHistory.json',
      'storageDrive.json',
      'appLaunchItems.json',
      'wp'
    ];
    for (const name of namedFiles) {
      try {
        fs.unlinkSync(`${filesDir}/${name}`);
      } catch (_error) {
      }
    }
    // Also clean MD5-named config cache files.
    try {
      const entries = fs.listFileSync(filesDir);
      for (const entry of entries) {
        if (/^[a-f0-9]{32}$/i.test(entry)) {
          try {
            fs.unlinkSync(`${filesDir}/${entry}`);
          } catch (_error) {
          }
        }
      }
    } catch (_error) {
    }
  }

  listBackups(): string[] {
    const dir = this.backupDir();
    if (!dir) {
      return [];
    }
    let entries: string[] = [];
    try {
      entries = fs.listFileSync(dir);
    } catch (_error) {
      return [];
    }
    return entries
      .filter((name: string) => name.startsWith('backup_') && name.endsWith('.json'))
      .sort((a: string, b: string) => b.localeCompare(a));
  }

  deleteBackup(fileName: string): void {
    const dir = this.backupDir();
    if (!dir) {
      return;
    }
    try {
      fs.unlinkSync(`${dir}/${fileName}`);
    } catch (_error) {
    }
  }

  private readRawFile(name: string): string {
    const path = this.filePath(name);
    if (!path) {
      return '';
    }
    try {
      return fs.readTextSync(path);
    } catch (_error) {
      return '';
    }
  }

  private writeRawFile(name: string, content: string): void {
    const path = this.filePath(name);
    if (!path) {
      return;
    }
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, content);
      } finally {
        fs.closeSync(file);
      }
    } catch (_error) {
    }
  }

  private filePath(name: string): string {
    const filesDir = this.getFilesDir();
    return filesDir ? `${filesDir}/${name}` : '';
  }
}

export const settingsStore = new SettingsStore();
