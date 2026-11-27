import socket from '@ohos.net.socket';
import util from '@ohos.util';
import fs from '@ohos.file.fs';
import wifiManager from '@ohos.wifiManager';
import { settingsStore } from './SettingsStore';

export interface RemoteActionEvent {
  action: string; // 'search' | 'push' | 'mirror' | 'api' | 'live' | 'epg' | 'proxys'
  url: string;
  word: string;
  id: string;
  sourceKey: string;
}

export type ProxyHandler = (params: Record<string, string>) => Promise<HttpResponseData>;

export interface HttpResponseData {
  status: number;
  contentType: string;
  body: string | ArrayBuffer;
}

interface ParsedHttpRequest {
  method: string;
  path: string;
  query: Record<string, string>;
  body: string;
}

const REMOTE_CONTROL_HTML = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>TVBox HarmonyOS 遥控器</title>
<style>
body{margin:0;background:#0d0d10;color:#fff;font-family:-apple-system,sans-serif;padding:16px}
h2{margin:0 0 12px;font-size:18px;border-left:4px solid #D81F26;padding-left:10px}
.tabs{display:flex;gap:8px;margin-bottom:14px}
.tab{flex:1;text-align:center;padding:10px;background:#1c1c22;border-radius:8px;cursor:pointer}
.tab.active{background:#D81F26;font-weight:bold}
.panel{display:none;background:#16161b;padding:14px;border-radius:10px}
.panel.active{display:block}
input,textarea{width:100%;box-sizing:border-box;padding:10px;border:1px solid #333;border-radius:8px;background:#0d0d10;color:#fff;margin-bottom:10px}
button{width:100%;padding:10px;border:0;border-radius:8px;background:#D81F26;color:#fff;font-size:15px;font-weight:bold;cursor:pointer;margin-bottom:10px}
#msg{color:#86efac;font-size:13px;min-height:20px;margin-top:6px}
</style>
</head>
<body>
<h2>TVBox HarmonyOS 远程控制</h2>
<div class="tabs">
  <div class="tab active" onclick="sw(0)">搜索</div>
  <div class="tab" onclick="sw(1)">推送</div>
  <div class="tab" onclick="sw(2)">配置</div>
</div>
<div id="p0" class="panel active">
  <input id="kw" placeholder="输入影视名称搜索"/>
  <button onclick="sendAction({do:'search',word:val('kw')})">发送搜索</button>
</div>
<div id="p1" class="panel">
  <textarea id="pushUrl" rows="3" placeholder="输入视频播放地址或分享链接"></textarea>
  <button onclick="sendAction({do:'push',url:val('pushUrl')})">推送到电视/平板播放</button>
</div>
<div id="p2" class="panel">
  <input id="apiUrl" placeholder="数据源配置地址"/>
  <button onclick="sendAction({do:'api',url:val('apiUrl')})">推送数据源地址</button>
  <input id="liveUrl" placeholder="直播源地址"/>
  <button onclick="sendAction({do:'live',url:val('liveUrl')})">推送直播地址</button>
  <input id="epgUrl" placeholder="EPG 节目单地址"/>
  <button onclick="sendAction({do:'epg',url:val('epgUrl')})">推送 EPG 地址</button>
  <input id="proxyUrl" placeholder="代理服务器 host:port"/>
  <button onclick="sendAction({do:'proxys',url:val('proxyUrl')})">推送代理地址</button>
</div>
<div id="msg"></div>
<script>
function val(id){return document.getElementById(id).value.trim();}
function sw(i){document.querySelectorAll('.tab').forEach((t,idx)=>t.classList.toggle('active',idx===i));document.querySelectorAll('.panel').forEach((p,idx)=>p.classList.toggle('active',idx===i));}
async function sendAction(params){
  const body=new URLSearchParams(params).toString();
  try{
    const r=await fetch('/action',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body});
    document.getElementById('msg').textContent='已发送 ('+r.status+')';
  }catch(e){document.getElementById('msg').textContent='发送失败: '+e;}
}
</script>
</body>
</html>`;

/**
 * Embedded TVBox-compatible local HTTP server on port 9978 (auto-increments up to 9998).
 * Mirrors Android `ControlManager` + `RemoteServer` (NanoHTTPD):
 * - Web Remote UI (`/`, `/index.html`)
 * - Action receiver (`POST /action`: search, push, mirror, api, live, epg, proxys)
 * - Compat push (`GET /api/updateUrl?url=...`)
 * - Local file server (`GET /file/<path>`, powers `clan://localhost/<path>`)
 * - Purified M3U8 endpoint (`GET /m3u8`)
 * - Base64 DASH MPD endpoint (`GET /dash/<name>`)
 * - Now-playing info (`GET /media`)
 * - Spider/SuperParse proxy (`GET /proxy?do=...`)
 */
export class LocalServerService {
  private server?: socket.TCPSocketServer;
  private listeningPort: number = 9978;
  private running: boolean = false;
  private m3u8Content: string = '';
  private dashData: string = '';
  private nowPlayingTitle: string = '';
  private nowPlayingArtist: string = '';
  private actionListeners: Array<(event: RemoteActionEvent) => void> = [];
  private proxyHandlers: Map<string, ProxyHandler> = new Map();

  async start(): Promise<boolean> {
    if (this.running) {
      return true;
    }
    for (let port = 9978; port <= 9998; port++) {
      try {
        const srv = socket.constructTCPSocketServerInstance();
        await srv.listen({ address: '0.0.0.0', port, family: 1 });
        this.server = srv;
        this.listeningPort = port;
        this.running = true;
        srv.on('connect', (client: socket.TCPSocketConnection) => {
          this.handleClient(client);
        });
        return true;
      } catch (_error) {
      }
    }
    return false;
  }

  isRunning(): boolean {
    return this.running;
  }

  getPort(): number {
    return this.listeningPort;
  }

  getLocalBaseUrl(): string {
    return `http://127.0.0.1:${this.listeningPort}`;
  }

  getLanUrl(): string {
    const ip = this.getLocalIpv4();
    return `http://${ip}:${this.listeningPort}`;
  }

  getLocalIpv4(): string {
    try {
      const info = wifiManager.getIpInfo();
      const ipNum = info.ipAddress;
      if (ipNum !== 0) {
        return `${ipNum & 0xff}.${(ipNum >> 8) & 0xff}.${(ipNum >> 16) & 0xff}.${(ipNum >> 24) & 0xff}`;
      }
    } catch (_error) {
    }
    return '127.0.0.1';
  }

  setM3u8Content(content: string): string {
    this.m3u8Content = content;
    return `${this.getLocalBaseUrl()}/m3u8?t=${Date.now()}`;
  }

  setDashData(mpdXml: string): string {
    this.dashData = mpdXml;
    return `${this.getLocalBaseUrl()}/dash/proxy.mpd?t=${Date.now()}`;
  }

  setNowPlaying(title: string, artist: string): void {
    this.nowPlayingTitle = title;
    this.nowPlayingArtist = artist;
  }

  registerProxyHandler(doKey: string, handler: ProxyHandler): void {
    this.proxyHandlers.set(doKey, handler);
  }

  addActionListener(listener: (event: RemoteActionEvent) => void): void {
    if (!this.actionListeners.includes(listener)) {
      this.actionListeners.push(listener);
    }
  }

  removeActionListener(listener: (event: RemoteActionEvent) => void): void {
    this.actionListeners = this.actionListeners.filter((item) => item !== listener);
  }

  private emitAction(event: RemoteActionEvent): void {
    for (const listener of this.actionListeners) {
      try {
        listener(event);
      } catch (_error) {
      }
    }
  }

  private handleClient(client: socket.TCPSocketConnection): void {
    let buffer = '';
    let handled = false;
    client.on('message', (msg: socket.SocketMessageInfo) => {
      if (handled) {
        return;
      }
      try {
        const chunk = util.TextDecoder.create('utf-8').decodeWithStream(new Uint8Array(msg.message));
        buffer += chunk;
        const headerEnd = buffer.indexOf('\r\n\r\n');
        if (headerEnd === -1) {
          return;
        }
        const headerPart = buffer.substring(0, headerEnd);
        const bodyPart = buffer.substring(headerEnd + 4);
        const contentLengthMatch = /content-length:\s*(\d+)/i.exec(headerPart);
        const expectedLen = contentLengthMatch ? Number(contentLengthMatch[1]) : 0;
        if (expectedLen > 0 && bodyPart.length < expectedLen) {
          return;
        }
        handled = true;
        const req = this.parseRequest(headerPart, bodyPart);
        this.routeRequest(req).then((resp: HttpResponseData) => {
          this.sendHttpResponse(client, resp);
        }).catch(() => {
          this.sendHttpResponse(client, { status: 500, contentType: 'text/plain', body: 'Internal Error' });
        });
      } catch (_error) {
        handled = true;
        client.close().catch(() => {});
      }
    });
  }

  private parseRequest(headerPart: string, bodyPart: string): ParsedHttpRequest {
    const lines = headerPart.split('\r\n');
    const firstLine = lines.length > 0 ? lines[0] : 'GET / HTTP/1.1';
    const tokens = firstLine.split(' ');
    const method = tokens.length > 0 ? tokens[0].toUpperCase() : 'GET';
    const rawTarget = tokens.length > 1 ? tokens[1] : '/';
    const qIdx = rawTarget.indexOf('?');
    const path = qIdx >= 0 ? rawTarget.substring(0, qIdx) : rawTarget;
    const queryStr = qIdx >= 0 ? rawTarget.substring(qIdx + 1) : '';
    const query = this.parseQueryString(queryStr);
    return { method, path, query, body: bodyPart };
  }

  private parseQueryString(qs: string): Record<string, string> {
    const result: Record<string, string> = {};
    if (qs.length === 0) {
      return result;
    }
    for (const pair of qs.split('&')) {
      if (pair.length === 0) {
        continue;
      }
      const eq = pair.indexOf('=');
      if (eq >= 0) {
        const k = this.safeDecode(pair.substring(0, eq));
        const v = this.safeDecode(pair.substring(eq + 1));
        result[k] = v;
      } else {
        result[this.safeDecode(pair)] = '';
      }
    }
    return result;
  }

  private safeDecode(val: string): string {
    try {
      return decodeURIComponent(val.split('+').join(' '));
    } catch (_error) {
      return val;
    }
  }

  private async routeRequest(req: ParsedHttpRequest): Promise<HttpResponseData> {
    if (req.path === '/' || req.path === '/index.html' || req.path === '/push.html' || req.path === '/api.html') {
      return { status: 200, contentType: 'text/html; charset=utf-8', body: REMOTE_CONTROL_HTML };
    }
    if (req.path === '/api/remote/version') {
      return { status: 200, contentType: 'text/plain; charset=utf-8', body: 'hello' };
    }
    if (req.path === '/media') {
      return {
        status: 200,
        contentType: 'application/json; charset=utf-8',
        body: JSON.stringify({ title: this.nowPlayingTitle, artist: this.nowPlayingArtist })
      };
    }
    if (req.path === '/m3u8') {
      return {
        status: 200,
        contentType: 'application/vnd.apple.mpegurl; charset=utf-8',
        body: this.m3u8Content
      };
    }
    if (req.path.startsWith('/dash/')) {
      return {
        status: 200,
        contentType: 'application/dash+xml; charset=utf-8',
        body: this.dashData
      };
    }
    if (req.path === '/api/updateUrl') {
      const url = req.query['url'] || '';
      if (url.length > 0) {
        this.emitAction({ action: 'push', url, word: '', id: '', sourceKey: '' });
      }
      return { status: 200, contentType: 'text/plain; charset=utf-8', body: 'ok' };
    }
    if (req.path === '/action') {
      const params: Record<string, string> = {};
      for (const k of Object.keys(req.query)) {
        params[k] = req.query[k];
      }
      const bodyParams = this.parseQueryString(req.body);
      for (const k of Object.keys(bodyParams)) {
        params[k] = bodyParams[k];
      }
      const action = params['do'] || '';
      if (action.length > 0) {
        this.emitAction({
          action,
          url: params['url'] || '',
          word: params['word'] || '',
          id: params['id'] || '',
          sourceKey: params['sourceKey'] || ''
        });
      }
      return {
        status: 200,
        contentType: 'text/plain; charset=utf-8',
        body: action === 'mirror' ? 'mirrored' : 'ok'
      };
    }
    if (req.path === '/proxy') {
      const doKey = req.query['do'] || '';
      const handler = this.proxyHandlers.get(doKey);
      if (handler !== undefined) {
        return await handler(req.query);
      }
      return { status: 404, contentType: 'text/plain', body: 'No proxy handler' };
    }
    if (req.path.startsWith('/file/')) {
      return this.serveLocalFile(req.path.substring(6));
    }
    return { status: 404, contentType: 'text/plain; charset=utf-8', body: 'Not Found' };
  }

  private serveLocalFile(relPathRaw: string): HttpResponseData {
    const filesDir = settingsStore.getFilesDir();
    if (!filesDir) {
      return { status: 500, contentType: 'text/plain', body: 'Storage unavailable' };
    }
    const safeRel = this.safeDecode(relPathRaw).replace(/\.\./g, '').replace(/^\/+/, '');
    const fullPath = `${filesDir}/${safeRel}`;
    try {
      const stat = fs.statSync(fullPath);
      if (stat.isDirectory()) {
        const entries = fs.listFileSync(fullPath);
        return {
          status: 200,
          contentType: 'application/json; charset=utf-8',
          body: JSON.stringify({ files: entries })
        };
      }
      const file = fs.openSync(fullPath, fs.OpenMode.READ_ONLY);
      try {
        const buf = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        return {
          status: 200,
          contentType: this.guessMime(fullPath),
          body: buf
        };
      } finally {
        fs.closeSync(file);
      }
    } catch (_error) {
      return { status: 404, contentType: 'text/plain', body: 'File not found' };
    }
  }

  private guessMime(path: string): string {
    const lower = path.toLowerCase();
    if (lower.endsWith('.json')) {
      return 'application/json; charset=utf-8';
    }
    if (lower.endsWith('.js')) {
      return 'application/javascript; charset=utf-8';
    }
    if (lower.endsWith('.m3u8')) {
      return 'application/vnd.apple.mpegurl';
    }
    if (lower.endsWith('.mp4')) {
      return 'video/mp4';
    }
    if (lower.endsWith('.txt') || lower.endsWith('.m3u')) {
      return 'text/plain; charset=utf-8';
    }
    return 'application/octet-stream';
  }

  private sendHttpResponse(client: socket.TCPSocketConnection, resp: HttpResponseData): void {
    const statusText = resp.status === 200 ? 'OK' : (resp.status === 404 ? 'Not Found' : 'Error');
    if (typeof resp.body === 'string') {
      const encoded = new util.TextEncoder().encodeInto(resp.body);
      const header = `HTTP/1.1 ${resp.status} ${statusText}\r\nContent-Type: ${resp.contentType}\r\nContent-Length: ${encoded.byteLength}\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n`;
      const headerBytes = new util.TextEncoder().encodeInto(header);
      const combined = new Uint8Array(headerBytes.byteLength + encoded.byteLength);
      combined.set(headerBytes, 0);
      combined.set(encoded, headerBytes.byteLength);
      client.send({ data: combined.buffer }).then(() => client.close().catch(() => {})).catch(() => client.close().catch(() => {}));
    } else {
      const bodyBytes = new Uint8Array(resp.body);
      const header = `HTTP/1.1 ${resp.status} ${statusText}\r\nContent-Type: ${resp.contentType}\r\nContent-Length: ${bodyBytes.byteLength}\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n`;
      const headerBytes = new util.TextEncoder().encodeInto(header);
      const combined = new Uint8Array(headerBytes.byteLength + bodyBytes.byteLength);
      combined.set(headerBytes, 0);
      combined.set(bodyBytes, headerBytes.byteLength);
      client.send({ data: combined.buffer }).then(() => client.close().catch(() => {})).catch(() => client.close().catch(() => {}));
    }
  }
}

export const localServerService = new LocalServerService();
