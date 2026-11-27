import { HttpClient, HttpHeaders } from './HttpClient';
import { videoParseRuler } from './VideoParseRuler';

/**
 * Mirrors Android `M3U8.java`:
 * 1. Follows 1-level master playlist redirects (`#EXT-X-STREAM-INF`).
 * 2. Resolves relative `#EXT-X-KEY` URIs and TS segment URLs to absolute URLs.
 * 3. Strips `#EXT-X-DISCONTINUITY` ad blocks matching `VideoParseRuler` regexes or
 *    minority domain / path prefix heuristics (`>= 80%` majority threshold).
 */
export class M3U8Purifier {
  private readonly httpClient: HttpClient = new HttpClient();

  async purify(url: string, headers: HttpHeaders): Promise<string> {
    if (!url.toLowerCase().includes('.m3u8')) {
      return '';
    }
    let targetUrl = url;
    let content = await this.httpClient.getText(targetUrl, headers);
    if (!content.includes('#EXTM3U')) {
      return '';
    }
    // Follow 1-level master playlist redirect.
    if (content.includes('#EXT-X-STREAM-INF')) {
      const subUrl = this.extractFirstStreamUrl(content, targetUrl);
      if (subUrl.length > 0) {
        targetUrl = subUrl;
        content = await this.httpClient.getText(targetUrl, headers);
      }
    }
    const absoluted = this.absolutizePlaylist(content, targetUrl);
    const afterRegex = this.stripDiscontinuityAds(absoluted, videoParseRuler.getHostRegexes(targetUrl));
    const afterMinority = this.stripMinorityDomainSegments(afterRegex);
    return afterMinority;
  }

  private extractFirstStreamUrl(content: string, baseUrl: string): string {
    const lines = content.replace(/\r\n/g, '\n').split('\n');
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('#EXT-X-STREAM-INF')) {
        for (let j = i + 1; j < lines.length; j++) {
          const line = lines[j].trim();
          if (line.length > 0 && !line.startsWith('#')) {
            return this.resolveRelativeUrl(baseUrl, line);
          }
        }
      }
    }
    return '';
  }

  private absolutizePlaylist(content: string, baseUrl: string): string {
    const lines = content.replace(/\r\n/g, '\n').split('\n');
    const out: string[] = [];
    for (const rawLine of lines) {
      const line = rawLine.trim();
      if (line.length === 0) {
        continue;
      }
      if (line.startsWith('#EXT-X-KEY') && line.includes('URI="')) {
        const replaced = line.replace(/URI="([^"]+)"/, (_m: string, uri: string) => {
          return `URI="${this.resolveRelativeUrl(baseUrl, uri)}"`;
        });
        out.push(replaced);
      } else if (line.startsWith('#')) {
        out.push(line);
      } else {
        out.push(this.resolveRelativeUrl(baseUrl, line));
      }
    }
    return out.join('\n');
  }

  private stripDiscontinuityAds(content: string, adRegexes: string[]): string {
    if (adRegexes.length === 0 || !content.includes('#EXT-X-DISCONTINUITY')) {
      return content;
    }
    let result = content;
    for (const pattern of adRegexes) {
      if (pattern.includes('#EXT-X-DISCONTINUITY')) {
        try {
          result = result.replace(new RegExp(pattern, 'g'), '');
        } catch (_error) {
        }
      }
    }
    return result;
  }

  /** Strips minority-host TS segments when a dominant host accounts for >= 80% of segments. */
  private stripMinorityDomainSegments(content: string): string {
    const lines = content.split('\n');
    const hostCounts: Record<string, number> = {};
    let totalSegments = 0;
    for (const line of lines) {
      if (!line.startsWith('#') && line.startsWith('http')) {
        const host = this.extractHost(line);
        if (host.length > 0) {
          hostCounts[host] = (hostCounts[host] || 0) + 1;
          totalSegments++;
        }
      }
    }
    if (totalSegments < 15) {
      return content;
    }
    let majorityHost = '';
    let majorityCount = 0;
    for (const host of Object.keys(hostCounts)) {
      if (hostCounts[host] > majorityCount) {
        majorityCount = hostCounts[host];
        majorityHost = host;
      }
    }
    if (majorityHost.length === 0 || majorityCount / totalSegments < 0.8 || majorityCount === totalSegments) {
      return content;
    }
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (line.startsWith('#EXTINF') && i + 1 < lines.length && !lines[i + 1].startsWith('#')) {
        const segHost = this.extractHost(lines[i + 1]);
        if (segHost.length > 0 && segHost !== majorityHost) {
          i++; // skip both #EXTINF and ad segment URL
          continue;
        }
      }
      out.push(line);
    }
    return out.join('\n');
  }

  private extractHost(url: string): string {
    const match = /^https?:\/\/([^/:?#]+)/i.exec(url);
    return match && match[1] ? match[1].toLowerCase() : '';
  }

  private resolveRelativeUrl(baseUrl: string, target: string): string {
    if (target.startsWith('http://') || target.startsWith('https://')) {
      return target;
    }
    const originMatch = /^(https?:\/\/[^/]+)/i.exec(baseUrl);
    const origin = originMatch ? originMatch[1] : '';
    if (target.startsWith('//')) {
      const proto = baseUrl.startsWith('https://') ? 'https:' : 'http:';
      return `${proto}${target}`;
    }
    if (target.startsWith('/')) {
      return `${origin}${target}`;
    }
    const cleanBase = baseUrl.split('?')[0];
    const lastSlash = cleanBase.lastIndexOf('/');
    const dir = lastSlash >= 0 ? cleanBase.substring(0, lastSlash + 1) : `${origin}/`;
    return `${dir}${target}`;
  }
}

export const m3u8Purifier = new M3U8Purifier();
