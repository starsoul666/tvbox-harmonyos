import fs from '@ohos.file.fs';
import { HttpClient } from './HttpClient';
import { errorMessage } from '../utils/ErrorUtil';

export interface DanmuItem {
  /** Appearance time in milliseconds from video start. */
  timeMs: number;
  /** 1=scroll RL, 4=bottom fixed, 5=top fixed. */
  type: number;
  /** Font size in px (pre-scale). */
  size: number;
  /** RGB color as 0xRRGGBB. */
  color: number;
  /** Comment text. */
  text: string;
}

export interface DanmuConfig {
  open: boolean;
  maxLine: number;
  speed: number;
  alpha: number;
  sizeScale: number;
  randomColor: boolean;
}

export class DanmuService {
  private readonly httpClient: HttpClient = new HttpClient();

  /**
   * Loads Bilibili XML danmaku from HTTP(S) URL, local `file://` path, or raw XML string.
   */
  async load(source: string): Promise<DanmuItem[]> {
    const trimmed = source.trim();
    if (trimmed.length === 0) {
      return [];
    }
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      try {
        const xml = await this.httpClient.getText(trimmed);
        return this.parseXml(xml);
      } catch (error) {
        throw new Error(`Danmu fetch failed: ${errorMessage(error as Error)}`);
      }
    }
    if (trimmed.startsWith('file://')) {
      try {
        const xml = fs.readTextSync(trimmed.substring(7));
        return this.parseXml(xml);
      } catch (error) {
        throw new Error(`Local danmu read failed: ${errorMessage(error as Error)}`);
      }
    }
    if (trimmed.startsWith('<?xml') || trimmed.startsWith('<i')) {
      return this.parseXml(trimmed);
    }
    return [];
  }

  /** Parses Bilibili danmaku XML including CDATA content. */
  parseXml(xml: string): DanmuItem[] {
    const items: DanmuItem[] = [];
    const regex = /<d\s+[^>]*p="([^"]*)"[^>]*>([\s\S]*?)<\/d>/g;
    let match: RegExpExecArray | null;
    while ((match = regex.exec(xml)) !== null) {
      const params = match[1].split(',');
      if (params.length < 4) {
        continue;
      }
      const timeSec = Number(params[0]);
      const type = Number(params[1]);
      const size = Number(params[2]);
      const color = Number(params[3]) & 0x00FFFFFF;
      let rawText = match[2].trim();
      if (rawText.startsWith('<![CDATA[') && rawText.endsWith(']]>')) {
        rawText = rawText.substring(9, rawText.length - 3);
      }
      const text = this.decodeXmlEntities(rawText).trim();
      if (!Number.isFinite(timeSec) || text.length === 0) {
        continue;
      }
      items.push({
        timeMs: Math.round(timeSec * 1000),
        type: Number.isFinite(type) ? type : 1,
        size: Number.isFinite(size) ? size : 25,
        color: Number.isFinite(color) ? color : 0xFFFFFF,
        text
      });
    }
    items.sort((a: DanmuItem, b: DanmuItem) => a.timeMs - b.timeMs);
    return items;
  }

  private decodeXmlEntities(text: string): string {
    return text
      .replace(/&amp;/g, '&')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"')
      .replace(/&apos;/g, '\'');
  }
}

export const danmuService = new DanmuService();
