/// Resolve gallery operations independently of the selected search site.
String ehSiteOrigin(String? link, {required String fallback}) {
  final host = Uri.tryParse(link ?? '')?.host.toLowerCase();
  if (host == 'exhentai.org' || host == 'www.exhentai.org') {
    return 'https://exhentai.org';
  }
  if (host == 'e-hentai.org' || host == 'www.e-hentai.org') {
    return 'https://e-hentai.org';
  }
  return fallback;
}

String ehSiteApi(String? link, {required String fallback}) =>
    ehSiteOrigin(link, fallback: fallback) == 'https://exhentai.org'
        ? 'https://exhentai.org/api.php'
        : 'https://api.e-hentai.org/api.php';

/// 站点选择（`settings[20]`）的**唯一来源**：'0' = 表站，其余 = 里站。
///
/// 收敛前有四处独立口径：`EhNetwork.ehBaseUrl` / `ehApiUrl`、
/// `comic_source/built_in/ehentai.dart` 的 `searchPageData.createSession`、
/// 以及下游用它拼出的各种 URL。任何一处漂移都会造成
/// "搜索走表站但详情走里站" 这种极难定位的问题，故统一到本函数。
String ehSelectedSiteOrigin({required bool publicSite}) =>
    publicSite ? 'https://e-hentai.org' : 'https://exhentai.org';

/// 与 [ehSelectedSiteOrigin] 同源的 api.php 端点。
String ehSelectedSiteApi({required bool publicSite}) => publicSite
    ? 'https://api.e-hentai.org/api.php'
    : 'https://exhentai.org/api.php';

/// `settings[20]` 的公共编码：'0' 为表站，其余（含空）为里站。
///
/// 与 [ehSiteOrigin] 的 `fallback` 参数语义一致——上游历史行为即
/// "只有显式 '0' 才是表站"，此处不收紧，以免静默改变既有用户的站点选择。
bool ehPublicSiteSelected(String? settingsValue) => settingsValue == '0';
