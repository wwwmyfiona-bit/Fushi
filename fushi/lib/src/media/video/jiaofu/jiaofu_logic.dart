// 教父站（在线影视源）的静态地址与纯解析逻辑。
//
// 本文件不碰网络 / WebView / Flutter：站内搜索 URL、搜索结果 / 线路 / 剧集解析、
// 嗅探识别与排序都在这里，页面（jiaofu_source_page.dart）只做接线，单测直接打这些函数。
//
// 站点事实（2026-12-24 噜噜实测）：
// - 首页搜索表单是 GET，参数名 `q`：`/?q=蜘蛛侠`；
// - 搜索结果是 `/mv/<id>` 链接的卡片（海报 / 标题 / 年份）；
// - 详情页 `/mv/<id>` 的「在线」页签按线路分组（`暴风线路(1)` … `奇异线路(1)` …）；
// - 播放页 `/py/<id>/1` 的线路是页内 `<select>`（暴风(0) / 如意(1) / 奇异(2) …，默认暴风），
//   视频用 hls.js（`<video>` 是 blob:），真实媒体是页面请求的 `.m3u8` 直链。

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// 教父站 origin。
const String kJiaofuOrigin = 'https://www.xn--wcv59z.com';

/// 用户指定的默认线路关键字：优先选名字里带「奇异」的线路，没有就第一条。
const String kJiaofuPreferredLineKeyword = '奇异';

/// 站内搜索地址（空查询回首页）。
Uri jiaofuSearchUri(String query) {
  final String q = query.trim();
  if (q.isEmpty) return Uri.parse('$kJiaofuOrigin/');
  return Uri.parse('$kJiaofuOrigin/?q=${Uri.encodeQueryComponent(q)}');
}

/// 是否教父站自己的域名（www 与裸域都算）。
bool isJiaofuHost(Uri uri) {
  final String host = uri.host.toLowerCase();
  return host == 'www.xn--wcv59z.com' || host == 'xn--wcv59z.com';
}

/// 把站内相对路径（`/mv/xxx`、`/py/xxx/1`）拼成绝对地址；已是绝对地址原样返回。
Uri jiaofuResolveHref(String href) {
  final String trimmed = href.trim();
  if (trimmed.isEmpty) return Uri.parse('$kJiaofuOrigin/');
  final Uri? parsed = Uri.tryParse(trimmed);
  if (parsed != null && parsed.hasScheme) return parsed;
  final String path = trimmed.startsWith('/') ? trimmed : '/$trimmed';
  return Uri.parse(kJiaofuOrigin).resolve(path);
}

/// 搜索结果里的一条作品卡片。
class JiaofuSearchHit {
  const JiaofuSearchHit({
    required this.path,
    required this.title,
    this.year,
    this.posterUrl,
  });

  /// 站内相对路径，如 `/mv/Mw47`。
  final String path;
  final String title;
  final String? year;
  final String? posterUrl;

  @override
  String toString() => 'JiaofuSearchHit($path, $title, $year)';
}

final RegExp _kMvHref = RegExp(r'/mv/([A-Za-z0-9]+)');
final RegExp _kYear = RegExp(r'(?:19|20)\d{2}');
final RegExp _kLineLabel = RegExp(r'([^\s()（）]{1,12}?线路)\s*[（(]\s*\d+\s*[）)]');
final RegExp _kStyleUrl = RegExp(r'''url\(\s*['"]?([^'")]+)['"]?\s*\)''');

String _squashSpace(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

String _absolutePosterUrl(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return '';
  if (value.startsWith('data:')) return '';
  if (value.startsWith('//')) return 'https:$value';
  if (value.startsWith('/')) return '$kJiaofuOrigin$value';
  return value;
}

String? _posterOf(dom.Element anchor) {
  final dom.Element? img = anchor.querySelector('img');
  if (img != null) {
    for (final String attr in <String>[
      'data-src',
      'data-original',
      'data-lazy-src',
      'data-echo',
      'src',
    ]) {
      final String value = _absolutePosterUrl(img.attributes[attr] ?? '');
      if (value.isNotEmpty) return value;
    }
  }
  final dom.Element? styled = anchor.querySelector('[style]');
  if (styled != null) {
    final RegExpMatch? match =
        _kStyleUrl.firstMatch(styled.attributes['style'] ?? '');
    if (match != null) {
      final String value = _absolutePosterUrl(match.group(1) ?? '');
      if (value.isNotEmpty) return value;
    }
  }
  return null;
}

String _titleOf(dom.Element anchor) {
  for (final String selector in <String>[
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    '.title',
    '.name',
    '[class*=title]',
    '[class*=name]',
  ]) {
    final dom.Element? el = anchor.querySelector(selector);
    final String text = _squashSpace(el?.text ?? '');
    if (text.isNotEmpty) return text;
  }
  final dom.Element? img = anchor.querySelector('img');
  final String alt = _squashSpace(img?.attributes['alt'] ?? '');
  if (alt.isNotEmpty) return alt;
  final String text = _squashSpace(anchor.text);
  if (text.length <= 30) return text;
  return text.substring(0, 30);
}

/// 解析站内搜索结果页：`a[href*="/mv/"]` 卡片 → 海报 / 标题 / 年份（按路径去重，保序）。
List<JiaofuSearchHit> parseJiaofuSearchHtml(String htmlText) {
  if (htmlText.trim().isEmpty) return const <JiaofuSearchHit>[];
  final dom.Document doc = html_parser.parse(htmlText);
  final Map<String, JiaofuSearchHit> seen = <String, JiaofuSearchHit>{};
  for (final dom.Element anchor in doc.querySelectorAll('a[href]')) {
    final String href = anchor.attributes['href'] ?? '';
    final RegExpMatch? match = _kMvHref.firstMatch(href);
    if (match == null) continue;
    final String path = '/mv/${match.group(1)}';
    if (seen.containsKey(path)) continue;
    final String text = _squashSpace(anchor.text);
    seen[path] = JiaofuSearchHit(
      path: path,
      title: _titleOf(anchor),
      year: _kYear.firstMatch(text)?.group(0),
      posterUrl: _posterOf(anchor),
    );
  }
  return seen.values.toList(growable: false);
}

/// 从详情页 / 播放页的可见文本里抽线路名（`暴风线路(1)` → `暴风线路`），保序去重。
List<String> parseJiaofuLineNames(String pageText) {
  final List<String> names = <String>[];
  final Set<String> seen = <String>{};
  for (final RegExpMatch match in _kLineLabel.allMatches(pageText)) {
    final String name = match.group(1)?.trim() ?? '';
    if (name.isNotEmpty && seen.add(name)) names.add(name);
  }
  return names;
}

/// 默认线路：名字里带「奇异」的优先；没有奇异就第一条；空清单 → null。
String? pickJiaofuPreferredLine(Iterable<String> lineNames) {
  final List<String> names = lineNames
      .map((String name) => name.trim())
      .where((String name) => name.isNotEmpty)
      .toList(growable: false);
  if (names.isEmpty) return null;
  for (final String name in names) {
    if (name.contains(kJiaofuPreferredLineKeyword)) return name;
  }
  return names.first;
}

/// 一条剧集链接（`/py/<id>/<n>`）。
class JiaofuEpisode {
  const JiaofuEpisode({required this.href, required this.label});

  final String href;
  final String label;

  @override
  String toString() => 'JiaofuEpisode($href, $label)';
}

/// 解析页面上的剧集链接：`a[href*="/py/"]`（按 href 去重，保序）。
List<JiaofuEpisode> parseJiaofuEpisodesHtml(String htmlText) {
  if (htmlText.trim().isEmpty) return const <JiaofuEpisode>[];
  final dom.Document doc = html_parser.parse(htmlText);
  final List<JiaofuEpisode> episodes = <JiaofuEpisode>[];
  final Set<String> seen = <String>{};
  for (final dom.Element anchor in doc.querySelectorAll('a[href*="/py/"]')) {
    final String href = (anchor.attributes['href'] ?? '').trim();
    if (href.isEmpty || !seen.add(href)) continue;
    String label = _squashSpace(anchor.text);
    if (label.isEmpty) {
      final List<String> parts = href.split('/');
      label = parts.length >= 3 ? parts[parts.length - 1] : href;
    }
    episodes.add(JiaofuEpisode(href: href, label: label));
  }
  return episodes;
}

/// 可嗅探的媒体类型。
enum JiaofuMediaKind { hls, dash, mp4 }

/// 按 URL 的 path 后缀认媒体类型（query / 片段不影响）。认不出 → null。
JiaofuMediaKind? jiaofuMediaKindOf(String url) {
  final Uri? uri = Uri.tryParse(url.trim());
  if (uri == null) return null;
  final String path = uri.path.toLowerCase();
  if (path.endsWith('.m3u8')) return JiaofuMediaKind.hls;
  if (path.endsWith('.mpd')) return JiaofuMediaKind.dash;
  if (path.endsWith('.mp4')) return JiaofuMediaKind.mp4;
  return null;
}

int _mediaRankScore(String url) {
  final int base = switch (jiaofuMediaKindOf(url)) {
    JiaofuMediaKind.hls => 100,
    JiaofuMediaKind.dash => 60,
    JiaofuMediaKind.mp4 => 50,
    null => -1000,
  };
  final String lower = url.toLowerCase();
  int score = base;
  // 主 playlist（index.m3u8 / master）优先于分片 playlist。
  if (lower.contains('/index.m3u8') || lower.contains('master')) score += 30;
  // 明确像广告 / 预告 / 试看的地址降权（仍保留，用户可在列表里自己选）。
  for (final String bad in <String>[
    'preview',
    'trailer',
    'sample',
    'promo',
    '/ad_',
    '/ads/',
  ]) {
    if (lower.contains(bad)) {
      score -= 40;
      break;
    }
  }
  return score;
}

/// 嗅探结果过滤 + 去重 + 排序：只留媒体地址；主 playlist 优先；广告 / 预告降权；
/// 完全相同的 URL 只留一份（稳定排序）。
List<String> rankJiaofuMediaUrls(Iterable<String> urls) {
  final Set<String> seen = <String>{};
  final List<String> kept = <String>[];
  for (final String raw in urls) {
    final String url = raw.trim();
    if (url.isEmpty || jiaofuMediaKindOf(url) == null) continue;
    if (seen.add(url)) kept.add(url);
  }
  final List<int> order = List<int>.generate(kept.length, (int i) => i);
  order.sort((int a, int b) {
    final int byScore = _mediaRankScore(kept[b]).compareTo(_mediaRankScore(kept[a]));
    if (byScore != 0) return byScore;
    return a.compareTo(b);
  });
  return <String>[for (final int i in order) kept[i]];
}
