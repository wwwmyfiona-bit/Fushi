import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/jiaofu/jiaofu_logic.dart';
import 'package:fushi/src/media/video/jiaofu/jiaofu_stream_relay.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

/// 打开教父站页（在线资源库的「教父站」条目与 TMDB 海报菜单共用这一个入口）。
///
/// [seed] 非空 = 从 TMDB 作品详情进来：进站自动搜片名，按片名+年份精确匹配后
/// 自动进详情、切奇异、点正片、嗅探、直接进内部播放器；匹配不到就停在结果列表
/// 并显示原因（用户可手点）。
Future<void> openJiaofuSource(BuildContext context, {JiaofuSearchSeed? seed}) {
  return Navigator.of(context).push<void>(
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => JiaofuSourcePage(seed: seed),
    ),
  );
}

/// 在线服务条目里教父站的 link 指向它自己的首页：点「打开」时进应用内页，而不是外部浏览器。
bool isJiaofuServiceLink(Uri uri) => isJiaofuHost(uri);

/// 自动换线路的总次数上限（奇异优先，其后按站内顺序；防死循环）。
const int kJiaofuMaxAutoLineAttempts = 4;

/// 自动流程在播放页等媒体地址的最长等待（毫秒）。
const int kJiaofuAutoMediaWaitMs = 12000;

/// 在详情页把线路 `<select>` 切到 [want]（option 文本包含匹配）；没有就选含「奇异」的，
/// 再没有选第一项。返回 `{picked, index}` JSON 字符串。
///
/// 2026-12-25 实测：详情页的线路是 `<select>`（option 文本「暴风线路(1)」…），
/// `selectedIndex` + change 才会换线路（换完正片链接变成 `/py/<id>/1`）。
String jiaofuSelectLineScript(String want) {
  return '''
(function(){
  var want = ${jsonEncode(want)};
  var sels = document.querySelectorAll('select');
  for (var i = 0; i < sels.length; i++) {
    var s = sels[i], opts = s.options, lineOpts = 0;
    for (var j = 0; j < opts.length; j++) {
      if ((opts[j].textContent || '').indexOf('线路') >= 0) lineOpts++;
    }
    if (!lineOpts) continue;
    var hit = -1;
    for (var j = 0; j < opts.length; j++) {
      if ((opts[j].textContent || '').indexOf(want) >= 0) { hit = j; break; }
    }
    if (hit < 0) {
      for (var j = 0; j < opts.length; j++) {
        if ((opts[j].textContent || '').indexOf('奇异') >= 0) { hit = j; break; }
      }
    }
    if (hit < 0) hit = 0;
    s.selectedIndex = hit;
    s.value = opts[hit].value;
    s.dispatchEvent(new Event('input', {bubbles: true}));
    s.dispatchEvent(new Event('change', {bubbles: true}));
    return JSON.stringify({picked: (opts[hit].textContent || '').replace(/\\s+/g, ' ').trim(), index: hit});
  }
  return JSON.stringify({picked: ''});
})()
''';
}

/// 读页面上所有「线路 select」的 option 文本（返回 `[[…], […]]` JSON）。
const String _kJiaofuLineOptionsScript = r'''
(function(){
  var out = [];
  var sels = document.querySelectorAll('select');
  for (var i = 0; i < sels.length; i++) {
    var opts = sels[i].options, lineOpts = 0, texts = [];
    for (var j = 0; j < opts.length; j++) {
      var t = (opts[j].textContent || '').replace(/\s+/g, ' ').trim();
      texts.push(t);
      if (t.indexOf('线路') >= 0) lineOpts++;
    }
    if (lineOpts) out.push(texts);
  }
  return JSON.stringify(out);
})()
''';

/// 教父站（在线影视源）页：站内搜索 → 详情（默认奇异线路）→ 播放页嗅探 → 内部播放器。
///
/// - 登录态：WebView 的 CookieManager 持久化，用户在本页（或站内登录页）登录一次即可；
///   代码里不保存、不打印任何账号 / Cookie / 令牌。
/// - 嗅探：`shouldInterceptRequest` 接这个 WebView 的全部请求，把 `.m3u8/.mpd/.mp4`
///   收进 [_sniffed]（去重、排序见 [rankJiaofuMediaUrls]）。
/// - 播放：hls 走 [JiaofuStreamRelay] 的本地 loopback 地址（剥 PNG 头 / 改写分片
///   地址）→ [UrlStreamVideoClient] → [VideoFushiPage.neutralizedRemote]。
/// - 自动流程（seed 非空）：自动搜 → 精确匹配 → 自动进详情 → select 切奇异 →
///   点正片 → 嗅探 → 直进播放器；拉流失败自动换下一条线路（上限
///   [kJiaofuMaxAutoLineAttempts]），全失败给提示并保留手动兜底。
class JiaofuSourcePage extends ConsumerStatefulWidget {
  const JiaofuSourcePage({super.key, this.seed});

  final JiaofuSearchSeed? seed;

  @override
  ConsumerState<JiaofuSourcePage> createState() => _JiaofuSourcePageState();
}

class _JiaofuSourcePageState extends ConsumerState<JiaofuSourcePage> {
  final TextEditingController _query = TextEditingController();
  InAppWebViewController? _web;

  String _currentUrl = '';
  String _userAgent = '';
  String _pageTitle = '教父站';

  List<JiaofuSearchHit> _hits = const <JiaofuSearchHit>[];
  List<String> _lines = const <String>[];
  String? _activeLine;
  List<JiaofuEpisode> _episodes = const <JiaofuEpisode>[];

  final List<String> _sniffed = <String>[];
  final Set<String> _seenSniffed = <String>{};

  // ---- 自动流程（从 TMDB 详情「教父站搜索」带 seed 进入）----
  bool _autoMode = false;
  bool _autoEnteredDetail = false;
  bool _autoLinePlanStarted = false;
  String _notice = '';
  String _detailUrl = '';
  List<String> _linePlan = const <String>[];
  int _lineAttempt = 0;
  int? _resumeLineIndex;
  bool _awaitingPlay = false;
  int _autoToken = 0;

  @override
  void initState() {
    super.initState();
    _query.text = widget.seed?.title.trim() ?? '';
    _autoMode = widget.seed != null;
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<dynamic> _eval(InAppWebViewController controller, String source) async {
    try {
      return await controller.evaluateJavascript(source: source);
    } on Object {
      return null;
    }
  }

  void _openUri(Uri uri) {
    final InAppWebViewController? controller = _web;
    if (controller == null) return;
    unawaited(
      controller.loadUrl(urlRequest: URLRequest(url: WebUri.uri(uri))),
    );
  }

  void _submitSearch([String? _]) {
    final String query = _query.text.trim();
    if (query.isEmpty) return;
    _openUri(jiaofuSearchUri(query));
  }

  /// 嗅探：这个 WebView 的每条请求都会过这里；只收 `.m3u8/.mpd/.mp4`，去重。
  void _considerRequest(String url) {
    if (jiaofuMediaKindOf(url) == null) return;
    if (!_seenSniffed.add(url)) return;
    if (!mounted) return;
    setState(() => _sniffed.add(url));
  }

  Future<void> _onLoadStop(InAppWebViewController controller, WebUri? url) async {
    final String href = url?.toString() ?? '';
    if (href.isEmpty) return;
    final Uri? uri = Uri.tryParse(href);
    if (uri == null) return;

    if (_userAgent.isEmpty) {
      final dynamic ua = await _eval(controller, 'navigator.userAgent');
      if (ua is String && ua.trim().isNotEmpty) _userAgent = ua.trim();
    }
    final dynamic title = await _eval(controller, 'document.title');
    if (title is String && title.trim().isNotEmpty) _pageTitle = title.trim();
    if (!mounted) return;

    setState(() => _currentUrl = href);

    final String path = uri.path;
    if (path.startsWith('/mv/')) {
      _detailUrl = href;
      await _probeDetail(controller);
    } else if (path.startsWith('/py/')) {
      _autoLinePlanStarted = false;
      await _probePlay(controller);
      if (_awaitingPlay) _scheduleAutoMediaCheck();
    } else if (path.startsWith('/search') ||
        (uri.queryParameters['q'] ?? '').trim().isNotEmpty) {
      await _probeSearch(controller);
    }
  }

  Future<void> _probeSearch(InAppWebViewController controller) async {
    final dynamic html = await _eval(
      controller,
      'document.documentElement.outerHTML',
    );
    if (html is! String) return;
    final List<JiaofuSearchHit> hits = parseJiaofuSearchHtml(html);
    if (!mounted) return;
    setState(() {
      _hits = hits;
      _lines = const <String>[];
      _episodes = const <JiaofuEpisode>[];
    });

    final JiaofuSearchSeed? seed = widget.seed;
    if (!_autoMode || _autoEnteredDetail || seed == null) return;
    final JiaofuMatchResult result = matchJiaofuExact(hits: hits, seed: seed);
    if (result.matched) {
      _autoEnteredDetail = true;
      _notice = '';
      _openUri(jiaofuResolveHref(result.hit!.path));
      return;
    }
    // 没有精确匹配 / 多候选 / 缺年份：停在结果列表，明示原因，用户可手点。
    setState(() {
      _autoMode = false;
      _notice = result.reason;
    });
  }

  Future<void> _probeDetail(InAppWebViewController controller) async {
    final List<String> lines = await _readLineOptions(controller);
    final String? preferred = pickJiaofuPreferredLine(lines);
    if (!mounted) return;
    setState(() {
      _hits = const <JiaofuSearchHit>[];
      _lines = lines;
      _activeLine = preferred;
      _episodes = const <JiaofuEpisode>[];
    });
    if (preferred != null) {
      await _selectLine(controller, preferred);
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }
    await _probeEpisodes(controller);

    if (_autoMode && _autoEnteredDetail) {
      _linePlan = _buildLinePlan(lines);
      final int? resume = _resumeLineIndex;
      if (resume != null || !_autoLinePlanStarted) {
        _autoLinePlanStarted = true;
        _resumeLineIndex = null;
        await _autoTryLine(resume ?? 0);
      }
    }
  }

  Future<List<String>> _readLineOptions(InAppWebViewController controller) async {
    final dynamic raw = await _eval(controller, _kJiaofuLineOptionsScript);
    final List<String> optionTexts = <String>[];
    if (raw is String && raw.isNotEmpty) {
      try {
        final dynamic decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final dynamic group in decoded) {
            if (group is List) {
              for (final dynamic text in group) {
                if (text is String) optionTexts.add(text);
              }
            }
          }
        }
      } on Object {
        // 返回不是 JSON：退回文本解析。
      }
    }
    final List<String> fromOptions = parseJiaofuLineOptionNames(optionTexts);
    if (fromOptions.isNotEmpty) return fromOptions;
    final dynamic text = await _eval(
      controller,
      'document.body ? document.body.innerText : ""',
    );
    if (text is String) return parseJiaofuLineNames(text);
    return const <String>[];
  }

  List<String> _buildLinePlan(List<String> lines) {
    final String? preferred = pickJiaofuPreferredLine(lines);
    if (preferred == null) return const <String>[];
    final List<String> plan = <String>[preferred];
    for (final String line in lines) {
      if (line != preferred) plan.add(line);
    }
    return plan;
  }

  Future<void> _selectLine(
    InAppWebViewController controller,
    String name,
  ) async {
    final dynamic raw = await _eval(controller, jiaofuSelectLineScript(name));
    if (raw is! String || raw.isEmpty) return;
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map && decoded['picked'] is String) {
        final String picked = (decoded['picked'] as String).trim();
        if (picked.isNotEmpty && mounted) {
          setState(() => _activeLine = name);
        }
      }
    } on Object {
      // 返回不是 JSON：站点改版时只是拿不到线路名，嗅探不受影响。
    }
  }

  Future<List<JiaofuEpisode>> _probeEpisodes(
    InAppWebViewController controller,
  ) async {
    final dynamic html = await _eval(
      controller,
      'document.documentElement.outerHTML',
    );
    if (html is! String) return const <JiaofuEpisode>[];
    final List<JiaofuEpisode> episodes = parseJiaofuEpisodesHtml(html);
    if (mounted) setState(() => _episodes = episodes);
    return episodes;
  }

  Future<void> _onLineTapped(String line) async {
    final InAppWebViewController? controller = _web;
    if (controller == null) return;
    setState(() => _activeLine = line);
    await _selectLine(controller, line);
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    await _probeEpisodes(controller);
  }

  Future<void> _probePlay(InAppWebViewController controller) async {
    final dynamic result = await _eval(
      controller,
      jiaofuSelectLineScript(kJiaofuPreferredLineKeyword),
    );
    if (result is! String || result.isEmpty) return;
    try {
      final dynamic decoded = jsonDecode(result);
      if (decoded is Map && decoded['picked'] is String) {
        final List<String> names = parseJiaofuLineOptionNames(
          <String>[decoded['picked'] as String],
        );
        if (names.isNotEmpty && mounted) {
          setState(() => _activeLine = names.first);
        }
      }
    } on Object {
      // 返回不是 JSON：站点改版时只是拿不到线路名，嗅探不受影响。
    }
  }

  // ---- 自动换线路 ----

  Future<void> _autoTryLine(int index) async {
    if (!mounted) return;
    final InAppWebViewController? controller = _web;
    if (controller == null) return;
    final int limit = _linePlan.length < kJiaofuMaxAutoLineAttempts
        ? _linePlan.length
        : kJiaofuMaxAutoLineAttempts;
    if (index >= limit) {
      _failAuto();
      return;
    }
    _lineAttempt = index;
    setState(() => _activeLine = _linePlan[index]);
    await _selectLine(controller, _linePlan[index]);
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    final List<JiaofuEpisode> episodes = await _probeEpisodes(controller);
    if (!mounted) return;
    if (episodes.isEmpty) {
      await _autoTryLine(index + 1);
      return;
    }
    _awaitingPlay = true;
    _openUri(jiaofuResolveHref(episodes.first.href));
  }

  void _scheduleAutoMediaCheck() {
    final int token = ++_autoToken;
    unawaited(_autoMediaCheckLoop(token));
  }

  Future<void> _autoMediaCheckLoop(int token) async {
    // 按轮询次数等（总时长约 kJiaofuAutoMediaWaitMs），不用截止时刻比较：
    // fushi_seek_landing_guess 把「时钟 + 常量再与时钟比」判为猜 seek 落地。
    const int intervalMs = 1500;
    final int maxChecks = kJiaofuAutoMediaWaitMs ~/ intervalMs;
    for (int check = 0; check < maxChecks; check++) {
      if (!mounted || token != _autoToken || !_awaitingPlay) return;
      await Future<void>.delayed(const Duration(milliseconds: intervalMs));
      if (!mounted || token != _autoToken || !_awaitingPlay) return;
      final List<String> media = rankJiaofuMediaUrls(_sniffed);
      if (media.isEmpty) continue;
      final bool ok = await _verifyMedia(media.first);
      if (!mounted || token != _autoToken) return;
      if (ok) {
        _awaitingPlay = false;
        _autoMode = false;
        await _playMedia(media.first);
      } else {
        _autoNextLine();
      }
      return;
    }
    if (mounted && token == _autoToken && _awaitingPlay) {
      _autoNextLine();
    }
  }

  void _autoNextLine() {
    _awaitingPlay = false;
    final int next = _lineAttempt + 1;
    final int limit = _linePlan.length < kJiaofuMaxAutoLineAttempts
        ? _linePlan.length
        : kJiaofuMaxAutoLineAttempts;
    if (next >= limit) {
      _failAuto();
      return;
    }
    _resumeLineIndex = next;
    if (_detailUrl.isEmpty) {
      _failAuto();
      return;
    }
    _openUri(Uri.parse(_detailUrl));
  }

  void _failAuto() {
    _awaitingPlay = false;
    _autoToken++;
    if (!mounted) return;
    setState(() {
      _autoMode = false;
      _notice = '所有线路都拉流失败，已停下：可手动选线路或点右上角嗅探列表';
    });
    if (_detailUrl.isNotEmpty && _currentUrl != _detailUrl) {
      _openUri(Uri.parse(_detailUrl));
    }
  }

  /// 用播放器同款请求头（Referer / UA）验一下这个媒体地址能不能拉：
  /// 200 且（m3u8 时）正文以 `#EXTM3U` 开头 → 可以进播放器。
  Future<bool> _verifyMedia(String url) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return false;
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final HttpClientRequest req =
          await client.getUrl(uri).timeout(const Duration(seconds: 10));
      if (_currentUrl.isNotEmpty) req.headers.set('Referer', _currentUrl);
      if (_userAgent.isNotEmpty) req.headers.set('User-Agent', _userAgent);
      final HttpClientResponse resp =
          await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        return false;
      }
      if (jiaofuMediaKindOf(url) != JiaofuMediaKind.hls) {
        await resp.drain<void>();
        return true;
      }
      final List<int> head = <int>[];
      await for (final List<int> chunk in resp) {
        head.addAll(chunk);
        if (head.length >= 16) break;
      }
      return String.fromCharCodes(head.take(16)).startsWith('#EXTM3U');
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _playMedia(String url) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return;
    final Map<String, String> headers = <String, String>{
      if (_currentUrl.isNotEmpty) 'Referer': _currentUrl,
      if (_userAgent.isNotEmpty) 'User-Agent': _userAgent,
    };

    // hls 走本地 loopback 中继（剥 PNG 头 / 改写分片地址，见 jiaofu_stream_relay.dart）。
    JiaofuStreamRelay? relay;
    String playUrl = url;
    Map<String, String> playerHeaders = headers;
    if (jiaofuMediaKindOf(url) == JiaofuMediaKind.hls) {
      try {
        relay = await JiaofuStreamRelay.start(
          playlistUrl: url,
          headers: headers,
        );
        playUrl = relay.localPlaylistUrl;
        playerHeaders = const <String, String>{};
      } on Object {
        relay = null;
      }
    }

    final UrlStreamVideoClient client = UrlStreamVideoClient(
      streamUrl: playUrl,
      httpHeaderFields: playerHeaders,
    );
    final VideoBookRepository repo = VideoBookRepository(
      ref.read(fushiDatabaseProvider),
    );
    final String title = _pageTitle.isEmpty
        ? (_query.text.trim().isEmpty ? '教父站' : _query.text.trim())
        : _pageTitle;
    final RemoteVideoInfo info = RemoteVideoInfo(
      id: 'jiaofu:$url',
      title: title,
    );
    if (!mounted) {
      await relay?.close();
      return;
    }
    await Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => VideoFushiPage.neutralizedRemote(
          info: info,
          repo: repo,
          client: client,
        ),
      ),
    );
    await relay?.close();
  }

  void _showSniffSheet(List<String> media) {
    showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: media.length,
          itemBuilder: (BuildContext context, int index) {
            final String url = media[index];
            final Uri? uri = Uri.tryParse(url);
            final List<String> segments = uri?.path.split('/') ?? <String>[];
            final String name = segments.isEmpty ? url : segments.last;
            return FushiListTileControl(
              title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${uri?.host ?? ''} · ${jiaofuMediaKindOf(url)?.name ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Text('播放'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                unawaited(_playMedia(url));
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildHitsPanel() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        elevation: 4,
        child: SizedBox(
          height: 116,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            itemCount: _hits.length,
            itemBuilder: (BuildContext context, int index) {
              final JiaofuSearchHit hit = _hits[index];
              return InkWell(
                onTap: () => _openUri(jiaofuResolveHref(hit.path)),
                child: SizedBox(
                  width: 190,
                  child: Row(
                    children: <Widget>[
                      _posterThumb(hit.posterUrl),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              hit.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                            if (hit.year != null)
                              Text(
                                hit.year!,
                                style: const TextStyle(fontSize: 11),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _posterThumb(String? posterUrl) {
    const Widget placeholder = SizedBox(
      width: 54,
      height: 80,
      child: Icon(Icons.movie_outlined),
    );
    if (posterUrl == null || posterUrl.isEmpty) return placeholder;
    return Image.network(
      posterUrl,
      width: 54,
      height: 80,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => placeholder,
    );
  }

  Widget _buildDetailPanel() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        elevation: 4,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (_lines.isNotEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: <Widget>[
                      for (final String line in _lines)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FushiChoiceChip(
                            label: Text(line),
                            selected: _activeLine == line,
                            onSelected: (_) => unawaited(_onLineTapped(line)),
                          ),
                        ),
                    ],
                  ),
                ),
              if (_episodes.isNotEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: <Widget>[
                      for (final JiaofuEpisode episode in _episodes)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FushiChoiceChip(
                            label: Text(episode.label),
                            selected: false,
                            onSelected: (_) =>
                                _openUri(jiaofuResolveHref(episode.href)),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<String> media = rankJiaofuMediaUrls(_sniffed);
    return Scaffold(
      appBar: AppBar(
        title: const Text('教父站'),
        actions: <Widget>[
          FushiIconButton(
            tooltip: '站点首页 / 站内登录',
            icon: Icons.account_circle_outlined,
            onTap: () => _openUri(Uri.parse('$kJiaofuOrigin/')),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _query,
                    textInputAction: TextInputAction.search,
                    onSubmitted: _submitSearch,
                    decoration: const InputDecoration(
                      hintText: '搜片名（教父站）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                FushiIconButton(
                  tooltip: '搜索',
                  icon: Icons.search,
                  onTap: _submitSearch,
                ),
              ],
            ),
          ),
          if (_notice.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 4, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _notice,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  FushiIconButton(
                    tooltip: '关闭提示',
                    icon: Icons.close,
                    size: 18,
                    onTap: () => setState(() => _notice = ''),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Stack(
              children: <Widget>[
                InAppWebView(
                  initialUrlRequest: URLRequest(
                    url: WebUri.uri(
                      widget.seed != null
                          ? jiaofuSearchUri(widget.seed!.title)
                          : jiaofuSearchUri(_query.text),
                    ),
                  ),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    useShouldInterceptRequest: true,
                    mediaPlaybackRequiresUserGesture: false,
                    sharedCookiesEnabled: true,
                  ),
                  onWebViewCreated: (InAppWebViewController controller) {
                    _web = controller;
                  },
                  onLoadStop: (InAppWebViewController controller, WebUri? url) {
                    unawaited(_onLoadStop(controller, url));
                  },
                  shouldInterceptRequest: (controller, request) async {
                    _considerRequest(request.url.toString());
                    return null;
                  },
                ),
                if (media.isNotEmpty)
                  Positioned(
                    right: 8,
                    top: 8,
                    child: FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>('jiaofu-sniff-button'),
                      onPressed: () => _showSniffSheet(media),
                      icon: const FushiIcon(Icons.wifi_tethering, size: 18),
                      label: Text('嗅探 ${media.length} 条'),
                    ),
                  ),
                if (_hits.isNotEmpty) _buildHitsPanel(),
                if (_lines.isNotEmpty || _episodes.isNotEmpty)
                  _buildDetailPanel(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
