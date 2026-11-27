/**
 * Mirrors Android `AdBlocker.java` + built-in 57 ad hosts from `ApiConfig.java:618`.
 */
const DEFAULT_AD_HOSTS: string[] = [
  'mimg.0c1q0l.cn', 'www.googletagmanager.com', 'www.google-analytics.com',
  'mc.usihnbcq.cn', 'mg.g1mm3d.cn', 'mscs.svaeuzh.cn', 'cnzz.hhttm.top',
  'tp.vinuxhome.com', 'cnzz.mmstat.com', 'www.baihuillq.com', 's23.cnzz.com',
  'z3.cnzz.com', 'c.cnzz.com', 'stj.v1vo.top', 'z12.cnzz.com', 'img.mosflower.cn',
  'tips.gamevvip.com', 'ehwe.yhdtns.com', 'xdn.cqqc3.com', 'www.jixunkyy.cn',
  'sp.chemacid.cn', 'hm.baidu.com', 's9.cnzz.com', 'z6.cnzz.com', 'um.cavuc.com',
  'mav.mavuz.com', 'wofwk.aoidf3.com', 'z5.cnzz.com', 'xc.hubeijieshikj.cn',
  'tj.tianwenhu.com', 'xg.gars57.cn', 'k.jinxiuzhilv.com', 'cdn.bootcss.com',
  'ppl.xunzhuo123.com', 'xomk.jiangjunmh.top', 'img.xunzhuo123.com',
  'z1.cnzz.com', 's13.cnzz.com', 'xg.huataisangao.cn', 'z7.cnzz.com',
  'z2.cnzz.com', 's96.cnzz.com', 'q11.cnzz.com', 'thy.dacedsfa.cn',
  'xg.whsbpw.cn', 's19.cnzz.com', 'z8.cnzz.com', 's4.cnzz.com',
  'f5w.as12df.top', 'ae01.alicdn.com', 'www.92424.cn', 'k.wudejia.com',
  'vivovip.mmszxc.top', 'qiu.xixiqiu.com', 'cdnjs.hnfenxun.com', 'cms.qdwght.com'
];

export class AdBlocker {
  private hosts: Set<string> = new Set(DEFAULT_AD_HOSTS);

  syncFromConfig(configAds: string[]): void {
    this.hosts = new Set(DEFAULT_AD_HOSTS);
    for (const host of configAds) {
      const trimmed = host.trim().toLowerCase();
      if (trimmed.length > 0) {
        this.hosts.add(trimmed);
      }
    }
  }

  isAd(url: string): boolean {
    if (!url || url.length === 0) {
      return false;
    }
    const lower = url.toLowerCase();
    for (const host of this.hosts) {
      if (lower.includes(host)) {
        return true;
      }
    }
    return false;
  }
}

export const adBlocker = new AdBlocker();
