// 教父站（在线影视源）的静态地址与纯解析逻辑。
//
// 本文件不碰网络 / WebView / Flutter：站内搜索 URL、搜索结果 / 线路 / 剧集解析、
// 精确匹配、嗅探识别与排序都在这里，页面（jiaofu_source_page.dart）只做接线，
// 单测直接打这些函数。
//
// 站点事实（2026-12-24/25 Termux 安全浏览器实测）：
// - 站内搜索是 `/search?q=<enc>`（`/?q=` 只是首页）；每页 15 条，`&page=N` 翻页；
// - 搜索卡片：`div.v5d` → 海报 `a[href="/mv/<id>"]`（img data-src）+ 标题锚点
//   文本形如「蜘蛛侠 Spider-Man (2002)」（`<em>` 高亮，textContent 拼起来仍是全名）；
// - 详情页 `/mv/<id>` 的线路是 `<select>`（option 文本「暴风线路(1)」…「奇异线路(1)」…），
//   `selectedIndex` + change 才会换线路；换完正片链接变成 `/py/<id>/1`；
// - 播放页 `/py/<id>/1` 的线路也是 `<select>`，默认选中链接对应的那条线；
//   真实媒体是 hls.js 请求的 `.m3u8`（分片是「28×28 PNG 头 + MPEG-TS」，见
//   jiaofu_stream_relay.dart）。

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// 教父站 origin。
const String kJiaofuOrigin = 'https://www.xn--wcv59z.com';

/// 用户指定的默认线路关键字：优先选名字里带「奇异」的线路，没有就第一条。
const String kJiaofuPreferredLineKeyword = '奇异';

/// 站内搜索地址：`/search?q=<enc>`（空查询回首页）。
Uri jiaofuSearchUri(String query) {
  final String q = query.trim();
  if (q.isEmpty) return Uri.parse('$kJiaofuOrigin/');
  return Uri.parse('$kJiaofuOrigin/search?q=${Uri.encodeQueryComponent(q)}');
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

  /// 卡片文本去掉年份后缀后的片名（中英并列时含原名，如「蜘蛛侠 Spider-Man」）。
  final String title;
  final String? year;
  final String? posterUrl;

  @override
  String toString() => 'JiaofuSearchHit($path, $title, $year)';
}

final RegExp _kMvHref = RegExp(r'/mv/([A-Za-z0-9]+)');
final RegExp _kYearSuffix = RegExp(r'[（(]\s*((?:19|20)\d{2})\s*[)）]\s*$');
final RegExp _kLineLabel = RegExp(r'([^\s()（）]{1,12}?线路)\s*[（(]\s*\d+\s*[)）]');
final RegExp _kLineCountSuffix = RegExp(r'\s*[（(]\s*\d+\s*[)）]\s*$');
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

String? _mvPathOf(String href) {
  final RegExpMatch? match = _kMvHref.firstMatch(href);
  if (match == null) return null;
  return '/mv/${match.group(1)}';
}

/// 解析站内搜索结果页：`a[href*="/mv/"]` 卡片 → 海报 / 标题 / 年份（按路径去重，保序）。
///
/// 真实 DOM（2026-12-25 实测）：海报锚点没有文本，标题锚点文本是
/// 「蜘蛛侠 Spider-Man (2002)」；年份取末尾括号。没文本的锚点只贡献海报。
List<JiaofuSearchHit> parseJiaofuSearchHtml(String htmlText) {
  if (htmlText.trim().isEmpty) return const <JiaofuSearchHit>[];
  final dom.Document doc = html_parser.parse(htmlText);
  final List<dom.Element> anchors = doc.querySelectorAll('a[href]');

  final Map<String, String> posters = <String, String>{};
  for (final dom.Element anchor in anchors) {
    final String? path = _mvPathOf(anchor.attributes['href'] ?? '');
    if (path == null) continue;
    final String? poster = _posterOf(anchor);
    if (poster != null && poster.isNotEmpty) {
      final String resolved = poster;
      posters.putIfAbsent(path, () => resolved);
    }
  }

  final Map<String, JiaofuSearchHit> seen = <String, JiaofuSearchHit>{};
  for (final dom.Element anchor in anchors) {
    final String? path = _mvPathOf(anchor.attributes['href'] ?? '');
    if (path == null) continue;
    final String text = _squashSpace(anchor.text);
    if (text.isEmpty) continue;
    if (seen.containsKey(path)) continue;
    String title = text;
    String? year;
    final RegExpMatch? match = _kYearSuffix.firstMatch(text);
    if (match != null) {
      year = match.group(1);
      title = text.substring(0, match.start).trim();
    }
    seen[path] = JiaofuSearchHit(
      path: path,
      title: title,
      year: year,
      posterUrl: posters[path],
    );
  }
  return seen.values.toList(growable: false);
}

/// 线路下拉的 option 文本（`暴风线路(1)`）→ 线路名（`暴风线路`），保序去重。
List<String> parseJiaofuLineOptionNames(Iterable<String> optionTexts) {
  final List<String> names = <String>[];
  final Set<String> seen = <String>{};
  for (final String raw in optionTexts) {
    final String text = _squashSpace(raw);
    if (text.isEmpty) continue;
    final String name = text.replaceAll(_kLineCountSuffix, '').trim();
    if (name.isNotEmpty && seen.add(name)) names.add(name);
  }
  return names;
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

// ---------------------------------------------------------------------------
// 精确匹配（2026-12-25 Termux 用真实站内结果验证；规则与 work/t12_match_test.py 一致）
// ---------------------------------------------------------------------------

/// 「常见后缀差异」：只在整体末尾剥离（全小写）。
const List<String> _kJiaofuTitleQualifiers = <String>[
  '国语版',
  '粤语版',
  '普通话版',
  '国语',
  '粤语',
  '中文字幕',
  '中字',
  '高清',
  '超清',
  '蓝光',
  '未删减版',
  '加长版',
  '导演剪辑版',
  '剧场版',
  '电影版',
  '完整版',
  'hd',
  'tc',
  'ts',
];

final RegExp _kJiaofuTitlePunct = RegExp(
  r'''[\s\u3000·•・:：\-—–_/\\|,，.。!！?？()（）\[\]【】<>《》"“”'‘’`~＆&]+''',
);

/// 规范化片名：小写 → 去空白 / 标点 → 剥掉常见画质 / 语言后缀。
///
/// 只做「整体相等」比较，**不做子串匹配**（「蜘蛛侠」不会命中「蜘蛛侠：英雄无归」）。
String normalizeJiaofuTitle(String value) {
  String s = value.toLowerCase().replaceAll(_kJiaofuTitlePunct, '');
  for (final String qualifier in _kJiaofuTitleQualifiers) {
    if (s.length > qualifier.length && s.endsWith(qualifier)) {
      s = s.substring(0, s.length - qualifier.length);
    }
  }
  return s;
}

/// 候选片名：整串 + 首段 + 余段（中英并列时拆出中文片名 / 原名）。
List<String> jiaofuTitleCandidates(String title) {
  final String s = _squashSpace(title);
  if (s.isEmpty) return const <String>[];
  final List<String> parts = s.split(' ');
  final List<String> out = <String>[s];
  if (parts.length > 1) {
    out.add(parts.first);
    out.add(parts.sublist(1).join(' '));
  }
  return out;
}

/// 从 TMDB 详情带进教父站页的匹配依据（片名 / 原名 / 发行年份）。
class JiaofuSearchSeed {
  const JiaofuSearchSeed({
    required this.title,
    this.originalTitle,
    this.year,
    this.aliases = const <String>[],
  });

  final String title;
  final String? originalTitle;
  final int? year;
  final List<String> aliases;

  @override
  String toString() => 'JiaofuSearchSeed($title, $originalTitle, $year)';
}

enum JiaofuMatchStatus { matched, noYear, noTitle, noExact, ambiguous }

class JiaofuMatchResult {
  const JiaofuMatchResult(
    this.status, {
    this.hit,
    this.reason = '',
    this.candidateCount = 0,
  });

  final JiaofuMatchStatus status;
  final JiaofuSearchHit? hit;
  final String reason;
  final int candidateCount;

  bool get matched => status == JiaofuMatchStatus.matched;

  @override
  String toString() => 'JiaofuMatchResult($status, ${hit?.path}, $reason)';
}

/// 精确匹配：年份必须相等（没有年份 → 不自动进）；候选片名规范化后与
/// {片名, 原名, aliases} 全等；恰好 1 条 → matched；0 条 / 多条 → 停下列表。
JiaofuMatchResult matchJiaofuExact({
  required List<JiaofuSearchHit> hits,
  required JiaofuSearchSeed seed,
}) {
  final int? year = seed.year;
  if (year == null) {
    return const JiaofuMatchResult(
      JiaofuMatchStatus.noYear,
      reason: '没有发行年份，不自动进入：请在结果列表里手动选',
    );
  }
  final Set<String> targets = <String>{};
  for (final String raw in <String>[
    seed.title,
    seed.originalTitle ?? '',
    ...seed.aliases,
  ]) {
    final String n = normalizeJiaofuTitle(raw);
    if (n.isNotEmpty) targets.add(n);
  }
  if (targets.isEmpty) {
    return const JiaofuMatchResult(
      JiaofuMatchStatus.noTitle,
      reason: '片名为空，不自动进入：请在结果列表里手动选',
    );
  }
  final String yearText = year.toString();
  final List<JiaofuSearchHit> exact = <JiaofuSearchHit>[];
  for (final JiaofuSearchHit hit in hits) {
    if (hit.year != yearText) continue;
    final Set<String> candidates = jiaofuTitleCandidates(
      hit.title,
    ).map(normalizeJiaofuTitle).toSet();
    if (candidates.any(targets.contains)) exact.add(hit);
  }
  if (exact.length == 1) {
    return JiaofuMatchResult(JiaofuMatchStatus.matched, hit: exact.single);
  }
  if (exact.isEmpty) {
    return const JiaofuMatchResult(
      JiaofuMatchStatus.noExact,
      reason: '站内没有片名+年份都精确匹配的结果，请在结果列表里手动选',
    );
  }
  return JiaofuMatchResult(
    JiaofuMatchStatus.ambiguous,
    reason: '有 ${exact.length} 条同名同年候选，请在结果列表里手动选',
    candidateCount: exact.length,
  );
}

// ---------------------------------------------------------------------------
// 嗅探识别 / 排序 / 分片头
// ---------------------------------------------------------------------------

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

/// 找 MPEG-TS 同步偏移：首个 i 使 bytes[i]==0x47 且 bytes[i+188]==0x47。
///
/// 教父站奇异线路的分片是「28×28 PNG 头(181 字节) + MPEG-TS」：中继剥头用。
/// 找不到（本来就是 TS / 认不出）→ 0（原样回）。
int jiaofuTsSyncOffset(List<int> bytes) {
  final int limit = bytes.length - 188;
  if (limit <= 0) return 0;
  final int end = limit < 4096 ? limit : 4096;
  for (int i = 0; i < end; i++) {
    if (bytes[i] == 0x47 && bytes[i + 188] == 0x47) return i;
  }
  return 0;
}
