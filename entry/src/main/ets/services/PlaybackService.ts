import util from '@ohos.util';
import { HawkConfig } from '../constants/HawkConfig';
import { ParseBean, SourceBean } from '../models/TvBoxModels';
import { asArray, asRecord, safeString } from '../utils/JsonUtil';
import { apiConfigService } from './ApiConfigService';
import { HttpClient, HttpHeaders } from './HttpClient';
import { jsSpiderService } from './JsSpiderService';
import { localServerService } from './LocalServerService';
import { m3u8Purifier } from './M3U8Purifier';
import { settingsStore } from './SettingsStore';

export interface PlaybackResolveResult {
  url: string;
  parseName: string;
  status: string;
  warning?: string;
  headers?: HttpHeaders;
  /** When set, Play.ets loads this URL inside `WebSniffer` to capture the real video URL. */
  sniffUrl?: string;
  sniffHeaders?: HttpHeaders;
  /** Bilibili XML danmu URL or raw XML, from the source's `danmaku` field. */
  danmu?: string;
  /** Subtitle URL or raw SRT/VTT, from the source's `subt` or `subs` field. */
  subt?: string;
}

export class PlaybackService {
  private readonly httpClient: HttpClient = new HttpClient();
  private readonly fixedExtCache: Record<string, string> = {};

  async resolve(sourceKey: string, playFlag: string, rawUrl: string, selectedParseName: string = ''): Promise<PlaybackResolveResult> {
    const source = apiConfigService.state.sourceBeanList[sourceKey];
    if (source === undefined) {
      return this.directResult(rawUrl, '直接播放');
    }
    if (source.type === 0 || source.type === 1) {
      return this.resolveJsonOrXmlSource(source, playFlag, rawUrl, selectedParseName);
    }
    if (source.type === 4) {
      return this.resolveType4Source(source, playFlag, rawUrl, selectedParseName);
    }
    if (jsSpiderService.isJsSource(source)) {
      return this.resolveJsSpiderSource(source, playFlag, rawUrl, selectedParseName);
    }
    return {
      url: rawUrl,
      parseName: 'spider',
      status: 'Android DEX/JAR 爬虫无法在鸿蒙执行，暂用原始地址',
      warning: 'DEX/JAR 爬虫不支持'
    };
  }

  async resolveWithParse(parse: ParseBean, rawUrl: string, playFlag: string = ''): Promise<PlaybackResolveResult> {
    if (parse.type === 1) {
      return this.postProcessPlayback(await this.resolveJsonParse(parse, rawUrl));
    }
    if (parse.type === 0) {
      return {
        url: '',
        sniffUrl: `${parse.url}${rawUrl}`,
        sniffHeaders: this.parseExtHeaders(parse.ext),
        parseName: parse.name,
        status: `WebView 嗅探中：${parse.name}`
      };
    }
    if (parse.type === 4) {
      return this.resolveSuperParse(rawUrl, playFlag);
    }
    return {
      url: rawUrl,
      parseName: parse.name,
      status: `${parse.name} 类型 ${parse.type} 尚未迁移，暂用原始地址`,
      warning: `解析类型 ${parse.type} 待迁移`
    };
  }

  /**
   * Mirrors Android `SuperParse` + `JsonParallel`:
   * 1. Filters parses by `ext.flag` (if present).
   * 2. Concurrently races all matching Type-1 JSON parses; first valid video wins.
   * 3. Falls back to the first matching Type-0 WebView sniffer parse.
   */
  private async resolveSuperParse(rawUrl: string, playFlag: string): Promise<PlaybackResolveResult> {
    const allParses = apiConfigService.state.parseBeanList.filter((p: ParseBean) => p.type === 0 || p.type === 1);
    const matched = allParses.filter((p: ParseBean) => this.parseMatchesFlag(p, playFlag));
    const candidates = matched.length > 0 ? matched : allParses;
    const jsonParses = candidates.filter((p: ParseBean) => p.type === 1);
    const webParses = candidates.filter((p: ParseBean) => p.type === 0);

    if (jsonParses.length > 0) {
      const winner = await this.raceJsonParses(jsonParses, rawUrl);
      if (winner !== undefined) {
        return this.postProcessPlayback(winner);
      }
    }
    if (webParses.length > 0) {
      const firstWeb = webParses[0];
      return {
        url: '',
        sniffUrl: `${firstWeb.url}${rawUrl}`,
        sniffHeaders: this.parseExtHeaders(firstWeb.ext),
        parseName: `超级解析(${firstWeb.name})`,
        status: `超级解析嗅探中：${firstWeb.name}`
      };
    }
    return {
      url: '',
      sniffUrl: rawUrl,
      sniffHeaders: {},
      parseName: '超级解析',
      status: '超级解析网页嗅探中'
    };
  }

  private parseMatchesFlag(parse: ParseBean, playFlag: string): boolean {
    if (playFlag.length === 0 || parse.ext.length === 0) {
      return true;
    }
    try {
      const extObj = asRecord(JSON.parse(parse.ext));
      const flags = asArray(extObj['flag']).map((item) => String(item).toLowerCase());
      if (flags.length === 0) {
        return true;
      }
      const target = playFlag.toLowerCase();
      return flags.some((f: string) => target.includes(f) || f.includes(target));
    } catch (_error) {
      return true;
    }
  }

  private async raceJsonParses(parses: ParseBean[], rawUrl: string): Promise<PlaybackResolveResult | undefined> {
    const limited = parses.slice(0, 6);
    return new Promise<PlaybackResolveResult | undefined>((resolve) => {
      let settled = false;
      let remaining = limited.length;
      for (const parse of limited) {
        this.resolveJsonParse(parse, rawUrl).then((res: PlaybackResolveResult) => {
          if (!settled && res.url.length > 0) {
            settled = true;
            resolve(res);
          }
        }).catch(() => {
        }).finally(() => {
          remaining--;
          if (!settled && remaining <= 0) {
            resolve(undefined);
          }
        });
      }
    });
  }

  /**
   * Handles Base64 inline DASH manifests (`data:application/dash+xml;base64,...`)
   * and M3U8 ad-segment purification (`VIDEO_PURIFY`) via `localServerService`.
   */
  async postProcessPlayback(result: PlaybackResolveResult): Promise<PlaybackResolveResult> {
    if (result.url.length === 0 || !localServerService.isRunning()) {
      return result;
    }
    // Inline Base64 DASH manifest
    if (result.url.startsWith('data:application/dash+xml;base64,')) {
      try {
        const b64 = result.url.substring('data:application/dash+xml;base64,'.length);
        const bytes = new util.Base64Helper().decodeSync(b64.replace(/[\r\n\s]+/g, ''));
        const xml = util.TextDecoder.create('utf-8').decodeWithStream(bytes);
        result.url = localServerService.setDashData(xml);
        result.status = `${result.status} (DASH代理)`;
      } catch (_error) {
      }
      return result;
    }
    // M3U8 ad purification
    const purifyEnabled = settingsStore.isReady()
      ? settingsStore.getSync<boolean>(HawkConfig.VIDEO_PURIFY, true)
      : true;
    if (purifyEnabled && result.url.toLowerCase().includes('.m3u8')) {
      try {
        const cleanM3u8 = await m3u8Purifier.purify(result.url, result.headers || {});
        if (cleanM3u8.length > 0 && cleanM3u8.includes('#EXTM3U')) {
          result.url = localServerService.setM3u8Content(cleanM3u8);
          result.status = `${result.status} (已去广告)`;
        }
      } catch (_error) {
      }
    }
    return result;
  }

  private async resolveJsonOrXmlSource(source: SourceBean, playFlag: string, rawUrl: string, selectedParseName: string): Promise<PlaybackResolveResult> {
    const sitePlayUrl = source.playerUrl.trim();
    if (sitePlayUrl.length === 0 && this.isDirectVideo(rawUrl)) {
      return this.postProcessPlayback(this.directResult(rawUrl, '直连视频地址'));
    }

    const selectedParse = this.findParse(selectedParseName);
    if (selectedParse !== undefined) {
      return this.resolveWithParse(selectedParse, rawUrl, playFlag);
    }

    const siteParse = this.parseFromSitePlayUrl(sitePlayUrl);
    if (siteParse !== undefined) {
      return this.resolveWithParse(siteParse, rawUrl, playFlag);
    }

    if (sitePlayUrl.length > 0) {
      return {
        url: '',
        sniffUrl: `${sitePlayUrl}${rawUrl}`,
        sniffHeaders: {},
        parseName: '站点解析',
        status: '站点 playUrl 网页嗅探中'
      };
    }

    if (apiConfigService.state.vipParseFlags.includes(playFlag) && apiConfigService.state.defaultParse !== undefined) {
      return this.resolveWithParse(apiConfigService.state.defaultParse, rawUrl, playFlag);
    }

    return {
      url: '',
      sniffUrl: rawUrl,
      sniffHeaders: {},
      parseName: '网页嗅探',
      status: '未命中直连，启动 WebView 嗅探'
    };
  }

  private async resolveType4Source(source: SourceBean, playFlag: string, rawUrl: string, selectedParseName: string): Promise<PlaybackResolveResult> {
    const extend = await this.fixExtend(source.ext);
    const response = await this.httpClient.getText(this.buildPlayApiUrl(source.api, rawUrl, playFlag, extend));
    const root = asRecord(JSON.parse(response));
    const playUrl = safeString(root, 'playUrl');
    const url = safeString(root, 'url', rawUrl);
    const parse = safeString(root, 'parse', '1') === '1';
    const jx = safeString(root, 'jx', '0') === '1';
    const warning = this.subtitleWarning(root);
    const danmu = this.extractDanmu(root);
    const subt = this.extractSubtitle(root);

    if (parse || jx) {
      const useUserParse = (playUrl.length === 0 && apiConfigService.state.vipParseFlags.includes(playFlag)) || jx;
      const result = useUserParse
        ? await this.resolveWithDefaultOrSelectedParse(url, selectedParseName)
        : await this.resolveFromPlayUrl(playUrl, url);
      return {
        url: result.url,
        sniffUrl: result.sniffUrl,
        sniffHeaders: result.sniffHeaders,
        parseName: result.parseName,
        status: `type=4 ${result.status}`,
        warning: this.joinWarning(result.warning, warning),
        headers: result.headers,
        danmu,
        subt
      };
    }

    return this.postProcessPlayback({
      url: `${playUrl}${url}`,
      parseName: 'type=4',
      status: 'type=4 播放接口直连',
      warning,
      headers: this.parsePlaybackHeaders(root),
      danmu,
      subt
    });
  }

  private async resolveJsSpiderSource(source: SourceBean, playFlag: string, rawUrl: string, selectedParseName: string): Promise<PlaybackResolveResult> {
    const response = await jsSpiderService.playerContent(source, playFlag, rawUrl, apiConfigService.state.vipParseFlags);
    if (response.trim().length === 0) {
      return this.postProcessPlayback(this.directResult(rawUrl, 'JS爬虫返回空，直连尝试'));
    }
    let root: Record<string, Object> = {};
    try {
      root = asRecord(JSON.parse(response)) as Record<string, Object>;
    } catch (_error) {
      return this.postProcessPlayback(this.directResult(response.trim(), 'JS爬虫直连'));
    }
    const playUrl = safeString(root, 'playUrl');
    let url = safeString(root, 'url');
    if (url.length === 0 && Array.isArray(root['url'])) {
      const arr = asArray(root['url']);
      if (arr.length >= 2) {
        url = String(arr[1]);
      } else if (arr.length === 1) {
        url = String(arr[0]);
      }
    }
    if (url.length === 0) {
      url = rawUrl;
    }
    const parse = safeString(root, 'parse', '0') === '1';
    const jx = safeString(root, 'jx', '0') === '1';
    const warning = this.subtitleWarning(root);
    const danmu = this.extractDanmu(root);
    const subt = this.extractSubtitle(root);
    const headers = this.parsePlaybackHeaders(root);

    if (parse || jx) {
      const useUserParse = (playUrl.length === 0 && apiConfigService.state.vipParseFlags.includes(playFlag)) || jx;
      const result = useUserParse
        ? await this.resolveWithDefaultOrSelectedParse(url, selectedParseName)
        : (playUrl.length > 0
          ? await this.resolveFromPlayUrl(playUrl, url)
          : {
              url: '',
              sniffUrl: url,
              sniffHeaders: headers,
              parseName: 'JS爬虫嗅探',
              status: 'JS爬虫启动网页嗅探'
            });
      return {
        url: result.url,
        sniffUrl: result.sniffUrl,
        sniffHeaders: result.sniffHeaders || headers,
        parseName: result.parseName,
        status: `JS爬虫 ${result.status}`,
        warning: this.joinWarning(result.warning, warning),
        headers: result.headers || headers,
        danmu,
        subt
      };
    }

    return this.postProcessPlayback({
      url: `${playUrl}${url}`,
      parseName: 'JS爬虫',
      status: 'JS爬虫解析直连',
      warning,
      headers,
      danmu,
      subt
    });
  }

  private async resolveJsonParse(parse: ParseBean, rawUrl: string): Promise<PlaybackResolveResult> {
    const response = await this.httpClient.getText(`${parse.url}${encodeURIComponent(rawUrl)}`, this.parseExtHeaders(parse.ext));
    const root = asRecord(JSON.parse(response));
    const data = asRecord(root['data']);
    let url = safeString(data, 'url', safeString(root, 'url'));
    if (url.startsWith('//')) {
      url = `http:${url}`;
    }
    if (url.length === 0) {
      throw new Error(`${parse.name} 未返回 url`);
    }

    return {
      url,
      parseName: parse.name,
      status: `解析成功：${parse.name}`,
      headers: this.parsePlaybackHeaders(root),
      danmu: this.extractDanmu(root),
      subt: this.extractSubtitle(root)
    };
  }

  private async resolveWithDefaultOrSelectedParse(rawUrl: string, selectedParseName: string): Promise<PlaybackResolveResult> {
    const selectedParse = this.findParse(selectedParseName);
    if (selectedParse !== undefined) {
      return this.resolveWithParse(selectedParse, rawUrl);
    }
    if (apiConfigService.state.defaultParse !== undefined) {
      return this.resolveWithParse(apiConfigService.state.defaultParse, rawUrl);
    }
    return {
      url: rawUrl,
      parseName: '原始地址',
      status: '缺少默认解析，暂用原始地址',
      warning: '默认解析未配置'
    };
  }

  private async resolveFromPlayUrl(playUrl: string, rawUrl: string): Promise<PlaybackResolveResult> {
    const siteParse = this.parseFromSitePlayUrl(playUrl);
    if (siteParse !== undefined) {
      return this.resolveWithParse(siteParse, rawUrl);
    }
    return {
      url: rawUrl,
      parseName: '原始地址',
      status: '播放接口未返回解析地址，暂用原始地址',
      warning: 'playUrl 为空'
    };
  }

  private buildPlayApiUrl(api: string, rawUrl: string, playFlag: string, extend: string): string {
    const delimiter = api.includes('?') ? '&' : '?';
    return `${api}${delimiter}play=${encodeURIComponent(rawUrl)}&flag=${encodeURIComponent(playFlag)}&extend=${encodeURIComponent(extend)}`;
  }

  private async fixExtend(extend: string): Promise<string> {
    if (!extend.startsWith('http')) {
      return extend;
    }
    if (extend.startsWith('http://127.0.0.1') || extend.startsWith('http://localhost')) {
      return extend;
    }
    const cached = this.fixedExtCache[extend];
    if (cached !== undefined) {
      return cached;
    }
    const response = await this.httpClient.getText(extend);
    const fixed = this.tryMinifyJson(response);
    this.fixedExtCache[extend] = fixed;
    return fixed;
  }

  private tryMinifyJson(content: string): string {
    try {
      return JSON.stringify(JSON.parse(content));
    } catch (_error) {
      return content;
    }
  }

  private parseFromSitePlayUrl(playUrl: string): ParseBean | undefined {
    if (playUrl.startsWith('json:')) {
      return {
        name: '站点 JSON 解析',
        url: playUrl.substring(5),
        ext: '',
        type: 1,
        isDefault: false
      };
    }
    if (playUrl.startsWith('parse:')) {
      return this.findParse(playUrl.substring(6));
    }
    if (playUrl.length > 0) {
      return {
        name: '站点嗅探解析',
        url: playUrl,
        ext: '',
        type: 0,
        isDefault: false
      };
    }
    return undefined;
  }

  private parseExtHeaders(ext: string): HttpHeaders {
    if (ext.length === 0) {
      return {};
    }
    try {
      const root = asRecord(JSON.parse(ext));
      const header = asRecord(root['header']);
      const result: HttpHeaders = {};
      for (const key of Object.keys(header)) {
        result[key] = String(header[key]);
      }
      return result;
    } catch (_error) {
      return {};
    }
  }

  private parsePlaybackHeaders(root: Record<string, unknown>): HttpHeaders {
    const result: HttpHeaders = this.parseHeaderValue(root['header']);
    const userAgent = safeString(root, 'user-agent').trim();
    if (userAgent.length > 0) {
      result['User-Agent'] = userAgent;
    }
    const referer = safeString(root, 'referer').trim();
    if (referer.length > 0) {
      result['Referer'] = referer;
    }
    return result;
  }

  private parseHeaderValue(value: unknown): HttpHeaders {
    let header = asRecord(value);
    if (Object.keys(header).length === 0 && typeof value === 'string' && value.length > 0) {
      try {
        header = asRecord(JSON.parse(value));
      } catch (_error) {
        header = {};
      }
    }
    const result: HttpHeaders = {};
    for (const key of Object.keys(header)) {
      result[key] = String(header[key]);
    }
    return result;
  }

  private subtitleWarning(root: Record<string, unknown>): string {
    return '';
  }

  /** Extracts the `danmaku` field (URL or raw XML) from a play result. */
  private extractDanmu(root: Record<string, unknown>): string | undefined {
    const danmu = safeString(root, 'danmaku');
    return danmu.length > 0 ? danmu : undefined;
  }

  /**
   * Extracts subtitle info from a play result.
   * Checks `subt` (direct URL) first, then `subs` array (first entry's `url`).
   */
  private extractSubtitle(root: Record<string, unknown>): string | undefined {
    const subt = safeString(root, 'subt');
    if (subt.length > 0) {
      return subt;
    }
    const subs = root['subs'];
    if (subs !== undefined && Array.isArray(subs)) {
      const subsArray = subs as unknown[];
      if (subsArray.length > 0) {
        const first = asRecord(subsArray[0]);
        const url = safeString(first, 'url');
        if (url.length > 0) {
          return url;
        }
      }
    }
    return undefined;
  }

  private joinWarning(left: string | undefined, right: string): string | undefined {
    const first = left === undefined ? '' : left;
    if (first.length === 0) {
      return right.length === 0 ? undefined : right;
    }
    if (right.length === 0) {
      return first;
    }
    return `${first}；${right}`;
  }

  private findParse(name: string): ParseBean | undefined {
    if (name.length === 0) {
      return undefined;
    }
    return apiConfigService.state.parseBeanList.find((item: ParseBean) => item.name === name);
  }

  private directResult(url: string, status: string): PlaybackResolveResult {
    return {
      url,
      parseName: '直接播放',
      status
    };
  }

  /** Mirrors Android `DefaultConfig.isVideoFormat(url)` with negative asset/page exclusions. */
  private isDirectVideo(url: string): boolean {
    const lower = url.toLowerCase();
    if (lower.includes('=http')) {
      return false;
    }
    if (
      lower.includes('.js') ||
      lower.includes('.css') ||
      lower.includes('.jpg') ||
      lower.includes('.jpeg') ||
      lower.includes('.png') ||
      lower.includes('.gif') ||
      lower.includes('.ico') ||
      lower.includes('.html') ||
      lower.includes('.htm') ||
      lower.includes('rl=')
    ) {
      return false;
    }
    if (lower.startsWith('rtmp://') || lower.startsWith('rtsp://') || lower.startsWith('file://')) {
      return true;
    }
    return /\.(m3u8|mp4|flv|mkv|webm|avi|mov|rm|rmvb|wmv|mpg|mpeg|ts|mpd)(\?|$|#)/i.test(lower) ||
      lower.includes('video/tos') ||
      lower.includes('ixigua') ||
      lower.includes('dycdn-tos') ||
      lower.includes('/m3u8?pt=m3u8') ||
      lower.includes('m3u8play.php');
  }
}

export const playbackService = new PlaybackService();
