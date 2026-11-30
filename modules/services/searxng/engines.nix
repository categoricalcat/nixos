# Upstream built-in engine pool overrides.
#
# Routed through Tor by default, using upstream defaults (Brave, DuckDuckGo,
# Bing News, etc.) with dead/blocked entries pruned. Google stays disabled — it
# hands out CAPTCHAs to Tor exit nodes. Mojeek and Startpage stay inactive per
# upstream (CPU-heavy PoW CAPTCHAs). Reuters (HTTP 401) and Wikidata (HTTP 403
# SPARQL + hardcoded 3s timeout) fail over Tor. Radio Browser performs unproxied
# clearnet DNS during init() and fails offline registration. Ahmia and Torch
# require `using_tor_proxy = true` and fail registration without it. Mullvad
# Leta requires a Mullvad VPN.
#
# Chinese & academic engines: free, no-API-key engines with verified burst
# stability are enabled in their upstream categories (no synthetic opt-in
# category — `zh` is a language parameter). Excluded: baidu general (302 to
# seccaptcha-gs.baidu.com even direct), sogou general (302 CAPTCHA direct +
# upstream resp.next_request crash under curl_cffi), sogou wechat (empty direct,
# parsing error over Tor), quark/shenma general (Alibaba X5SEC CAPTCHA on
# burst), toutiao (CAPTCHA + jump redirects), baidu baike (ad spam + redirect
# links), 360 baike (drops to 0 hits after 4 rapid reqs),
# pubscholar/xueshu.baidu/cqvip/paper.edu/wanfang/cnki/cstr
# (auth/403/WAF/CAPTCHA/SPA/bad SSL), qq news/xinhua/cls/huxiu/eastmoney
# (ret 400/403/signed/JSONP-only), and chinaso news (ip control + privacy
# warning #4694).
map
  (name: {
    inherit name;
    network = "${name}-tor";
  })
  [
    "brave"
    "brave.news"
    "duckduckgo news"
  ]
++ [
  {
    name = "duckduckgo";
    engine = "duckduckgo";
    shortcut = "ddg";
    categories = "general";
    disabled = false;
    network = "duckduckgo-tor";
  }
  {
    name = "google scholar";
    engine = "google_scholar";
    shortcut = "gs";
    categories = "science";
    disabled = false;
  }
  {
    name = "arxiv";
    engine = "arxiv";
    shortcut = "ar";
    categories = "science";
    disabled = false;
  }
]
# Disabling by name covers exact names only; the bumped default pool grew
# google cse/news/videos/cse images entries that "google" no longer covers.
++
  map
    (name: {
      inherit name;
      disabled = true;
    })
    [
      "reuters"
      "radio browser"
      "wikidata"
      "google"
      "google cse"
      "google cse images"
      "google news"
      "google videos"
    ]
++
  map
    (name: {
      inherit name;
      inactive = true;
    })
    [
      "ahmia"
      "torch"
    ]
++ [
  # Direct clearnet: timeout, rate-limit, or return empty bodies over Tor.
  # 360search (20s) and crossref (30s) have high upstream timeouts that
  # would inflate searches to max_request_timeout (15s); cap at 8s.
  {
    name = "360search";
    disabled = false;
    network = "direct";
    timeout = 8.0;
    weight = 0.5;
  }
  {
    name = "crossref";
    disabled = false;
    network = "direct";
    timeout = 8.0;
  }
  # Upstream sina defaults to `tp=mix` (video spam) and omits
  # `{time_range}` from search_url despite declaring time_range_support.
  {
    name = "sina";
    disabled = false;
    inactive = false;
    network = "direct";
    timeout = 8.0;
    weight = 0.7;
    search_url = "https://search.sina.com.cn/api/search?q={query}&tp=news&sort=0&page={pageno}&size=10{time_range}";
  }
]
++
  map
    (name: {
      inherit name;
      disabled = false;
      network = "direct";
    })
    [
      "openalex"
      "baidu kaifa"
      "360search videos"
      "quark images"
      "sogou images"
    ]
++ [
  # 100% deduped against duckduckgo in merged runs (QA rounds 5-6): zero
  # unique URLs for one more request slot per search. Disabled engines still
  # run on explicit selection (`!bi`, engines=bing), keeping the CJK
  # auto-locale and bing-only paths available.
  {
    name = "bing";
    disabled = true;
    network = "direct";
  }
]
# Tor-working built-in engines (CN media + zh.wikisource.org).
++
  map
    (name: {
      inherit name;
      disabled = false;
    })
    [
      "wikisource"
      "baidu images"
      "sogou videos"
      "bilibili"
      "acfun"
      "iqiyi"
    ]
