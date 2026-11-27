import common from '@ohos.app.ability.common';
import http from '@ohos.net.http';
import util from '@ohos.util';
import fs from '@ohos.file.fs';
import cryptoFramework from '@ohos.security.cryptoFramework';
import quickjs from 'libquickjs_napi.so';
import { HawkConfig } from '../constants/HawkConfig';
import { DnsUrls } from '../constants/AppDefaults';
import { SourceBean } from '../models/TvBoxModels';
import { md5Hex } from '../utils/HashUtil';
import { s2t, t2s } from '../utils/ChineseTransUtil';
import { asArray, asRecord, JsonNode, safeNumber, safeString } from '../utils/JsonUtil';
import { parseHeaderAnnotatedUrl, sanitizeRequestUrl } from '../utils/UrlUtil';
import { HttpClient } from './HttpClient';
import { HttpResponseData, localServerService } from './LocalServerService';
import { settingsStore } from './SettingsStore';

interface JsSpiderInstance {
  sourceKey: string;
  objectKey: string;
  handle: number;
  api: string;
  isCat: boolean;
  initialized: boolean;
}

interface ModuleCacheEntry {
  expires: number;
  data: string;
}

const BUILTIN_JS_LIBS: string[] = [
  'cat.js',
  'cheerio.min.js',
  'crypto-js.js',
  'gbk.js',
  'net.js',
  'similarity.js',
  'utils.js',
  '模板.js',
  'tvbox_env.js'
];

const SPIDER_WRAPPER_TEMPLATE = (moduleName: string, objKey: string): string =>
  `import * as spider from '${moduleName}';\n` +
  `if (!globalThis.__JS_SPIDER__) {\n` +
  `  if (spider.__jsEvalReturn) {\n` +
  `    globalThis.req = globalThis.http;\n` +
  `    globalThis.__JS_SPIDER__ = spider.__jsEvalReturn();\n` +
  `    globalThis.__JS_SPIDER__.is_cat = true;\n` +
  `  } else if (spider.default) {\n` +
  `    globalThis.__JS_SPIDER__ = typeof spider.default === 'function' ? spider.default() : spider.default;\n` +
  `  }\n` +
  `}\n` +
  `globalThis.${objKey} = globalThis.__JS_SPIDER__;\n`;

/**
 * Full TVBox JavaScript Spider runtime powered by QuickJS C++ NAPI (`libquickjs_napi.so`).
 * Mirrors Android `JsSpider.java` + `Global.java` + `Connect.java` + `FileUtils.loadModule`.
 */
export class JsSpiderService {
  private readonly httpClient: HttpClient = new HttpClient();
  private readonly instances: Map<string, JsSpiderInstance> = new Map();
  private readonly loadingPromises: Map<string, Promise<JsSpiderInstance>> = new Map();
  private readonly rawfileCache: Map<string, string> = new Map();
  private appContext?: common.Context;
  private bridgeRegistered: boolean = false;
  private lastActiveSourceKey: string = '';

  init(context: common.Context): void {
    this.appContext = context;
    this.ensureBridgeRegistered();
    localServerService.registerProxyHandler('js', (params: Record<string, string>) => {
      return this.handleProxyRequest(params);
    });
    localServerService.registerProxyHandler('img', (params: Record<string, string>) => {
      return this.handleImageProxyRequest(params);
    });
  }

  /**
   * Determines whether a `type === 3` SourceBean should run on the QuickJS Spider engine.
   * Excludes Android Java DEX spiders (`csp_*`) and Python spiders (`*.py`).
   */
  isJsSource(source: SourceBean): boolean {
    if (source.type !== 3) {
      return false;
    }
    const api = source.api.trim().toLowerCase();
    if (api.length === 0) {
      return false;
    }
    if (api.startsWith('csp_') || api.endsWith('.py') || api.includes('.py?')) {
      return false;
    }
    return api.includes('.js') ||
      api.startsWith('http://') ||
      api.startsWith('https://') ||
      api.startsWith('assets://') ||
      api.startsWith('clan://') ||
      api.startsWith('file://');
  }

  async homeContent(source: SourceBean, filter: boolean = true): Promise<string> {
    const inst = await this.getOrInitSpider(source);
    return quickjs.callMethod(inst.handle, inst.objectKey, 'home', JSON.stringify([filter]));
  }

  async homeVideoContent(source: SourceBean): Promise<string> {
    const inst = await this.getOrInitSpider(source);
    return quickjs.callMethod(inst.handle, inst.objectKey, 'homeVod', '[]');
  }

  async categoryContent(
    source: SourceBean,
    tid: string,
    pg: string,
    filter: boolean,
    extend: Record<string, string>
  ): Promise<string> {
    const inst = await this.getOrInitSpider(source);
    return quickjs.callMethod(inst.handle, inst.objectKey, 'category', JSON.stringify([tid, pg, filter, extend]));
  }

  async detailContent(source: SourceBean, id: string): Promise<string> {
    const inst = await this.getOrInitSpider(source);
    return quickjs.callMethod(inst.handle, inst.objectKey, 'detail', JSON.stringify([id]));
  }

  async searchContent(source: SourceBean, key: string, quick: boolean, pg?: string): Promise<string> {
    const inst = await this.getOrInitSpider(source);
    const args = pg !== undefined && pg.length > 0 ? [key, quick, pg] : [key, quick];
    return quickjs.callMethod(inst.handle, inst.objectKey, 'search', JSON.stringify(args));
  }

  async playerContent(source: SourceBean, flag: string, id: string, vipFlags: string[]): Promise<string> {
    const inst = await this.getOrInitSpider(source);
    return quickjs.callMethod(inst.handle, inst.objectKey, 'play', JSON.stringify([flag, id, vipFlags]));
  }

  async manualVideoCheck(source: SourceBean): Promise<boolean> {
    const inst = await this.getOrInitSpider(source);
    const res = await quickjs.callMethod(inst.handle, inst.objectKey, 'sniffer', '[]');
    return res === 'true';
  }

  async isVideoFormat(source: SourceBean, url: string): Promise<boolean> {
    const inst = await this.getOrInitSpider(source);
    const res = await quickjs.callMethod(inst.handle, inst.objectKey, 'isVideo', JSON.stringify([url]));
    return res === 'true';
  }

  async destroyAll(): Promise<void> {
    const handles: number[] = [];
    this.instances.forEach((inst: JsSpiderInstance) => {
      handles.push(inst.handle);
    });
    this.instances.clear();
    this.loadingPromises.clear();
    for (const h of handles) {
      try {
        await quickjs.destroyRuntime(h);
      } catch (_error) {
      }
    }
  }

  private ensureBridgeRegistered(): void {
    if (this.bridgeRegistered) {
      return;
    }
    this.bridgeRegistered = true;
    quickjs.setHostBridge((callId: number, op: string, payloadJson: string) => {
      this.dispatchHostCall(callId, op, payloadJson);
    });
  }

  private async getOrInitSpider(source: SourceBean): Promise<JsSpiderInstance> {
    this.ensureBridgeRegistered();
    this.lastActiveSourceKey = source.key;
    const existing = this.instances.get(source.key);
    if (existing !== undefined && existing.initialized) {
      return existing;
    }
    const inflight = this.loadingPromises.get(source.key);
    if (inflight !== undefined) {
      return inflight;
    }
    const promise = this.createAndInitSpider(source);
    this.loadingPromises.set(source.key, promise);
    try {
      const inst = await promise;
      this.instances.set(source.key, inst);
      return inst;
    } finally {
      this.loadingPromises.delete(source.key);
    }
  }

  private async createAndInitSpider(source: SourceBean): Promise<JsSpiderInstance> {
    const hash = await md5Hex(source.key);
    const objectKey = `J${hash}`;
    const handle = quickjs.createRuntime(source.key);
    let isCat = false;

    try {
      // 1. Load TVBox built-in environment (http/req/local/pdfh/pd/pdfa/aesX/rsaX/s2t/t2s)
      const envCode = await this.readRawfileText('js/lib/tvbox_env.js');
      if (envCode.length > 0) {
        await quickjs.evalCode(handle, envCode, 'assets://js/lib/tvbox_env.js', true);
      }

      // 2. Load the spider entry module
      const rawContent = await this.loadModuleRaw(source.api);
      if (rawContent.length === 0) {
        throw new Error(`JS 爬虫脚本加载为空: ${source.api}`);
      }

      if (rawContent.startsWith('//bb')) {
        isCat = true;
        const bc = this.decodeCatBytecode(rawContent);
        await quickjs.evalBytecode(handle, bc.buffer.slice(bc.byteOffset, bc.byteOffset + bc.byteLength), `${objectKey}.js`);
        await quickjs.evalCode(handle, SPIDER_WRAPPER_TEMPLATE(source.api, objectKey), 'tv_box_root.js', true);
      } else if (rawContent.startsWith('//DRPY')) {
        const bc = this.decodeDrpyBytecode(rawContent);
        await quickjs.evalBytecode(handle, bc.buffer.slice(bc.byteOffset, bc.byteOffset + bc.byteLength), `${objectKey}.js`);
        await quickjs.evalCode(handle, SPIDER_WRAPPER_TEMPLATE(source.api, objectKey), 'tv_box_root.js', true);
      } else {
        let code = rawContent;
        if (code.includes('__JS_SPIDER__')) {
          code = code.replace(/__JS_SPIDER__\s*=/g, 'export default ');
        }
        if (code.includes('__jsEvalReturn') && !code.includes('export default')) {
          isCat = true;
        }
        // Register spider entry script via wrapper import so module graph resolves cleanly.
        this.rawfileCache.set(`__entry__:${source.api}`, code);
        await quickjs.evalCode(handle, SPIDER_WRAPPER_TEMPLATE(source.api, objectKey), 'tv_box_root.js', true);
        this.rawfileCache.delete(`__entry__:${source.api}`);
      }

      // Check if spider flagged itself as is_cat
      const isCatFlag = await quickjs.evalCode(
        handle,
        `Boolean(globalThis.${objectKey} && globalThis.${objectKey}.is_cat)`,
        'check_cat.js',
        false
      );
      if (isCatFlag === 'true') {
        isCat = true;
      }

      // 3. Call spider.init(...)
      const extVal = await this.resolveExtForInit(source.ext, isCat, objectKey);
      await quickjs.callMethod(handle, objectKey, 'init', JSON.stringify([extVal]));

      return {
        sourceKey: source.key,
        objectKey,
        handle,
        api: source.api,
        isCat,
        initialized: true
      };
    } catch (error) {
      try {
        await quickjs.destroyRuntime(handle);
      } catch (_ignore) {
      }
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  private async resolveExtForInit(rawExt: string, isCat: boolean, skey: string): Promise<Object | string> {
    let extText = rawExt.trim();
    if (extText.startsWith('http://') || extText.startsWith('https://') || extText.startsWith('clan://') || extText.startsWith('assets://')) {
      try {
        const fetched = await this.loadModuleRaw(extText);
        if (fetched.length > 0) {
          extText = fetched;
        }
      } catch (_error) {
      }
    }
    let parsedExt: Object | string = extText;
    if (extText.startsWith('{') || extText.startsWith('[')) {
      try {
        parsedExt = JSON.parse(extText) as Object;
      } catch (_error) {
      }
    }
    if (isCat) {
      const cfg: Record<string, Object | string | number> = {
        stype: 3,
        skey,
        ext: parsedExt
      };
      return cfg;
    }
    return parsedExt;
  }

  // -------------------------------------------------------------------------
  // Host Bridge Dispatcher (invoked on ArkTS main thread from C++ worker)
  // -------------------------------------------------------------------------
  private dispatchHostCall(callId: number, op: string, payloadJson: string): void {
    this.handleHostCallAsync(op, payloadJson).then((result: string) => {
      quickjs.resolveHostCall(callId, result);
    }).catch(() => {
      quickjs.resolveHostCall(callId, '');
    });
  }

  private async handleHostCallAsync(op: string, payloadJson: string): Promise<string> {
    let data: Record<string, JsonNode> = {};
    try {
      data = asRecord(JSON.parse(payloadJson));
    } catch (_error) {
    }

    if (op === 'loadModule') {
      const name = safeString(data, 'name');
      return this.handleLoadModuleForQuickJs(name);
    }
    if (op === 'http') {
      const url = safeString(data, 'url');
      const options = asRecord(data['options']);
      return this.handleSpiderHttp(url, options);
    }
    if (op === 'local_get') {
      const k1 = safeString(data, 'k1');
      const k2 = safeString(data, 'k2');
      return settingsStore.isReady() ? settingsStore.getSync<string>(`jsRuntime_${k1}_${k2}`, '') : '';
    }
    if (op === 'local_set') {
      const k1 = safeString(data, 'k1');
      const k2 = safeString(data, 'k2');
      const v = safeString(data, 'v');
      if (settingsStore.isReady()) {
        await settingsStore.put(`jsRuntime_${k1}_${k2}`, v);
      }
      return '';
    }
    if (op === 'local_delete') {
      const k1 = safeString(data, 'k1');
      const k2 = safeString(data, 'k2');
      if (settingsStore.isReady()) {
        await settingsStore.put(`jsRuntime_${k1}_${k2}`, '');
      }
      return '';
    }
    if (op === 'getProxy') {
      const isLocal = data['local'] !== false;
      const base = isLocal ? localServerService.getLocalBaseUrl() : localServerService.getLanUrl();
      return `${base}/proxy?do=js`;
    }
    if (op === 'trans') {
      const dir = safeString(data, 'dir');
      const text = safeString(data, 'text');
      return dir === 't2s' ? t2s(text) : s2t(text);
    }
    if (op === 'rsa') {
      return this.handleRsa(data);
    }
    return '';
  }

  private async handleLoadModuleForQuickJs(moduleName: string): Promise<string> {
    const entryOverride = this.rawfileCache.get(`__entry__:${moduleName}`);
    if (entryOverride !== undefined) {
      return `SRC:${entryOverride}`;
    }
    const raw = await this.loadModuleRaw(moduleName);
    if (raw.length === 0) {
      return 'EMPTY:';
    }
    if (raw.startsWith('//bb')) {
      const bc = this.decodeCatBytecode(raw);
      const b64 = new util.Base64Helper().encodeToStringSync(bc);
      return `B64:${b64}`;
    }
    if (raw.startsWith('//DRPY')) {
      const clean = raw.substring(6).replace(/[\r\n\s]+/g, '');
      return `B64:${clean}`;
    }
    return `SRC:${raw}`;
  }

  private async loadModuleRaw(rawName: string): Promise<string> {
    let name = rawName.trim();
    if (name.length === 0) {
      return '';
    }
    // Strip BOM helper
    const stripBom = (s: string): string => s.length > 0 && s.charCodeAt(0) === 0xFEFF ? s.substring(1) : s;

    // Android FileUtils.loadModule built-in library shortcuts
    if (name.includes('gbk.js')) {
      return stripBom(await this.readRawfileText('js/lib/gbk.js'));
    }
    if (name.includes('模板.js')) {
      return stripBom(await this.readRawfileText('js/lib/模板.js'));
    }
    if (name.includes('cat.js')) {
      return stripBom(await this.readRawfileText('js/lib/cat.js'));
    }
    if (name.includes('cheerio.min.js')) {
      return stripBom(await this.readRawfileText('js/lib/cheerio.min.js'));
    }
    if (name.includes('crypto-js.js')) {
      return stripBom(await this.readRawfileText('js/lib/crypto-js.js'));
    }
    if (name.includes('tvbox_env.js')) {
      return stripBom(await this.readRawfileText('js/lib/tvbox_env.js'));
    }

    if (name.startsWith('assets://')) {
      return stripBom(await this.readRawfileText(name.substring('assets://'.length)));
    }
    if (BUILTIN_JS_LIBS.includes(name)) {
      return stripBom(await this.readRawfileText(`js/lib/${name}`));
    }
    if (name.startsWith('js/lib/')) {
      return stripBom(await this.readRawfileText(name));
    }
    if (name.startsWith('clan://localhost/')) {
      const localUrl = `${localServerService.getLocalBaseUrl()}/file/${name.substring('clan://localhost/'.length)}`;
      return stripBom(await this.httpClient.getText(localUrl));
    }
    if (name.startsWith('clan://')) {
      const rest = name.substring(7);
      const slash = rest.indexOf('/');
      if (slash > 0) {
        const remoteUrl = `http://${rest.substring(0, slash)}/file/${rest.substring(slash + 1)}`;
        return stripBom(await this.httpClient.getText(remoteUrl));
      }
      return '';
    }
    if (name.startsWith('file://')) {
      const filePath = name.replace(/^file:\/\//, '');
      try {
        return stripBom(fs.readTextSync(filePath));
      } catch (_error) {
        return '';
      }
    }
    if (name.startsWith('http://') || name.startsWith('https://')) {
      const debugOpen = settingsStore.isReady() ? settingsStore.getSync<boolean>(HawkConfig.DEBUG_OPEN, false) : false;
      const cacheKey = await md5Hex(name);
      if (!debugOpen) {
        const cached = this.readModuleCache(cacheKey);
        if (cached.length > 0) {
          return stripBom(cached);
        }
      }
      try {
        const fetched = await this.httpClient.getText(name);
        if (fetched.length > 0) {
          this.writeModuleCache(cacheKey, fetched, 604800);
        }
        return stripBom(fetched);
      } catch (_error) {
        return '';
      }
    }
    return '';
  }

  private async readRawfileText(path: string): Promise<string> {
    const cached = this.rawfileCache.get(path);
    if (cached !== undefined) {
      return cached;
    }
    if (this.appContext === undefined) {
      return '';
    }
    try {
      const bytes: Uint8Array = await this.appContext.resourceManager.getRawFileContent(path);
      const text = util.TextDecoder.create('utf-8').decodeWithStream(bytes);
      this.rawfileCache.set(path, text);
      return text;
    } catch (_error) {
      return '';
    }
  }

  private cacheFilePath(key: string): string {
    if (!settingsStore.isReady()) {
      return '';
    }
    const dir = `${settingsStore.getFilesDir()}/js_cache`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
    } catch (_error) {
    }
    return `${dir}/${key}.json`;
  }

  private readModuleCache(key: string): string {
    const path = this.cacheFilePath(key);
    if (path.length === 0) {
      return '';
    }
    try {
      if (!fs.accessSync(path)) {
        return '';
      }
      const raw = fs.readTextSync(path);
      const parsed = JSON.parse(raw) as ModuleCacheEntry;
      if (parsed.expires > Math.floor(Date.now() / 1000) && parsed.data.length > 0) {
        return parsed.data;
      }
      fs.unlinkSync(path);
    } catch (_error) {
    }
    return '';
  }

  private writeModuleCache(key: string, data: string, ttlSeconds: number): void {
    const path = this.cacheFilePath(key);
    if (path.length === 0) {
      return;
    }
    try {
      const entry: ModuleCacheEntry = {
        expires: Math.floor(Date.now() / 1000) + ttlSeconds,
        data
      };
      const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
      fs.writeSync(file.fd, JSON.stringify(entry));
      fs.closeSync(file);
    } catch (_error) {
    }
  }

  /** Android `JsSpider.byteFF`: decodes `//bb` Base64 and replaces 5-byte `CATOP` header with `0x01`. */
  private decodeCatBytecode(raw: string): Uint8Array {
    const b64 = raw.substring(4).replace(/[\r\n\s]+/g, '');
    const bytes = new util.Base64Helper().decodeSync(b64);
    if (bytes.length <= 5) {
      return bytes;
    }
    const out = new Uint8Array(bytes.length - 4);
    out[0] = 1;
    out.set(bytes.subarray(5), 1);
    return out;
  }

  /** Android `//DRPY`: URL-safe Base64 decode to raw QuickJS bytecode. */
  private decodeDrpyBytecode(raw: string): Uint8Array {
    const stdB64 = raw.substring(6).replace(/[\r\n\s]+/g, '').replace(/-/g, '+').replace(/_/g, '/');
    const padLen = (4 - (stdB64.length % 4)) % 4;
    return new util.Base64Helper().decodeSync(stdB64 + '='.repeat(padLen));
  }

  // -------------------------------------------------------------------------
  // Spider HTTP Bridge (1:1 Android Connect.java + Req.java)
  // -------------------------------------------------------------------------
  private async handleSpiderHttp(url: string, options: Record<string, JsonNode>): Promise<string> {
    const safeUrl = sanitizeRequestUrl(url);
    if (safeUrl.length === 0) {
      return JSON.stringify({ headers: {}, content: '' });
    }
    const methodRaw = safeString(options, 'method', 'get').toLowerCase();
    const timeout = safeNumber(options, 'timeout', 10000);
    const bufferMode = safeNumber(options, 'buffer', 0);
    const postType = safeString(options, 'postType', 'json').toLowerCase();
    const reqHeadersObj = asRecord(options['headers']);
    const headers: Record<string, string> = {};
    let hasUserAgent = false;
    let charset = 'utf-8';
    for (const k of Object.keys(reqHeadersObj)) {
      const v = String(reqHeadersObj[k]);
      headers[k] = v;
      const lower = k.toLowerCase();
      if (lower === 'user-agent') {
        hasUserAgent = true;
      }
      if (lower === 'content-type' && v.toLowerCase().includes('charset=')) {
        const match = /charset=([^;\s]+)/i.exec(v);
        if (match !== null) {
          charset = match[1].trim().toLowerCase();
        }
      }
    }
    if (!hasUserAgent) {
      headers['User-Agent'] = 'okhttp/3.15';
    }

    let method = http.RequestMethod.GET;
    let extraData: string | undefined = undefined;
    if (methodRaw === 'post') {
      method = http.RequestMethod.POST;
      const dataNode = options['data'];
      const bodyStr = safeString(options, 'body');
      if (dataNode !== undefined && dataNode !== null) {
        if (postType === 'form') {
          headers['Content-Type'] = headers['Content-Type'] || 'application/x-www-form-urlencoded;charset=UTF-8';
          const map = asRecord(dataNode);
          const parts: string[] = [];
          for (const k of Object.keys(map)) {
            parts.push(`${encodeURIComponent(k)}=${encodeURIComponent(String(map[k]))}`);
          }
          extraData = parts.join('&');
        } else if (postType === 'form-data') {
          const boundary = `----dio-boundary-${Date.now()}`;
          headers['Content-Type'] = `multipart/form-data; boundary=${boundary}`;
          const map = asRecord(dataNode);
          let mp = '';
          for (const k of Object.keys(map)) {
            mp += `--${boundary}\r\nContent-Disposition: form-data; name="${k}"\r\n\r\n${String(map[k])}\r\n`;
          }
          mp += `--${boundary}--\r\n`;
          extraData = mp;
        } else {
          headers['Content-Type'] = headers['Content-Type'] || 'application/json;charset=UTF-8';
          extraData = typeof dataNode === 'string' ? dataNode : JSON.stringify(dataNode);
        }
      } else if (bodyStr.length > 0) {
        extraData = bodyStr;
      } else {
        extraData = '';
      }
    } else if (methodRaw === 'header' || methodRaw === 'head') {
      method = http.RequestMethod.HEAD;
    } else if (methodRaw === 'put') {
      method = http.RequestMethod.PUT;
      extraData = safeString(options, 'body');
    } else if (methodRaw === 'delete') {
      method = http.RequestMethod.DELETE;
    }

    const req = http.createHttp();
    try {
      const httpOpts: http.HttpRequestOptions = {
        method,
        header: headers,
        readTimeout: timeout > 0 ? timeout : 10000,
        connectTimeout: timeout > 0 ? timeout : 10000,
        maxLimit: 20 * 1024 * 1024,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      if (extraData !== undefined) {
        httpOpts.extraData = extraData;
      }
      if (settingsStore.isReady()) {
        const dohIndex = settingsStore.getSync<number>(HawkConfig.DOH_URL, 0);
        if (dohIndex > 0 && dohIndex < DnsUrls.length) {
          httpOpts.dnsOverHttps = DnsUrls[dohIndex];
        }
      }

      const resp = await req.request(safeUrl, httpOpts);
      const resHeaders: Record<string, string | string[]> = {};
      if (resp.header !== undefined && typeof resp.header === 'object') {
        const rawH = resp.header as Record<string, Object>;
        for (const k of Object.keys(rawH)) {
          const val = rawH[k];
          if (Array.isArray(val)) {
            resHeaders[k] = val.map((item) => String(item));
          } else {
            resHeaders[k] = String(val);
          }
        }
      }

      const buf = resp.result instanceof ArrayBuffer ? new Uint8Array(resp.result) : new Uint8Array(0);
      if (bufferMode === 1) {
        const signedArr: number[] = [];
        for (let i = 0; i < buf.length; i++) {
          signedArr.push(buf[i] > 127 ? buf[i] - 256 : buf[i]);
        }
        return JSON.stringify({ code: resp.responseCode, headers: resHeaders, content: signedArr });
      }
      if (bufferMode === 2) {
        const b64 = buf.length > 0 ? new util.Base64Helper().encodeToStringSync(buf) : '';
        return JSON.stringify({ code: resp.responseCode, headers: resHeaders, content: b64 });
      }
      let contentText = '';
      if (buf.length > 0) {
        try {
          contentText = util.TextDecoder.create(charset).decodeWithStream(buf);
        } catch (_e) {
          contentText = util.TextDecoder.create('utf-8').decodeWithStream(buf);
        }
      }
      return JSON.stringify({ code: resp.responseCode, headers: resHeaders, content: contentText });
    } catch (_error) {
      return JSON.stringify({ headers: {}, content: '' });
    } finally {
      req.destroy();
    }
  }

  // -------------------------------------------------------------------------
  // RSA Bridge via HarmonyOS @ohos.security.cryptoFramework
  // -------------------------------------------------------------------------
  private async handleRsa(data: Record<string, JsonNode>): Promise<string> {
    try {
      const pub = data['pub'] === true;
      const encrypt = data['encrypt'] === true;
      const input = safeString(data, 'input');
      const inBase64 = data['inBase64'] === true;
      const outBase64 = data['outBase64'] === true;
      const rawKey = safeString(data, 'key')
        .replace(/-----BEGIN [A-Z ]+-----/g, '')
        .replace(/-----END [A-Z ]+-----/g, '')
        .replace(/[\r\n\s]+/g, '');
      if (rawKey.length === 0 || input.length === 0) {
        return '';
      }
      const keyBytes = new util.Base64Helper().decodeSync(rawKey);
      const asyGen = cryptoFramework.createAsyKeyGenerator('RSA1024|PRIMES_2');
      const keyPair = pub
        ? await asyGen.convertKey({ data: keyBytes }, null)
        : await asyGen.convertKey(null, { data: keyBytes });
      const cipher = cryptoFramework.createCipher('RSA1024|PKCS1');
      await cipher.init(
        encrypt ? cryptoFramework.CryptoMode.ENCRYPT_MODE : cryptoFramework.CryptoMode.DECRYPT_MODE,
        pub ? keyPair.pubKey : keyPair.priKey,
        null
      );
      const inBytes = inBase64
        ? new util.Base64Helper().decodeSync(input.replace(/_/g, '/').replace(/-/g, '+'))
        : new util.TextEncoder().encodeInto(input);
      const outBlob = await cipher.doFinal({ data: inBytes });
      if (outBase64) {
        return new util.Base64Helper().encodeToStringSync(outBlob.data);
      }
      return util.TextDecoder.create('utf-8').decodeWithStream(outBlob.data);
    } catch (_error) {
      return '';
    }
  }

  // -------------------------------------------------------------------------
  // Local Proxy Handler (`/proxy?do=js&...`) — DRPY proxy1 & CatVod proxy2
  // -------------------------------------------------------------------------
  private async handleProxyRequest(params: Record<string, string>): Promise<HttpResponseData> {
    const siteKey = params['siteKey'] || this.lastActiveSourceKey;
    const inst = this.instances.get(siteKey);
    if (inst === undefined) {
      return { status: 404, contentType: 'text/plain; charset=utf-8', body: 'Spider not loaded' };
    }
    try {
      if (params['from'] === 'catvod') {
        const urlParts = (params['url'] || '').split('/');
        let headerObj: Object = {};
        if (params['header'] && params['header'].length > 0) {
          try {
            headerObj = JSON.parse(params['header']) as Object;
          } catch (_error) {
          }
        }
        const jsonStr = await quickjs.callMethod(inst.handle, inst.objectKey, 'proxy', JSON.stringify([urlParts, headerObj]));
        const resObj = asRecord(JSON.parse(jsonStr));
        const contentType = safeString(resObj, 'contentType', 'application/octet-stream');
        const content = safeString(resObj, 'content');
        const bufferFlag = safeNumber(resObj, 'buffer', 0);
        if (bufferFlag === 2) {
          const bytes = new util.Base64Helper().decodeSync(content.replace(/[\r\n\s]+/g, ''));
          return { status: 200, contentType, body: bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) };
        }
        return { status: 200, contentType, body: content };
      }

      // DRPY proxy1: returns [statusCode, contentType, bodyOrBytes, headers?, isBase64Flag?]
      const rawArrStr = await quickjs.callMethod(inst.handle, inst.objectKey, 'proxy', JSON.stringify([params]));
      const arr = asArray(JSON.parse(rawArrStr));
      const status = arr.length > 0 ? Number(arr[0]) || 200 : 200;
      const contentType = arr.length > 1 ? String(arr[1]) : 'application/octet-stream';
      const rawBody = arr.length > 2 ? arr[2] : '';
      const isBase64 = arr.length > 4 && Number(arr[4]) === 1;

      if (Array.isArray(rawBody)) {
        const bytes = new Uint8Array(rawBody.length);
        for (let i = 0; i < rawBody.length; i++) {
          bytes[i] = Number(rawBody[i]) & 0xFF;
        }
        return { status, contentType, body: bytes.buffer };
      }
      if (isBase64) {
        let b64 = String(rawBody);
        const marker = b64.indexOf('base64,');
        if (marker >= 0) {
          b64 = b64.substring(marker + 7);
        }
        const bytes = new util.Base64Helper().decodeSync(b64.replace(/[\r\n\s]+/g, ''));
        return { status, contentType, body: bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) };
      }
      return { status, contentType, body: String(rawBody) };
    } catch (_error) {
      return { status: 500, contentType: 'text/plain; charset=utf-8', body: 'JS proxy error' };
    }
  }

  // -------------------------------------------------------------------------
  // Header-Annotated Poster Image Proxy (`/proxy?do=img&raw=...`)
  // -------------------------------------------------------------------------
  private async handleImageProxyRequest(params: Record<string, string>): Promise<HttpResponseData> {
    const raw = params['raw'] || params['url'] || '';
    if (raw.length === 0) {
      return { status: 400, contentType: 'text/plain', body: 'Missing url' };
    }
    const parsed = parseHeaderAnnotatedUrl(raw);
    const targetUrl = sanitizeRequestUrl(parsed.url);
    if (targetUrl.length === 0) {
      return { status: 400, contentType: 'text/plain', body: 'Invalid url' };
    }
    const req = http.createHttp();
    try {
      const resp = await req.request(targetUrl, {
        method: http.RequestMethod.GET,
        header: parsed.headers,
        readTimeout: 15000,
        connectTimeout: 8000,
        maxLimit: 10 * 1024 * 1024,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      });
      let contentType = 'image/jpeg';
      if (resp.header !== undefined && typeof resp.header === 'object') {
        const rawH = resp.header as Record<string, Object>;
        for (const k of Object.keys(rawH)) {
          if (k.toLowerCase() === 'content-type') {
            contentType = String(rawH[k]);
            break;
          }
        }
      }
      if (resp.result instanceof ArrayBuffer && resp.result.byteLength > 0) {
        return { status: resp.responseCode || 200, contentType, body: resp.result };
      }
      return { status: 404, contentType: 'text/plain', body: 'Empty image' };
    } catch (_error) {
      return { status: 502, contentType: 'text/plain', body: 'Image fetch failed' };
    } finally {
      req.destroy();
    }
  }
}

export const jsSpiderService = new JsSpiderService();
