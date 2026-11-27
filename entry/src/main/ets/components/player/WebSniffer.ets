import webview from '@ohos.web.webview';
import { adBlocker } from '../../services/AdBlocker';
import { videoParseRuler } from '../../services/VideoParseRuler';

export interface SniffResult {
  url: string;
  headers: Record<string, string>;
}

/**
 * Hidden HarmonyOS `Web` sniffer (Android `PlayActivity` WebView sniffing +
 * `AdBlocker` + `VideoParseRuler` + `clickSelector` JS injection).
 */
@Component
export struct WebSniffer {
  @Prop @Watch('onTargetUrlChanged') targetUrl: string = '';
  @Prop clickSelector: string = '';
  @Prop customHeadersJson: string = '';
  @Prop debugVisible: boolean = false;
  onSniffSuccess: (result: SniffResult) => void = () => {};
  onSniffTimeout: () => void = () => {};

  private controller: webview.WebviewController = new webview.WebviewController();
  private webReady: boolean = false;
  private matched: boolean = false;
  private timeoutTimer: number = -1;

  aboutToDisappear(): void {
    this.clearTimer();
  }

  private onTargetUrlChanged(): void {
    this.clearTimer();
    this.matched = false;
    if (this.targetUrl.length === 0) {
      this.stopLoading();
      return;
    }
    if (this.webReady) {
      this.startLoad();
    }
  }

  private startLoad(): void {
    if (this.targetUrl.length === 0) {
      return;
    }
    this.matched = false;
    this.clearTimer();
    this.timeoutTimer = setTimeout(() => {
      if (!this.matched && this.targetUrl.length > 0) {
        this.stopLoading();
        this.onSniffTimeout();
      }
    }, 20000);
    try {
      const headers = this.parseCustomHeaders();
      if (headers.length > 0) {
        this.controller.loadUrl(this.targetUrl, headers);
      } else {
        this.controller.loadUrl(this.targetUrl);
      }
    } catch (_error) {
    }
  }

  private stopLoading(): void {
    try {
      this.controller.stop();
      this.controller.loadUrl('about:blank');
    } catch (_error) {
    }
  }

  private clearTimer(): void {
    if (this.timeoutTimer !== -1) {
      clearTimeout(this.timeoutTimer);
      this.timeoutTimer = -1;
    }
  }

  private parseCustomHeaders(): webview.WebHeader[] {
    if (this.customHeadersJson.length === 0) {
      return [];
    }
    const result: webview.WebHeader[] = [];
    try {
      const parsed = JSON.parse(this.customHeadersJson) as Record<string, string>;
      for (const key of Object.keys(parsed)) {
        result.push({ headerKey: key, headerValue: String(parsed[key]) });
      }
    } catch (_error) {
    }
    return result;
  }

  private isSniffableVideo(reqUrl: string): boolean {
    if (videoParseRuler.isFiltered(this.targetUrl, reqUrl)) {
      return false;
    }
    if (videoParseRuler.checkIsVideoForHost(this.targetUrl, reqUrl)) {
      return true;
    }
    const lower = reqUrl.toLowerCase();
    if (
      lower.includes('=http') ||
      lower.includes('.js') ||
      lower.includes('.css') ||
      lower.includes('.jpg') ||
      lower.includes('.jpeg') ||
      lower.includes('.png') ||
      lower.includes('.gif') ||
      lower.includes('.ico') ||
      lower.includes('.html') ||
      lower.includes('rl=')
    ) {
      return false;
    }
    return /\.(m3u8|mp4|flv|mkv|webm|mpd)(\?|$|#)/i.test(lower) ||
      lower.includes('video/tos') ||
      lower.includes('ixigua') ||
      lower.includes('/m3u8?pt=m3u8') ||
      lower.includes('m3u8play.php');
  }

  private injectClickAndHostScripts(pageUrl: string): void {
    const scripts: string[] = [];
    if (this.clickSelector.length > 0) {
      const semi = this.clickSelector.indexOf(';');
      if (semi > 0) {
        const matchPart = this.clickSelector.substring(0, semi);
        const jsPart = this.clickSelector.substring(semi + 1);
        if (pageUrl.includes(matchPart)) {
          scripts.push(jsPart);
        }
      } else {
        scripts.push(this.clickSelector);
      }
    }
    for (const s of videoParseRuler.getHostScripts(pageUrl)) {
      scripts.push(s);
    }
    for (const js of scripts) {
      try {
        this.controller.runJavaScript(js).catch(() => {});
      } catch (_error) {
      }
    }
  }

  build() {
    Web({ src: 'about:blank', controller: this.controller })
      .width(this.debugVisible ? 320 : 1)
      .height(this.debugVisible ? 180 : 1)
      .opacity(this.debugVisible ? 0.9 : 0.01)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .mixedMode(MixedMode.All)
      .mediaPlayGestureAccess(false)
      .hitTestBehavior(this.debugVisible ? HitTestMode.Default : HitTestMode.None)
      .onControllerAttached(() => {
        this.webReady = true;
        if (this.targetUrl.length > 0) {
          this.startLoad();
        }
      })
      .onPageEnd((event: OnPageEndEvent) => {
        if (event && event.url && event.url !== 'about:blank') {
          this.injectClickAndHostScripts(event.url);
        }
      })
      .onInterceptRequest((event: OnInterceptRequestEvent) => {
        if (!event || !event.request) {
          return null;
        }
        const reqUrl = event.request.getRequestUrl();
        if (this.matched || adBlocker.isAd(reqUrl)) {
          const empty = new WebResourceResponse();
          empty.setResponseCode(200);
          empty.setReasonMessage('OK');
          empty.setResponseMimeType('text/plain');
          empty.setResponseEncoding('utf-8');
          empty.setResponseData('');
          return empty;
        }
        if (this.targetUrl.length > 0 && this.isSniffableVideo(reqUrl)) {
          this.matched = true;
          this.clearTimer();
          const headers: Record<string, string> = {};
          const reqHeaders = event.request.getRequestHeader();
          if (reqHeaders) {
            for (const h of reqHeaders) {
              const k = h.headerKey.toLowerCase();
              if (k === 'user-agent' || k === 'referer' || k === 'origin' || k === 'cookie') {
                headers[h.headerKey] = h.headerValue;
              }
            }
          }
          if (headers['Referer'] === undefined && headers['referer'] === undefined) {
            headers['Referer'] = this.targetUrl;
          }
          this.stopLoading();
          this.onSniffSuccess({ url: reqUrl, headers });
          const blocked = new WebResourceResponse();
          blocked.setResponseCode(200);
          blocked.setReasonMessage('OK');
          blocked.setResponseMimeType('text/plain');
          blocked.setResponseEncoding('utf-8');
          blocked.setResponseData('');
          return blocked;
        }
        return null;
      })
  }
}
