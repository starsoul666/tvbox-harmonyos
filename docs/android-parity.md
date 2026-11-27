# Android feature parity map

Source of truth: `/Users/jwli/workspace/github/tvbox`.

## Global app behavior

Android references:

- `base/App.java`
- `util/HawkConfig.java`
- `api/ApiConfig.java`
- `server/*`
- `data/*`, `cache/*`

Parity requirements:

- Keep all persisted settings keys compatible with Android Hawk keys where possible.
- Preserve default values from `App.initParams()`.
- Preserve TV landscape navigation and remote-control focus behavior.
- Preserve source config loading, cache fallback, parse source selection, live URL/EPG extraction, and ad/sniffing rule parsing.
- Preserve local playback history, favorites, search history, and storage drive records.
- Preserve remote control server capabilities where HarmonyOS APIs permit it.

## Activity to Harmony page map

| Android activity | Harmony page | Required behavior |
| --- | --- | --- |
| `HomeActivity` | `pages/Home` | Load source config, top status/network/time, source/category tabs, recommendations, history shortcut, live/search/push/drive/favorite/settings entry buttons. |
| `DetailActivity` | `pages/Detail` | VOD detail, source search, play flag groups, series selection, reverse order, favorite toggle, push URL, description expand/collapse. |
| `PlayActivity` | `pages/Play` | VOD playback, parse switching, next/previous, progress persistence, subtitles, audio tracks, danmu, aspect ratio, background/PiP behavior where supported. |
| `LivePlayActivity` | `pages/Live` | Live channel groups, channel switching, EPG, password/hidden channels, player type, network speed/time display. |
| `SearchActivity` | `pages/Search` | Keyboard input, remote input, search history, source selection, all/none toggle, quick search entry, result navigation. |
| `FastSearchActivity` | `pages/FastSearch` | Multi-source parallel search, result grouping, source filters, incremental updates. |
| `HistoryActivity` | `pages/History` | Playback history list, delete mode, resume playback. |
| `CollectActivity` | `pages/Favorites` | Favorite list, delete mode, detail navigation. |
| `SettingActivity` | `pages/Settings` | Config URL/history, home source, player, codec, scale, DNS, language, theme, backup/restore, reset. |
| `PushActivity` | `pages/Push` | Manual URL push and play. |
| `DriveActivity` | `pages/Drive` | Local, Alist, WebDAV browsing, add/edit/delete storage drive, file playback. |
| `AppsActivity` | `pages/Apps` | Installed app list and launch/uninstall equivalent where HarmonyOS permits it. |
| `GridFragment` (in `HomeActivity`) | `pages/Category` | Category tabs, filter groups, paging, infinite scroll. |

## High-risk Android-only subsystems

These need explicit HarmonyOS design decisions before parity can be claimed:

1. IJK/Exo/Ali/MX/Reex/Kodi player matrix.
2. QuickJS `JsLoader`, Java jar spider loader, and Python `pyramid` loader.
3. XWalk/System WebView sniffing and parse rule execution.
4. Native `p2p`/Thunder libraries.
5. AndServer/NanoHTTPD local proxy and remote control server.
6. Android package manager features in `AppsActivity`.
7. External storage access and backup/restore package format.

## Implementation checkpoints

- P0: Project compiles and launches Home.
- P1: Settings/defaults + config URL loading + config cache.
- P2: JSON/XML source list + category/list/detail/search.
- P3: VOD playback with progress/history/favorites.
- P4: Live TV + EPG.
- P5: Spider/JS/Python/ext source compatibility.
- P6: Drive/WebDAV/Alist + remote push/server.
- P7: Android feature matrix edge cases and TV focus polish.

## Build status

`scripts/verify-build.sh` produces `entry/build/default/outputs/default/entry-default-unsigned.hap`
against HarmonyOS SDK 6.0.2(22).

Note: before this milestone the project had never compiled. `hvigor/hvigor-config.json5` was
schema-invalid, `module.json5` was missing `reason`/`usedScene` for user-grant permissions, and
26 ArkTS strict-mode errors were present. All are fixed.

## Current implemented baseline

### Playback (Play + Live)

- Both screens run on `media.AVPlayer` through `domain/playback/PlaybackSession`, rendering into
  an `XComponent` surface (`components/player/PlayerSurface.ets`).
- **HTTP request headers are actually sent** via `media.createMediaSourceWithUrl(url, headers)`.
  This was the single largest functional gap: the previous ArkUI `Video` component could not send
  headers, so Referer/User-Agent protected sources, WebDAV Basic auth, and Android
  `livePlayHeaders` rules were all silently broken.
- Headers merge in Android order: `playerCfg` snapshot first, then parse-returned headers.
- Play page controls: play/pause, seek, previous/next episode, episode picker, speed
  (0.5x-3x), display scale, audio-track and subtitle-track selection, skip-intro/skip-outro
  with auto-advance, parse switching, and D-pad key handling (left/right seek, up/down episode,
  OK play/pause, Back closes panel).
- Per-VOD player settings persist in the Android-compatible `playerCfg` JSON shape
  (`pl`/`pr`/`ijk`/`sc`/`sp`/`st`/`et` plus a `headers` extension) via `domain/playback/PlayerConfig`.
- Live page injects matched `livePlayHeaders`, supports the optional on-screen clock, and honors
  `LIVE_SKIP_PASSWORD`.

### Settings

Full Android `ModelSettingFragment` parity for the options an ordinary HarmonyOS app can honor:
config URL + load + cache clear + URL history, home source picker, live/EPG URLs,
`HOME_SHOW_SOURCE`, `HOME_DEFAULT_SHOW`, `HOME_REC`, `HOME_NUM`, `PLAY_SCALE`, `PLAY_TYPE`,
`PLAY_RENDER`, `IJK_CODEC`, `BACKGROUND_PLAY_TYPE`, `PLAY_TIME_STEP`, `SHOW_PREVIEW`,
`VIDEO_PURIFY`, all six live settings, `SEARCH_VIEW`, `FAST_SEARCH_MODE`, `HOME_LOCALE`,
`THEME_SELECT`, `DOH_URL`, `PARSE_WEBVIEW`, `DEBUG_OPEN`, plus history/search data clearing.

### Browsing and discovery

- `pages/Category` implements Android `GridFragment`: category tabs, per-category filter groups
  parsed from the config `filters` block, filter selection, paging and infinite scroll.
  Filters encode per Android rules (query params + `f` for type 0/1, base64 `ext` for type 4).
- Home categories are clickable and route into the category page; `HOME_REC=2` shows watch
  history instead of site recommendations; `HOME_DEFAULT_SHOW` launches straight into Live.
- Detail page: play-flag group switching, reverse episode order, last-watched episode
  highlighting, description expand/collapse, favorite toggle, push handoff, and Android-style
  **change source** via multi-site quick search.
- Search page: per-source selection persisted in the Android `SOURCES_FOR_SEARCH` shape
  (`{apiUrl: {siteKey: "1"}}`), all/none toggles, `SEARCH_VIEW` list/thumbnail modes,
  `FAST_SEARCH_MODE`, and search-history reuse.
- History and Favorites: delete mode, clear-all, progress percentage, `HOME_NUM` row limit,
  and poster grid for favorites.
- `THEME_SELECT` now affects all pages: regular pages use the selected HarmonyOS color palette,
  while Play and Live keep the video surface black and apply the palette to control overlays,
  sliders, lists, and status text. `HOME_LOCALE` now switches all page labels: Home, Settings,
  Search, FastSearch, History, Favorites, Push, Drive, Apps, Category, Detail, Play, and Live.

### Data and config

- TVBox JSON config parsing for `sites`, `parses`, `lives`, `flags`, `rules`, `ijk`, `ads`,
  `spider`, `wallpaper`, `jarCache`, `livePlayHeaders`.
- Android image/Base64 embedded config, `;pk;` AES ECB, `2423` AES CBC, `./` relative rewrite,
  and `MD5(apiUrl)` cache fallback under `filesDir`.
- Local JSON persistence for playback history, favorites, search keywords and storage drives.
- Source flow for type=0 XML, type=1 JSON and type=4 API: home, category, detail, search,
  quick search.
- Drive page: Local/Alist/WebDAV browsing, add/edit/delete, sorting, filename filter,
  and WebDAV playback with working Basic auth headers.
- Danmu rendering: Bilibili XML parsing (`DanmuService`), scrolling ArkUI overlay
  (`DanmuOverlay`) synced to `PlaybackSession.currentPositionMs`, configurable
  speed/max-line/alpha/size/color via Android-compatible Hawk keys.
- External subtitle loading: SRT/VTT parsing (`SubtitleService`), timed text overlay
  (`SubtitleOverlay`) with configurable font size, delay, and text style. Subtitle
  URL auto-detected from source `subt`/`subs` play-result fields.

## Known gaps & platform boundaries

### Implemented in Phases 0–4 (full parity with `takagen99/Box`)

1. **QuickJS C++ NAPI JS Spider Engine (`type=3` `.js` / `//bb` / `//DRPY`)** — Compiled into
   `libquickjs_napi.so` (`arm64-v8a`) with QuickJS `2021-03-27` (`BC_VERSION 1`) + TVBox/DRPY
   `COL`/`IC` bytecode support, dedicated per-spider worker threads, deadlock-free ArkTS host
   bridge (`_http`/`http`/`req`, `local.*`, `getProxy`/`js2Proxy`, `pdfh`/`pd`/`pdfa`/`pdfla` via
   bundled `cheerio.min.js`, `aesX` via bundled `crypto-js.js`, `rsaX`/`rsaEncrypt`/`rsaDecrypt`
   via `@ohos.security.cryptoFramework`, `s2t`/`t2s`, and `/proxy?do=js` DRPY/CatVod proxy handler).
   All 8 built-in Android `js/lib/*` modules are packaged in `resources/rawfile/js/lib/`.
2. **WebView Sniffing, AdBlocker, VideoParseRuler, SuperParse & M3U8 Purifier** — Hidden
   `@ohos.web.webview` `WebSniffer` (`type=0` parses, `clickSelector` & host script injection,
   20s timeout), 57+ built-in + config `ads` `AdBlocker`, per-host `VideoParseRuler`
   (`rule`/`filter`/`regex`/`script`), concurrent `SuperParse` (`type=4`) + `JsonParallel` race,
   `M3U8Purifier` (`VIDEO_PURIFY` discontinuity & majority-host stripping), and inline Base64 DASH
   proxy (`/dash/proxy.mpd`).
3. **Embedded Local HTTP Server (`:9978..9998`)** — `@ohos.net.socket` TCP HTTP server with 3-tab
   Web Remote Control UI, `POST /action` (`search`, `push`, `mirror`, `api`, `live`, `epg`, `proxys`),
   `GET /api/updateUrl`, `GET /file/<path>` (`clan://localhost/`), `GET /m3u8`, `GET /dash/*`,
   `GET /media`, `GET /proxy?do=...`, plus QR code & clipboard paste on `Push`.
4. **Full Phone/Tablet Player & Live TV UX** — Touch gestures (double-tap seek/play, hold 3.0x,
   horizontal seek, left brightness, right volume), Screen Lock, always-on HUD, buffering/finish-time
   indicators, Replay, 1-shot auto-retry, Skip intro/outro presets, in-player Danmu settings (with
   top/bottom fixed danmaku), in-player Subtitle settings (SRT/VTT/ASS/TTML, UTF-16/GB18030,
   `assrt.net` online search), `AVSession` media controls & `PiPWindow` Picture-in-Picture, and
   fullscreen Live TV 3-zone drawers with 9-day EPG and `LIVE_CONNECT_TIMEOUT` auto-failover.
5. **Home, Search, FastSearch, Detail, Category, History, Favorites, Drive, Settings, Apps** —
   Full dynamic Home (Douban Hot / Site Rec / Watch History, live clock & network, wallpaper
   refresh/reset, Site Switch modal), Detail preview player (`SHOW_PREVIEW`) + `QuickSearchDialog`
   + `DescDialog` + `PushDialog` + adaptive episode grouping, Tencent hot search & smart-box
   suggestions, 5-worker concurrent streaming search, `DocumentViewPicker` local video picking, and
   full backup/restore/reset.

### Remaining platform / deferred items

1. **Android `.jar` / Dalvik DEX spiders (`csp_*`) & Python `pyramid` spiders** — Dalvik bytecode
   cannot execute natively on HarmonyOS NEXT; JS spiders (`type=3`), JSON (`type=1`), XML (`type=0`),
   and type=4 API sources are fully supported.
2. **Thunder (`libxl_thunder_sdk.so`) & P2P Jianpian (`libp2p.so`)** — Intentionally skipped per
   project scope (proprietary Android-only native SDKs).
3. **Player kernel matrix (IJK / Exo / Ali / MX / Reex / Kodi)** — All playback maps onto HarmonyOS
   `media.AVPlayer` (`XComponent`); Android player-type settings remain persisted for config parity.
4. **Installed-app enumeration and uninstall (`Apps`)** — Restricted by HarmonyOS sandbox; `Apps`
   operates as a manually maintained launcher with bundle lookup, launch, edit, and long-press delete.

### Localization and theme coverage

`HOME_LOCALE` is applied across Home, Settings, Search, FastSearch, History, Favorites, Push,
Drive, Apps, Category, Detail, Play, and Live. `THEME_SELECT` is applied across all pages,
with Play/Live intentionally preserving black video surfaces for playback contrast.
