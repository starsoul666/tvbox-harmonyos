import { ParseRule } from '../models/TvBoxModels';

/**
 * Mirrors Android `VideoParseRuler.java`:
 * manages per-host sniff regex rules (`rule`), exclusion filters (`filter`),
 * M3U8 ad regexes (`regex`), and page-end JS scripts (`script`).
 */
export class VideoParseRuler {
  private hostRules: Map<string, string[][]> = new Map();
  private hostFilters: Map<string, string[]> = new Map();
  private hostRegexes: Map<string, string[]> = new Map();
  private hostScripts: Map<string, string[]> = new Map();

  syncFromConfig(rules: ParseRule[]): void {
    this.hostRules.clear();
    this.hostFilters.clear();
    this.hostRegexes.clear();
    this.hostScripts.clear();

    for (const item of rules) {
      if (item.host && item.host.length > 0) {
        if (item.rule && item.rule.length > 0) {
          this.addHostRule(item.host, item.rule);
        }
        if (item.filter && item.filter.length > 0) {
          this.addHostFilter(item.host, item.filter);
        }
      }
      if (item.hosts && item.hosts.length > 0) {
        if (item.regex && item.regex.length > 0) {
          const videoRules: string[] = [];
          const adRegexes: string[] = [];
          for (const rgx of item.regex) {
            if (this.isM3u8AdPattern(rgx)) {
              adRegexes.push(rgx);
            } else {
              videoRules.push(rgx);
            }
          }
          for (const host of item.hosts) {
            if (videoRules.length > 0) {
              this.addHostRule(host, videoRules);
            }
            if (adRegexes.length > 0) {
              this.addHostRegex(host, adRegexes);
            }
          }
        }
        if (item.script && item.script.length > 0) {
          for (const host of item.hosts) {
            this.addHostScript(host, item.script);
          }
        }
      }
    }
  }

  private isM3u8AdPattern(regex: string): boolean {
    return regex.includes('#EXT-X-DISCONTINUITY') ||
      /^\d+(\.\d+)?$/.test(regex.trim()) ||
      regex.includes('EXTINF');
  }

  private addHostRule(host: string, rule: string[]): void {
    const existing = this.hostRules.get(host) || [];
    existing.push(rule);
    this.hostRules.set(host, existing);
  }

  private addHostFilter(host: string, filter: string[]): void {
    const existing = this.hostFilters.get(host) || [];
    this.hostFilters.set(host, existing.concat(filter));
  }

  private addHostRegex(host: string, regexes: string[]): void {
    const existing = this.hostRegexes.get(host) || [];
    this.hostRegexes.set(host, existing.concat(regexes));
  }

  private addHostScript(host: string, scripts: string[]): void {
    const existing = this.hostScripts.get(host) || [];
    this.hostScripts.set(host, existing.concat(scripts));
  }

  private extractHost(url: string): string {
    const match = /^https?:\/\/([^/:?#]+)/i.exec(url);
    return match && match[1] ? match[1].toLowerCase() : '';
  }

  private matchesHostKey(targetHost: string, ruleHost: string): boolean {
    if (ruleHost === '*' || targetHost === ruleHost.toLowerCase()) {
      return true;
    }
    if (targetHost.includes(ruleHost.toLowerCase())) {
      return true;
    }
    try {
      return new RegExp(ruleHost, 'i').test(targetHost);
    } catch (_error) {
      return false;
    }
  }

  /** Returns true if `reqUrl` should be excluded by a configured `filter` rule. */
  isFiltered(webUrl: string, reqUrl: string): boolean {
    const host = this.extractHost(webUrl);
    for (const entry of this.hostFilters.entries()) {
      if (!this.matchesHostKey(host, entry[0])) {
        continue;
      }
      for (const pattern of entry[1]) {
        if (this.safeMatch(reqUrl, pattern)) {
          return true;
        }
      }
    }
    return false;
  }

  /** Returns true if `reqUrl` matches any `rule` group for `webUrl`'s host (or `*`). */
  checkIsVideoForHost(webUrl: string, reqUrl: string): boolean {
    if (this.isFiltered(webUrl, reqUrl)) {
      return false;
    }
    const host = this.extractHost(webUrl);
    for (const entry of this.hostRules.entries()) {
      if (!this.matchesHostKey(host, entry[0])) {
        continue;
      }
      for (const ruleGroup of entry[1]) {
        let allMatched = ruleGroup.length > 0;
        for (const pattern of ruleGroup) {
          if (!this.safeMatch(reqUrl, pattern)) {
            allMatched = false;
            break;
          }
        }
        if (allMatched) {
          return true;
        }
      }
    }
    return false;
  }

  getHostRegexes(url: string): string[] {
    const host = this.extractHost(url);
    const result: string[] = [];
    for (const entry of this.hostRegexes.entries()) {
      if (this.matchesHostKey(host, entry[0])) {
        for (const r of entry[1]) {
          result.push(r);
        }
      }
    }
    return result;
  }

  getHostScripts(url: string): string[] {
    const host = this.extractHost(url);
    const result: string[] = [];
    for (const entry of this.hostScripts.entries()) {
      if (this.matchesHostKey(host, entry[0])) {
        for (const s of entry[1]) {
          result.push(s);
        }
      }
    }
    return result;
  }

  private safeMatch(input: string, pattern: string): boolean {
    if (input.includes(pattern)) {
      return true;
    }
    try {
      return new RegExp(pattern, 'i').test(input);
    } catch (_error) {
      return false;
    }
  }
}

export const videoParseRuler = new VideoParseRuler();
