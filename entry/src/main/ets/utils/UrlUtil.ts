export interface ParsedAnnotatedUrl {
  url: string;
  headers: Record<string, string>;
  hasAnnotations: boolean;
}

/**
 * Safely percent-encodes non-ASCII characters (such as Chinese query params from drpy2 spiders)
 * and unsafe URI characters (` `, `{`, `}`, `"`, `<`, `>`, `|`, `\`, `^`, `` ` ``)
 * without double-encoding existing `%XX` escape sequences.
 */
export function sanitizeRequestUrl(rawUrl: string): string {
  const trimmed = rawUrl.trim();
  if (trimmed.length === 0) {
    return '';
  }
  let out = '';
  for (let i = 0; i < trimmed.length; i++) {
    const code = trimmed.charCodeAt(i);
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < trimmed.length) {
      const pair = trimmed.substring(i, i + 2);
      out += encodeURIComponent(pair);
      i++;
      continue;
    }
    if (code > 0x7E || code <= 0x20 ||
      code === 0x22 || // "
      code === 0x3C || // <
      code === 0x3E || // >
      code === 0x5C || // \
      code === 0x5E || // ^
      code === 0x60 || // `
      code === 0x7B || // {
      code === 0x7C || // |
      code === 0x7D) { // }
      out += encodeURIComponent(trimmed.charAt(i));
    } else {
      out += trimmed.charAt(i);
    }
  }
  return out;
}

/**
 * Parses TVBox / DRPY header-annotated URLs such as:
 * `https://img.doubanio.com/...jpg@Referer=https://api.douban.com/@User-Agent=Mozilla/5.0%20...`
 */
export function parseHeaderAnnotatedUrl(rawUrl: string): ParsedAnnotatedUrl {
  const trimmed = rawUrl.trim();
  const headers: Record<string, string> = {};
  const markerMatch = /@(Referer|User-Agent|Cookie|Origin|Host|Authorization|Headers)=/i.exec(trimmed);
  if (markerMatch === null || markerMatch.index < 0) {
    return { url: trimmed, headers, hasAnnotations: false };
  }
  const baseUrl = trimmed.substring(0, markerMatch.index).trim();
  const tail = trimmed.substring(markerMatch.index + 1);
  const parts = tail.split('@');
  for (const part of parts) {
    const eq = part.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const key = part.substring(0, eq).trim();
    let val = part.substring(eq + 1).trim();
    try {
      val = decodeURIComponent(val);
    } catch (_error) {
    }
    if (key.toLowerCase() === 'headers' && val.startsWith('{')) {
      try {
        const parsed = JSON.parse(val) as Record<string, Object>;
        for (const hk of Object.keys(parsed)) {
          headers[hk] = String(parsed[hk]);
        }
      } catch (_error) {
      }
    } else if (key.length > 0 && val.length > 0) {
      headers[key] = val;
    }
  }
  return { url: baseUrl, headers, hasAnnotations: true };
}

/**
 * Resolves a poster image URL for HarmonyOS `Image(...)`.
 * When `rawPic` carries TVBox `@Referer=...` / `@User-Agent=...` annotations, routes it
 * through the embedded local HTTP proxy (`/proxy?do=img&raw=...`) so anti-hotlink sites
 * like Douban (`img*.doubanio.com`) load properly.
 */
export function resolveImageDisplayUrl(rawPic: string | undefined, proxyBaseUrl: string): string {
  if (rawPic === undefined || rawPic.trim().length === 0) {
    return '';
  }
  const parsed = parseHeaderAnnotatedUrl(rawPic);
  if (!parsed.hasAnnotations) {
    return sanitizeRequestUrl(parsed.url);
  }
  if (proxyBaseUrl.length > 0) {
    return `${proxyBaseUrl}/proxy?do=img&raw=${encodeURIComponent(rawPic.trim())}`;
  }
  return sanitizeRequestUrl(parsed.url);
}
