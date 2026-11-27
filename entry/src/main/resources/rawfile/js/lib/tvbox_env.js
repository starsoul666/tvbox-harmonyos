import { load as __cheerioLoad } from 'assets://js/lib/cheerio.min.js';
import 'assets://js/lib/crypto-js.js';

// ---------------------------------------------------------------------------
// 1. HTTP Bridge (_http / http / req — exact match to Android net.js + Global)
// ---------------------------------------------------------------------------
function __parseHttpResult(raw) {
  if (!raw) {
    return { headers: {}, content: '' };
  }
  try {
    return JSON.parse(raw);
  } catch (_e) {
    return { headers: {}, content: String(raw) };
  }
}

globalThis._http = function (url, options) {
  const opts = options || {};
  const complete = typeof opts.complete === 'function' ? opts.complete : null;
  const cleanOpts = {};
  for (const k in opts) {
    if (k !== 'complete' && Object.prototype.hasOwnProperty.call(opts, k)) {
      cleanOpts[k] = opts[k];
    }
  }
  const payload = JSON.stringify({ url: String(url || ''), options: cleanOpts });
  if (complete) {
    __hostCallAsync('http', payload, function (raw) {
      complete(__parseHttpResult(raw));
    });
    return null;
  }
  return __parseHttpResult(__hostCallSync('http', payload));
};

globalThis.http = function (url, options) {
  const opts = options || {};
  if (opts && opts.async === false) {
    return globalThis._http(url, opts);
  }
  return new Promise(function (resolve) {
    const merged = Object.assign({ complete: function (res) { resolve(res); } }, opts);
    globalThis._http(url, merged);
  }).catch(function (err) {
    console.error(err && err.name, err && err.message, err && err.stack);
    return { ok: false, status: 500, url: url, headers: {}, content: '' };
  });
};

globalThis.req = function (url, options) {
  return globalThis.http(url, Object.assign({ async: false }, options || {}));
};

// ---------------------------------------------------------------------------
// 2. Local Key-Value Storage (local.get / local.set / local.delete)
// ---------------------------------------------------------------------------
globalThis.local = {
  get: function (str, str2) {
    return __hostCallSync('local_get', JSON.stringify({ k1: String(str || ''), k2: String(str2 || '') }));
  },
  set: function (str, str2, str3) {
    __hostCallSync('local_set', JSON.stringify({
      k1: String(str || ''),
      k2: String(str2 || ''),
      v: str3 === undefined || str3 === null ? '' : String(str3)
    }));
  },
  delete: function (str, str2) {
    __hostCallSync('local_delete', JSON.stringify({ k1: String(str || ''), k2: String(str2 || '') }));
  }
};

// ---------------------------------------------------------------------------
// 3. Proxy URL Helpers (getProxy / js2Proxy)
// ---------------------------------------------------------------------------
globalThis.getProxy = function (isLocal) {
  return __hostCallSync('getProxy', JSON.stringify({ local: isLocal !== false }));
};

globalThis.js2Proxy = function (dynamic, siteType, siteKey, url, headers) {
  const base = globalThis.getProxy(true);
  const headerStr = headers ? (typeof headers === 'string' ? headers : JSON.stringify(headers)) : '{}';
  return base + '&from=catvod'
    + '&siteType=' + encodeURIComponent(String(siteType === undefined ? 3 : siteType))
    + '&siteKey=' + encodeURIComponent(String(siteKey || ''))
    + '&header=' + encodeURIComponent(headerStr)
    + '&url=' + encodeURIComponent(String(url || ''));
};

// ---------------------------------------------------------------------------
// 4. HTML Parser (joinUrl / pdfh / pd / pdfa / pdfla — 1:1 Android HtmlParser)
// ---------------------------------------------------------------------------
const __URL_EXTRACT_RE = /url\(([\s\S]*?)\)/i;
const __NOADD_INDEX_RE = /:eq|:lt|:gt|:first|:last|^body$|^#/;
const __URLJOIN_ATTR_RE = /(url|src|href|-original|-src|-play|-url|style)$/i;
const __SPECIAL_URL_RE = /^(ftp|magnet|thunder|ws):/i;

let __cachedHtml = '';
let __cachedDoc = null;

function __getDoc(html) {
  const s = html ? String(html) : '';
  if (__cachedHtml !== s || !__cachedDoc) {
    __cachedHtml = s;
    __cachedDoc = __cheerioLoad(s);
  }
  return __cachedDoc;
}

globalThis.joinUrl = function (parent, child) {
  const p = parent ? String(parent).trim() : '';
  const c = child ? String(child).trim() : '';
  if (!p) return c;
  if (!c) return p;
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(c)) return c;
  const m = p.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^\/?#]*)([^?#]*)/);
  if (!m) return c;
  const origin = m[1];
  const basePath = m[2] || '/';
  if (c.startsWith('//')) {
    const scheme = p.substring(0, p.indexOf(':'));
    return scheme + ':' + c;
  }
  if (c.startsWith('/')) {
    return origin + c;
  }
  if (c.startsWith('?')) {
    return origin + basePath + c;
  }
  if (c.startsWith('#')) {
    return p.split('#')[0] + c;
  }
  const slash = basePath.lastIndexOf('/');
  const dir = slash >= 0 ? basePath.substring(0, slash + 1) : '/';
  const rawSegments = (dir + c).split('/');
  const stack = [];
  for (let i = 0; i < rawSegments.length; i++) {
    const seg = rawSegments[i];
    if (seg === '' && i > 0 && i < rawSegments.length - 1) continue;
    if (seg === '.') continue;
    if (seg === '..') {
      if (stack.length > 1) stack.pop();
    } else {
      stack.push(seg);
    }
  }
  let joined = stack.join('/');
  if (!joined.startsWith('/')) joined = '/' + joined;
  return origin + joined;
};

function __getParseInfo(nparse) {
  const info = { rule: nparse, hasEq: false, index: 0, excludes: null };
  if (nparse.includes(':eq')) {
    info.hasEq = true;
    const parts = nparse.split(':');
    info.rule = parts[0];
    let posPart = parts.slice(1).join(':');
    if (info.rule.includes('--')) {
      const ex = info.rule.split('--');
      info.rule = ex[0];
      info.excludes = ex.slice(1);
    } else if (posPart.includes('--')) {
      const ex = posPart.split('--');
      posPart = ex[0];
      info.excludes = ex.slice(1);
    }
    const idxNum = parseInt(posPart.replace('eq(', '').replace(')', ''), 10);
    info.index = isNaN(idxNum) ? 0 : idxNum;
  } else if (nparse.includes('--')) {
    const ex = nparse.split('--');
    info.rule = ex[0];
    info.excludes = ex.slice(1);
  }
  return info;
}

function __parseHikerToJq(parse, first) {
  if (parse.includes('&&')) {
    const parses = parse.split('&&');
    const out = [];
    for (let i = 0; i < parses.length; i++) {
      const pss = parses[i].split(' ');
      const ps = pss[pss.length - 1];
      if (!__NOADD_INDEX_RE.test(ps)) {
        if (!first && i >= parses.length - 1) {
          out.push(parses[i]);
        } else {
          out.push(parses[i] + ':eq(0)');
        }
      } else {
        out.push(parses[i]);
      }
    }
    return out.join(' ');
  }
  const pss = parse.split(' ');
  const ps = pss[pss.length - 1];
  if (!__NOADD_INDEX_RE.test(ps) && first) {
    return parse + ':eq(0)';
  }
  return parse;
}

function __applySelector($, current, selector) {
  if (!selector) return current;
  let sel = selector;
  let special = '';
  if (sel.endsWith(':first')) {
    sel = sel.slice(0, -6);
    special = 'first';
  } else if (sel.endsWith(':last')) {
    sel = sel.slice(0, -5);
    special = 'last';
  }
  let res = current === null ? $(sel) : current.find(sel);
  if (special === 'first') res = res.first();
  if (special === 'last') res = res.last();
  return res;
}

function __parseOneRule($, nparse, ret) {
  const info = __getParseInfo(nparse);
  if (!info.rule) return ret;
  let next = __applySelector($, ret, info.rule);
  if (info.hasEq) {
    const len = next.length;
    const idx = info.index < 0 ? len + info.index : info.index;
    next = (idx >= 0 && idx < len) ? next.eq(idx) : $([]);
  }
  if (info.excludes && info.excludes.length > 0 && next.length > 0) {
    next = next.clone();
    for (let i = 0; i < info.excludes.length; i++) {
      if (info.excludes[i]) {
        next.find(info.excludes[i]).remove();
      }
    }
  }
  return next;
}

function __parseDomForUrl(html, rule, addUrl) {
  if (!html || !rule) return '';
  try {
    const $ = __getDoc(html);
    let r = String(rule);
    if (r === 'body&&Text' || r === 'Text') {
      return $.root().text();
    }
    if (r === 'body&&Html' || r === 'Html') {
      return $.html();
    }
    let option = '';
    if (r.includes('&&')) {
      const rs = r.split('&&');
      option = rs[rs.length - 1];
      r = rs.slice(0, rs.length - 1).join('&&');
    }
    r = __parseHikerToJq(r, true);
    const parses = r.split(' ').filter(Boolean);
    let ret = null;
    for (let i = 0; i < parses.length; i++) {
      ret = __parseOneRule($, parses[i], ret);
      if (!ret || ret.length === 0) return '';
    }
    if (!ret || ret.length === 0) return '';
    let result = '';
    if (option) {
      if (option === 'Text') {
        result = ret.text() || '';
      } else if (option === 'Html') {
        result = ret.html() || '';
      } else {
        result = ret.attr(option) || '';
        if (option.toLowerCase().includes('style') && result.includes('url(')) {
          const m = __URL_EXTRACT_RE.exec(result);
          if (m && m[1]) {
            result = m[1].replace(/^['"]|['"]$/g, '');
          }
        }
        if (result && addUrl) {
          if (__URLJOIN_ATTR_RE.test(option) && !__SPECIAL_URL_RE.test(result)) {
            if (result.includes('http')) {
              result = result.substring(result.indexOf('http'));
            } else {
              result = globalThis.joinUrl(addUrl, result);
            }
          }
        }
      }
    } else {
      result = $.html(ret) || '';
    }
    return result;
  } catch (_e) {
    return '';
  }
}

function __parseDomForArray(html, rule) {
  if (!html || !rule) return [];
  try {
    const $ = __getDoc(html);
    const r = __parseHikerToJq(String(rule), false);
    const parses = r.split(' ').filter(Boolean);
    let ret = null;
    for (let i = 0; i < parses.length; i++) {
      ret = __parseOneRule($, parses[i], ret);
      if (!ret || ret.length === 0) return [];
    }
    if (!ret || ret.length === 0) return [];
    const out = [];
    for (let i = 0; i < ret.length; i++) {
      out.push($.html(ret.eq(i)) || '');
    }
    return out;
  } catch (_e) {
    return [];
  }
}

globalThis.pdfh = function (html, rule) {
  return __parseDomForUrl(html, rule, '');
};

globalThis.pd = function (html, rule, addUrl) {
  return __parseDomForUrl(html, rule, addUrl || '');
};

globalThis.pdfa = function (html, rule) {
  return __parseDomForArray(html, rule);
};

globalThis.pdfla = function (html, p1, listText, listUrl, addUrl) {
  const arr = __parseDomForArray(html, p1);
  const out = [];
  for (let i = 0; i < arr.length; i++) {
    const item = arr[i];
    out.push(__parseDomForUrl(item, listText, '').trim() + '$' + __parseDomForUrl(item, listUrl, addUrl || ''));
  }
  return out;
};

// ---------------------------------------------------------------------------
// 5. Crypto Helpers (aesX via bundled CryptoJS; rsaX/rsaEncrypt/rsaDecrypt via host)
// ---------------------------------------------------------------------------
function __padKeyBytes(str) {
  const s = String(str || '');
  const wa = globalThis.CryptoJS.enc.Utf8.parse(s);
  if (wa.sigBytes < 16) {
    const padded = s + '\0'.repeat(16 - wa.sigBytes);
    return globalThis.CryptoJS.enc.Utf8.parse(padded);
  }
  return wa;
}

globalThis.aesX = function (mode, encrypt, input, inBase64, key, iv, outBase64) {
  try {
    const CJS = globalThis.CryptoJS;
    if (!CJS || !CJS.AES) return '';
    const mStr = String(mode || 'AES/CBC/PKCS7').toUpperCase();
    let aesMode = CJS.mode.CBC;
    if (mStr.includes('ECB')) aesMode = CJS.mode.ECB;
    else if (mStr.includes('CFB')) aesMode = CJS.mode.CFB;
    else if (mStr.includes('OFB')) aesMode = CJS.mode.OFB;
    else if (mStr.includes('CTR')) aesMode = CJS.mode.CTR;

    let aesPad = CJS.pad.Pkcs7;
    if (mStr.includes('ZERO')) aesPad = CJS.pad.ZeroPadding;
    else if (mStr.includes('NOPAD')) aesPad = CJS.pad.NoPadding;

    const keyWa = __padKeyBytes(key);
    const cfg = { mode: aesMode, padding: aesPad };
    if (iv !== undefined && iv !== null && String(iv).length > 0) {
      cfg.iv = __padKeyBytes(iv);
    }

    const rawIn = String(input || '');
    if (encrypt) {
      const dataWa = inBase64
        ? CJS.enc.Base64.parse(rawIn.replace(/_/g, '/').replace(/-/g, '+'))
        : CJS.enc.Utf8.parse(rawIn);
      const enc = CJS.AES.encrypt(dataWa, keyWa, cfg);
      return outBase64 ? enc.ciphertext.toString(CJS.enc.Base64) : enc.ciphertext.toString(CJS.enc.Utf8);
    } else {
      const cipherParams = inBase64
        ? CJS.lib.CipherParams.create({ ciphertext: CJS.enc.Base64.parse(rawIn.replace(/_/g, '/').replace(/-/g, '+')) })
        : CJS.lib.CipherParams.create({ ciphertext: CJS.enc.Utf8.parse(rawIn) });
      const dec = CJS.AES.decrypt(cipherParams, keyWa, cfg);
      return outBase64 ? dec.toString(CJS.enc.Base64) : dec.toString(CJS.enc.Utf8);
    }
  } catch (_e) {
    return '';
  }
};

globalThis.rsaX = function (mode, pub, encrypt, input, inBase64, key, outBase64) {
  return __hostCallSync('rsa', JSON.stringify({
    mode: String(mode || 'RSA/ECB/PKCS1Padding'),
    pub: Boolean(pub),
    encrypt: Boolean(encrypt),
    input: String(input || ''),
    inBase64: Boolean(inBase64),
    key: String(key || ''),
    outBase64: Boolean(outBase64)
  }));
};

globalThis.rsaEncrypt = function (data, key, options) {
  const opts = options || {};
  const isPub = (opts.type === undefined ? 1 : opts.type) === 1;
  return globalThis.rsaX(opts.config || 'RSA/ECB/PKCS1Padding', isPub, true, data, false, key, true);
};

globalThis.rsaDecrypt = function (data, key, options) {
  const opts = options || {};
  const isPub = (opts.type === undefined ? 1 : opts.type) === 2;
  return globalThis.rsaX(opts.config || 'RSA/ECB/PKCS1Padding', isPub, false, data, true, key, false);
};

// ---------------------------------------------------------------------------
// 6. Simplified <-> Traditional Chinese Conversion (s2t / t2s)
// ---------------------------------------------------------------------------
globalThis.s2t = function (text) {
  if (!text) return '';
  return __hostCallSync('trans', JSON.stringify({ dir: 's2t', text: String(text) }));
};

globalThis.t2s = function (text) {
  if (!text) return '';
  return __hostCallSync('trans', JSON.stringify({ dir: 't2s', text: String(text) }));
};
