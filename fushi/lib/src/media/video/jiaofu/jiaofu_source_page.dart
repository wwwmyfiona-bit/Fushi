import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/jiaofu/jiaofu_logic.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

/// 打开教父站页（在线资源库的「教父站」条目与 TMDB 海报菜单共用这一个入口）。
Future<void> openJiaofuSource(BuildContext context, {String initialQuery = ''}) {
  return Navigator.of(context).push<void>(
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => JiaofuSourcePage(initialQuery: initialQuery),
    ),
  );
}

/// 在线服务条目里教父站的 link 指向它自己的首页：点「打开」时进应用内页，而不是外部浏览器。
bool isJiaofuServiceLink(Uri uri) => isJiaofuHost(uri);

/// 教父站（在线影视源）页：站内搜索 → 详情（默认奇异线路）→ 播放页嗅探 → 内部播放器。
///
/// - 登录态：WebView 的 CookieManager 持久化，用户在本页（或站内登录页）登录一次即可；
///   代码里不保存、不打印任何账号 / Cookie / 令牌。
/// - 嗅探：`shouldInterceptRequest` 接这个 WebView 的全部请求，把 `.m3u8/.mpd/.mp4`
///   收进 [_sniffed]（去重、排序见 [rankJiaofuMediaUrls]）。
/// - 播放：选一条嗅探结果 → [UrlStreamVideoClient]（带 Referer / UA / Cookie）→
///   [VideoFushiPage.neutralizedRemote]，字幕与查词挖矿走既有的播放页。
class JiaofuSourcePage extends ConsumerStatefulWidget {
  const JiaofuSourcePage({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  ConsumerState<JiaofuSourcePage> createState() => _JiaofuSourcePageState();
}

/// 播放页线路下拉（`<select>`）选择「奇异」的脚本；返回 `{picked: '…'}`。
///
/// 2026-12-24 实测：`/py/<id>/1` 的线路是页内 select，默认选中「暴风」(0)，
/// 「奇异」是第 3 项 (2)。这里按 option 文本找「奇异」；没有就选第一项。
const String _kJiaofuSelectLineScript = r'''
(function(){
  var out={picked:''};
  var sels=document.querySelectorAll('select');
  for(var i=0;i<sels.length;i++){
    var s=sels[i], opts=s.options, idx=-1;
    for(var j=0;j<opts.length;j++){
      if((opts[j].textContent||'').indexOf('奇异')>=0){idx=j;break;}
    }
    if(idx<0 && opts.length>0) idx=0;
    if(opts.length>0){
      s.selectedIndex=idx;
      s.value=opts[idx].value;
      s.dispatchEvent(new Event('input',{bubbles:true}));
      s.dispatchEvent(new Event('change',{bubbles:true}));
      out.picked=(opts[idx].textContent||'').replace(/\s+/g,' ').trim();
    }
  }
  return JSON.stringify(out);
})()
''';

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

  @override
  void initState() {
    super.initState();
    _query.text = widget.initialQuery.trim();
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
      await _probeDetail(controller);
    } else if (path.startsWith('/py/')) {
      await _probePlay(controller);
    } else if ((uri.queryParameters['q'] ?? '').trim().isNotEmpty) {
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
  }

  Future<void> _probeDetail(InAppWebViewController controller) async {
    final dynamic text = await _eval(
      controller,
      'document.body ? document.body.innerText : ""',
    );
    final List<String> lines = text is String
        ? parseJiaofuLineNames(text)
        : const <String>[];
    final String? preferred = pickJiaofuPreferredLine(lines);
    if (!mounted) return;
    setState(() {
      _hits = const <JiaofuSearchHit>[];
      _lines = lines;
      _activeLine = preferred;
      _episodes = const <JiaofuEpisode>[];
    });
    if (preferred != null) {
      await _clickLine(controller, preferred);
    }
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await _probeEpisodes(controller);
  }

  Future<void> _probeEpisodes(InAppWebViewController controller) async {
    final dynamic html = await _eval(
      controller,
      'document.documentElement.outerHTML',
    );
    if (html is! String) return;
    final List<JiaofuEpisode> episodes = parseJiaofuEpisodesHtml(html);
    if (!mounted) return;
    setState(() => _episodes = episodes);
  }

  Future<void> _clickLine(InAppWebViewController controller, String name) async {
    final String js =
        '(function(){'
        'var nodes=document.querySelectorAll("a,button,li,span,div");'
        'var target=${jsonEncode(name)};'
        'for(var i=0;i<nodes.length;i++){'
        'var t=(nodes[i].textContent||"").replace(/\\s+/g," ").trim();'
        'if(t.indexOf(target)>=0 && t.length<24){nodes[i].click();return "clicked";}'
        '}'
        'return "none";'
        '})()';
    await _eval(controller, js);
  }

  Future<void> _onLineTapped(String line) async {
    final InAppWebViewController? controller = _web;
    if (controller == null) return;
    setState(() => _activeLine = line);
    await _clickLine(controller, line);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await _probeEpisodes(controller);
  }

  Future<void> _probePlay(InAppWebViewController controller) async {
    final dynamic result = await _eval(controller, _kJiaofuSelectLineScript);
    if (result is! String || result.isEmpty) return;
    try {
      final dynamic decoded = jsonDecode(result);
      if (decoded is Map && decoded['picked'] is String) {
        final String picked = (decoded['picked'] as String).trim();
        if (picked.isNotEmpty && mounted) {
          setState(() => _activeLine = picked);
        }
      }
    } on Object {
      // 返回不是 JSON：站点改版时只是拿不到线路名，嗅探不受影响。
    }
  }

  Future<void> _playMedia(String url) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return;
    String cookie = '';
    try {
      final List<Cookie> cookies = await CookieManager.instance().getCookies(
        url: WebUri.uri(uri),
      );
      cookie = cookies.map((Cookie c) => '${c.name}=${c.value}').join('; ');
    } on Object {
      cookie = '';
    }
    final Map<String, String> headers = <String, String>{
      if (_currentUrl.isNotEmpty) 'Referer': _currentUrl,
      if (_userAgent.isNotEmpty) 'User-Agent': _userAgent,
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };
    final UrlStreamVideoClient client = UrlStreamVideoClient(
      streamUrl: url,
      httpHeaderFields: headers,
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
    if (!mounted) return;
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
            return ListTile(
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
          IconButton(
            tooltip: '站点首页 / 站内登录',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => _openUri(Uri.parse('$kJiaofuOrigin/')),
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
                IconButton(
                  tooltip: '搜索',
                  icon: const Icon(Icons.search),
                  onPressed: _submitSearch,
                ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              children: <Widget>[
                InAppWebView(
                  initialUrlRequest: URLRequest(
                    url: WebUri.uri(jiaofuSearchUri(_query.text)),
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
