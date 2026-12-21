# Declarative Chinese & CN-strong science, news, IT, Q&A, and dictionary
# engines using SearXNG's built-in `json_engine` and `xpath` drivers.
[
  {
    name = "chinaxiv";
    engine = "xpath";
    shortcut = "cxiv";
    categories = [
      "science"
      "scientific publications"
    ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.7;
    method = "POST";
    search_url = "https://chinaxiv.org/user/search.htm";
    headers."Content-Type" = "application/x-www-form-urlencoded";
    request_body = "keywordbanner={query}";
    results_xpath = "//li[.//h3/a]";
    url_xpath = ".//h3/a/@href";
    title_xpath = ".//h3/a";
    content_xpath = ''.//p[./font[contains(text(),"摘")]]'';
  }
  {
    name = "scidb";
    engine = "json_engine";
    shortcut = "scidb";
    categories = [ "science" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.7;
    paging = true;
    method = "POST";
    search_url = "https://www.scidb.cn/api/sdb-query-service/query?queryCode=&q={query}";
    headers."Content-Type" = "application/json";
    request_body = ''{{"page":{pageno},"size":10}}'';
    results_query = "data/data";
    url_query = "dataSetId";
    url_prefix = "https://www.scidb.cn/en/detail?dataSetId=";
    title_query = "titleZh";
    content_query = "introductionZh";
    title_html_to_text = true;
    content_html_to_text = true;
  }
  {
    name = "zenodo";
    engine = "json_engine";
    shortcut = "zen";
    categories = [
      "science"
      "scientific publications"
    ];
    timeout = 8.0;
    paging = true;
    search_url = "https://zenodo.org/api/records?q={query}&page={pageno}&size=10";
    results_query = "hits/hits";
    url_query = "links/self_html";
    title_query = "metadata/title";
    content_query = "metadata/description";
    content_html_to_text = true;
  }
  # No server-side time filter (probed 2026-11-30): time_range stays unsupported.
  {
    name = "360 news";
    engine = "xpath";
    shortcut = "360n";
    categories = [ "news" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.7;
    paging = true;
    search_url = "https://news.so.com/ns?q={query}&pn={pageno}";
    results_xpath = ''//ul[@id="news"]/li'';
    url_xpath = "./a/@href";
    title_xpath = ".//h3";
    content_xpath = ''.//p[contains(@class,"summary")]'';
    thumbnail_xpath = ".//img/@src";
  }
  # No server-side time filter (probed 2026-11-30): time_range stays unsupported.
  {
    name = "thepaper";
    engine = "json_engine";
    shortcut = "tp";
    categories = [ "news" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.5;
    paging = true;
    method = "POST";
    search_url = "https://api.thepaper.cn/search/web/news";
    headers = {
      "Content-Type" = "application/json";
      Origin = "https://www.thepaper.cn";
      Referer = "https://www.thepaper.cn/";
    };
    request_body = ''{{"word":"{query}","orderType":3,"pageNum":{pageno},"pageSize":10,"searchType":1}}'';
    results_query = "data/list";
    url_query = "contId";
    url_prefix = "https://www.thepaper.cn/newsDetail_forward_";
    title_query = "name";
    content_query = "summary";
    thumbnail_query = "smallPic";
    title_html_to_text = true;
    content_html_to_text = true;
  }
  # No server-side time filter (probed 2026-11-30): time_range stays unsupported.
  {
    name = "wallstreetcn";
    engine = "json_engine";
    shortcut = "wscn";
    categories = [ "news" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.5;
    search_url = "https://api-one-wscn.awtmt.com/apiv1/search/article?query={query}&limit=10";
    results_query = "data/items";
    url_query = "uri";
    title_query = "title";
    content_query = "content";
    title_html_to_text = true;
    content_html_to_text = true;
  }
  {
    name = "cctv news";
    engine = "xpath";
    shortcut = "cctv";
    categories = [ "news" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.5;
    paging = true;
    # datepid (verified 2026-11-30): absent=1=all, 2=day, 3=week, 4=month, 5=year.
    search_url = "https://search.cctv.com/search.php?qtext={query}&type=web&page={pageno}{time_range}";
    results_xpath = ''//div[contains(@class,"outer")]//li[.//h3]'';
    url_xpath = ".//h3//span/@lanmu1";
    title_xpath = ".//h3//a";
    content_xpath = ''.//p[contains(@class,"bre")]'';
    time_range_support = true;
    time_range_url = "&datepid={time_range_val}";
    time_range_map = {
      day = 2;
      week = 3;
      month = 4;
      year = 5;
    };
  }
  {
    name = "csdn";
    engine = "json_engine";
    shortcut = "csdn";
    categories = [ "it" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.7;
    paging = true;
    search_url = "https://so.csdn.net/api/v3/search?q={query}&t=all&p={pageno}&s=0{time_range}&platform=pc";
    results_query = "result_vos";
    url_query = "url";
    title_query = "title";
    content_query = "description";
    title_html_to_text = true;
    content_html_to_text = true;
    time_range_support = true;
    time_range_url = "&tm={time_range_val}";
    time_range_map = {
      day = 1;
      week = 7;
      month = 30;
      year = 365;
    };
  }
  # Juejin pagination uses an opaque server cursor token rather than a numeric
  # offset (integer cursors return `err_no: 2, data: null`), so keep paging off.
  {
    name = "juejin";
    engine = "json_engine";
    shortcut = "jj";
    categories = [ "it" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.7;
    method = "POST";
    search_url = "https://api.juejin.cn/search_api/v1/search";
    headers."Content-Type" = "application/json";
    request_body = ''{{"key_word":"{query}","id_type":2,"cursor":"0","limit":10,"search_type":0,"sort_type":0}}'';
    results_query = "data";
    url_query = "result_model/article_info/article_id";
    url_prefix = "https://juejin.cn/post/";
    title_query = "result_model/article_info/title";
    content_query = "result_model/article_info/brief_content";
    title_html_to_text = true;
    content_html_to_text = true;
  }
  {
    name = "v2ex";
    engine = "json_engine";
    shortcut = "v2ex";
    categories = [
      "it"
      "q&a"
    ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.5;
    paging = true;
    first_page_num = 0;
    page_size = 10;
    search_url = "https://www.sov2ex.com/api/search?q={query}&from={pageno}&size=10";
    results_query = "hits";
    url_query = "_id";
    url_prefix = "https://www.v2ex.com/t/";
    title_query = "_source/title";
    content_query = "_source/content";
  }
  {
    name = "youdao";
    engine = "json_engine";
    shortcut = "youdao";
    categories = [ "dictionaries" ];
    network = "direct";
    language = "zh";
    timeout = 8.0;
    weight = 0.7;
    search_url = "https://dict.youdao.com/suggest?q={query}&num=10&doctype=json";
    results_query = "data/entries";
    url_query = "entry";
    url_prefix = "https://www.youdao.com/result?lang=en&word=";
    title_query = "entry";
    content_query = "explain";
  }
]
