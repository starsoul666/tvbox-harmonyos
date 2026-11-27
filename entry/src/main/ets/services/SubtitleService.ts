import fs from '@ohos.file.fs';
import util from '@ohos.util';
import { HttpClient } from './HttpClient';
import { errorMessage } from '../utils/ErrorUtil';

export interface SubtitleCue {
  startMs: number;
  endMs: number;
  text: string;
}

export interface OnlineSubtitleItem {
  title: string;
  url: string;
  lang: string;
}

export class SubtitleService {
  private readonly httpClient: HttpClient = new HttpClient();
  private readonly subtitleCache: Map<string, SubtitleCue[]> = new Map();

  /**
   * Loads subtitle cues from HTTP(S) URL, local `file://` path, or raw text.
   * Supports UTF-8 (with BOM), UTF-16LE/BE, and GB18030/GBK auto-detection,
   * and parses SRT, WebVTT, ASS/SSA, and TTML formats.
   */
  async load(source: string): Promise<SubtitleCue[]> {
    const trimmed = source.trim();
    if (trimmed.length === 0) {
      return [];
    }
    const cached = this.subtitleCache.get(trimmed);
    if (cached !== undefined) {
      return cached;
    }
    let content = '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      try {
        const headers: Record<string, string> = {};
        if (trimmed.includes('assrt.net')) {
          headers['Referer'] = 'https://secure.assrt.net/';
        } else if (trimmed.includes('aliyundrive')) {
          headers['Referer'] = 'https://www.aliyundrive.com/';
        }
        const buf = await this.httpClient.getArrayBuffer(trimmed, headers);
        content = this.decodeBytes(new Uint8Array(buf));
      } catch (error) {
        throw new Error(`Subtitle fetch failed: ${errorMessage(error as Error)}`);
      }
    } else if (trimmed.startsWith('file://')) {
      const path = trimmed.substring(7);
      try {
        const stat = fs.statSync(path);
        const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
        try {
          const buf = new ArrayBuffer(stat.size);
          fs.readSync(file.fd, buf);
          content = this.decodeBytes(new Uint8Array(buf));
        } finally {
          fs.closeSync(file);
        }
      } catch (error) {
        throw new Error(`Local subtitle read failed: ${errorMessage(error as Error)}`);
      }
    } else {
      content = trimmed;
    }
    const cues = this.parse(content);
    if (cues.length > 0 && (trimmed.startsWith('http') || trimmed.startsWith('file://'))) {
      this.subtitleCache.set(trimmed, cues);
    }
    return cues;
  }

  /** Android `SearchSubtitleDialog` / `SubtitleViewModel` online search via assrt.net. */
  async searchOnline(keyword: string): Promise<OnlineSubtitleItem[]> {
    const q = keyword.trim();
    if (q.length === 0) {
      return [];
    }
    try {
      const url = `https://secure.assrt.net/sub/?searchword=${encodeURIComponent(q)}&sort=rank&no_muxer=1`;
      const html = await this.httpClient.getText(url, { 'Referer': 'https://secure.assrt.net/' });
      const items: OnlineSubtitleItem[] = [];
      const regex = /<a[^>]+class="introtitle"[^>]+href="([^"]+)"[^>]*title="([^"]*)"/gi;
      let match: RegExpExecArray | null;
      while ((match = regex.exec(html)) !== null) {
        const href = match[1].startsWith('http') ? match[1] : `https://secure.assrt.net${match[1]}`;
        const title = match[2].replace(/<[^>]+>/g, '').trim();
        if (title.length > 0) {
          items.push({ title, url: href, lang: 'assrt' });
        }
        if (items.length >= 20) {
          break;
        }
      }
      return items;
    } catch (_error) {
      return [];
    }
  }

  async resolveAssrtDownloadUrl(detailUrl: string): Promise<string> {
    const html = await this.httpClient.getText(detailUrl, { 'Referer': 'https://secure.assrt.net/' });
    const direct = /href="(\/download\/[^"]+)"/i.exec(html);
    if (direct && direct[1]) {
      return `https://secure.assrt.net${direct[1]}`;
    }
    const fileMatch = /onthefly\('([^']+)'\)/i.exec(html);
    if (fileMatch && fileMatch[1]) {
      return fileMatch[1].startsWith('http') ? fileMatch[1] : `https://secure.assrt.net${fileMatch[1]}`;
    }
    return '';
  }

  /** Strips BOM and auto-detects UTF-16 / UTF-8 / GB18030. */
  private decodeBytes(bytes: Uint8Array): string {
    if (bytes.length === 0) {
      return '';
    }
    if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
      return util.TextDecoder.create('utf-16le').decodeWithStream(bytes.slice(2));
    }
    if (bytes.length >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
      return util.TextDecoder.create('utf-16be').decodeWithStream(bytes.slice(2));
    }
    let slice = bytes;
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      slice = bytes.slice(3);
    }
    const utf8 = util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeWithStream(slice);
    // If UTF-8 produced replacement characters, retry with GB18030 (common for Chinese SRT/ASS).
    if (utf8.includes('\uFFFD')) {
      try {
        return util.TextDecoder.create('gb18030').decodeWithStream(slice);
      } catch (_error) {
        return utf8;
      }
    }
    return utf8;
  }

  /** Auto-detect format (VTT / ASS / TTML / SRT) and parse into sorted SubtitleCue[]. */
  parse(content: string): SubtitleCue[] {
    const trimmed = content.replace(/^\uFEFF/, '').trim();
    if (trimmed.length === 0) {
      return [];
    }
    if (trimmed.startsWith('WEBVTT')) {
      return this.parseVtt(trimmed);
    }
    if (trimmed.includes('[Script Info]') || trimmed.includes('[Events]') || trimmed.includes('Dialogue:')) {
      return this.parseAss(trimmed);
    }
    if (trimmed.startsWith('<?xml') || trimmed.includes('<tt ') || trimmed.includes('<tt>')) {
      return this.parseTtml(trimmed);
    }
    return this.parseSrt(trimmed);
  }

  parseSrt(content: string): SubtitleCue[] {
    const cues: SubtitleCue[] = [];
    const blocks = content.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split(/\n\s*\n/);
    for (const block of blocks) {
      const lines = block.trim().split('\n');
      if (lines.length < 2) {
        continue;
      }
      const timeLineIdx = lines[0].includes('-->') ? 0 : 1;
      if (timeLineIdx >= lines.length || !lines[timeLineIdx].includes('-->')) {
        continue;
      }
      const times = this.parseTimeLine(lines[timeLineIdx], ',');
      if (times === undefined) {
        continue;
      }
      const text = this.cleanSubtitleText(lines.slice(timeLineIdx + 1).join('\n'));
      if (text.length > 0) {
        cues.push({ startMs: times[0], endMs: times[1], text });
      }
    }
    cues.sort((a: SubtitleCue, b: SubtitleCue) => a.startMs - b.startMs);
    return cues;
  }

  parseVtt(content: string): SubtitleCue[] {
    const cues: SubtitleCue[] = [];
    const blocks = content.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split(/\n\s*\n/);
    for (const block of blocks) {
      const trimmed = block.trim();
      if (trimmed.startsWith('WEBVTT') || trimmed.startsWith('NOTE') || trimmed.length === 0) {
        continue;
      }
      const lines = trimmed.split('\n');
      let timeLineIdx = 0;
      if (!lines[0].includes('-->')) {
        timeLineIdx = 1;
      }
      if (timeLineIdx >= lines.length || !lines[timeLineIdx].includes('-->')) {
        continue;
      }
      const times = this.parseTimeLine(lines[timeLineIdx], '.');
      if (times === undefined) {
        continue;
      }
      const text = this.cleanSubtitleText(lines.slice(timeLineIdx + 1).join('\n'));
      if (text.length > 0) {
        cues.push({ startMs: times[0], endMs: times[1], text });
      }
    }
    cues.sort((a: SubtitleCue, b: SubtitleCue) => a.startMs - b.startMs);
    return cues;
  }

  /** Parses ASS / SSA `[Events]` Dialogue lines (Android `FormatASS`). */
  parseAss(content: string): SubtitleCue[] {
    const cues: SubtitleCue[] = [];
    const lines = content.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
    let startIdx = 1;
    let endIdx = 2;
    let textIdx = 9;
    let inEvents = false;
    for (const rawLine of lines) {
      const line = rawLine.trim();
      if (line.toLowerCase() === '[events]') {
        inEvents = true;
        continue;
      }
      if (line.startsWith('[') && line.endsWith(']') && line.toLowerCase() !== '[events]') {
        inEvents = false;
        continue;
      }
      if (inEvents && line.startsWith('Format:')) {
        const cols = line.substring(7).split(',').map((c: string) => c.trim().toLowerCase());
        const s = cols.indexOf('start');
        const e = cols.indexOf('end');
        const t = cols.indexOf('text');
        if (s >= 0) {
          startIdx = s;
        }
        if (e >= 0) {
          endIdx = e;
        }
        if (t >= 0) {
          textIdx = t;
        }
        continue;
      }
      if (!line.startsWith('Dialogue:')) {
        continue;
      }
      const body = line.substring(9).trim();
      const parts = this.splitWithRemainder(body, ',', textIdx);
      if (parts.length <= textIdx) {
        continue;
      }
      const startMs = this.parseAssTimestamp(parts[startIdx].trim());
      const endMs = this.parseAssTimestamp(parts[endIdx].trim());
      if (startMs === undefined || endMs === undefined) {
        continue;
      }
      const text = this.cleanSubtitleText(parts[textIdx]);
      if (text.length > 0) {
        cues.push({ startMs, endMs, text });
      }
    }
    cues.sort((a: SubtitleCue, b: SubtitleCue) => a.startMs - b.startMs);
    return cues;
  }

  /** Parses TTML `<p begin="..." end="...">...</p>` (Android `FormatTTML`). */
  parseTtml(content: string): SubtitleCue[] {
    const cues: SubtitleCue[] = [];
    const regex = /<p\b[^>]*begin="([^"]+)"[^>]*end="([^"]+)"[^>]*>([\s\S]*?)<\/p>/gi;
    let match: RegExpExecArray | null;
    while ((match = regex.exec(content)) !== null) {
      const startMs = this.parseFlexibleTimestamp(match[1].trim());
      const endMs = this.parseFlexibleTimestamp(match[2].trim());
      if (startMs === undefined || endMs === undefined) {
        continue;
      }
      const text = this.cleanSubtitleText(match[3].replace(/<br\s*\/?>/gi, '\n'));
      if (text.length > 0) {
        cues.push({ startMs, endMs, text });
      }
    }
    cues.sort((a: SubtitleCue, b: SubtitleCue) => a.startMs - b.startMs);
    return cues;
  }

  private cleanSubtitleText(raw: string): string {
    return raw
      .replace(/\{[^}]*\}/g, '')
      .replace(/\\N/g, '\n')
      .replace(/\\n/g, '\n')
      .replace(/\\h/g, ' ')
      .replace(/<[^>]+>/g, '')
      .trim();
  }

  private splitWithRemainder(input: string, sep: string, maxPartsBeforeRemainder: number): string[] {
    const result: string[] = [];
    let pos = 0;
    for (let i = 0; i < maxPartsBeforeRemainder; i++) {
      const idx = input.indexOf(sep, pos);
      if (idx === -1) {
        result.push(input.substring(pos));
        return result;
      }
      result.push(input.substring(pos, idx));
      pos = idx + sep.length;
    }
    result.push(input.substring(pos));
    return result;
  }

  private parseAssTimestamp(ts: string): number | undefined {
    // ASS format: H:MM:SS.cc (centiseconds)
    const parts = ts.split('.');
    const base = parts[0].split(':');
    if (base.length !== 3) {
      return undefined;
    }
    const h = Number(base[0]);
    const m = Number(base[1]);
    const s = Number(base[2]);
    const cs = parts.length > 1 ? Number(parts[1].substring(0, 2)) : 0;
    if (!Number.isFinite(h) || !Number.isFinite(m) || !Number.isFinite(s) || !Number.isFinite(cs)) {
      return undefined;
    }
    return (h * 3600 + m * 60 + s) * 1000 + cs * 10;
  }

  private parseFlexibleTimestamp(ts: string): number | undefined {
    if (ts.endsWith('s')) {
      const sec = Number(ts.substring(0, ts.length - 1));
      return Number.isFinite(sec) ? Math.round(sec * 1000) : undefined;
    }
    return this.parseTimestamp(ts, ts.includes(',') ? ',' : '.');
  }

  private parseTimeLine(line: string, msSeparator: string): [number, number] | undefined {
    const parts = line.split('-->');
    if (parts.length !== 2) {
      return undefined;
    }
    const leftRaw = parts[0].trim();
    const rightRaw = parts[1].trim().split(/\s/)[0];
    const start = this.parseTimestamp(leftRaw, leftRaw.includes(',') ? ',' : msSeparator);
    const end = this.parseTimestamp(rightRaw, rightRaw.includes(',') ? ',' : msSeparator);
    if (start === undefined || end === undefined) {
      return undefined;
    }
    return [start, end];
  }

  private parseTimestamp(ts: string, msSeparator: string): number | undefined {
    const parts = ts.split(msSeparator);
    const timePart = parts[0];
    let msPart = parts.length > 1 ? parts[1] : '0';
    if (msPart.length === 2) {
      msPart = `${msPart}0`;
    } else if (msPart.length === 1) {
      msPart = `${msPart}00`;
    } else if (msPart.length > 3) {
      msPart = msPart.substring(0, 3);
    }
    const timeSegments = timePart.split(':');
    let hours = 0;
    let minutes = 0;
    let seconds = 0;
    if (timeSegments.length === 3) {
      hours = Number(timeSegments[0]);
      minutes = Number(timeSegments[1]);
      seconds = Number(timeSegments[2]);
    } else if (timeSegments.length === 2) {
      minutes = Number(timeSegments[0]);
      seconds = Number(timeSegments[1]);
    } else {
      seconds = Number(timeSegments[0]);
    }
    const ms = Number(msPart);
    if (!Number.isFinite(hours) || !Number.isFinite(minutes) || !Number.isFinite(seconds) || !Number.isFinite(ms)) {
      return undefined;
    }
    return (hours * 3600 + minutes * 60 + seconds) * 1000 + ms;
  }
}

export const subtitleService = new SubtitleService();
