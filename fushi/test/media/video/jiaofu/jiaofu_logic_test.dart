import 'package:test/test.dart';

import 'package:fushi/src/media/video/jiaofu/jiaofu_logic.dart';

void main() {
  group('教父站 URL', () {
    test('站内搜索用 ?q= 编码', () {
      final Uri uri = jiaofuSearchUri('蜘蛛侠 2002');
      expect(uri.host, 'www.xn--wcv59z.com');
      expect(uri.path, '/');
      expect(uri.queryParameters['q'], '蜘蛛侠 2002');
    });

    test('空查询回首页', () {
      expect(jiaofuSearchUri('   ').toString(), '$kJiaofuOrigin/');
    });

    test('isJiaofuHost 认 www 与裸域', () {
      expect(isJiaofuHost(Uri.parse('https://www.xn--wcv59z.com/mv/Mw47')), isTrue);
      expect(isJiaofuHost(Uri.parse('https://xn--wcv59z.com/')), isTrue);
      expect(isJiaofuHost(Uri.parse('https://example.com/')), isFalse);
    });

    test('相对路径拼成绝对地址', () {
      expect(jiaofuResolveHref('/mv/Mw47').toString(),
          'https://www.xn--wcv59z.com/mv/Mw47');
      expect(jiaofuResolveHref('/py/E6oBz/1').toString(),
          'https://www.xn--wcv59z.com/py/E6oBz/1');
      expect(jiaofuResolveHref('https://other.example/a').toString(),
          'https://other.example/a');
    });
  });

  group('搜索结果解析', () {
    test('抽海报 / 标题 / 年份，按 /mv/ 路径去重', () {
      const String html = '''
<html><body>
<a href="/mv/Mw47"><img data-src="/poster/1.jpg" alt="蜘蛛侠"><h3>蜘蛛侠</h3><span>2002</span></a>
<a href="/mv/abc123"><img src="https://img.example/p.jpg"><div class="title">蜘蛛侠：崭新之日</div><span>2026</span></a>
<a href="/mv/Mw47"><h3>重复卡片</h3></a>
</body></html>
''';
      final List<JiaofuSearchHit> hits = parseJiaofuSearchHtml(html);
      expect(hits, hasLength(2));
      expect(hits[0].path, '/mv/Mw47');
      expect(hits[0].title, '蜘蛛侠');
      expect(hits[0].year, '2002');
      expect(hits[0].posterUrl, 'https://www.xn--wcv59z.com/poster/1.jpg');
      expect(hits[1].path, '/mv/abc123');
      expect(hits[1].title, '蜘蛛侠：崭新之日');
      expect(hits[1].year, '2026');
      expect(hits[1].posterUrl, 'https://img.example/p.jpg');
    });

    test('没有 /mv/ 链接 → 空列表（调用方降级成直接看网页）', () {
      expect(parseJiaofuSearchHtml('<html><body>nothing</body></html>'), isEmpty);
      expect(parseJiaofuSearchHtml(''), isEmpty);
    });
  });

  group('线路', () {
    test('从可见文本里抽线路名', () {
      const String text = '在线15\n在线播放\n暴风线路(1)\n如意线路(1)\n奇异线路(1)\n天堂线路(1)\n';
      expect(
        parseJiaofuLineNames(text),
        <String>['暴风线路', '如意线路', '奇异线路', '天堂线路'],
      );
    });

    test('默认线路：奇异优先，无奇异取第一条', () {
      expect(
        pickJiaofuPreferredLine(<String>['暴风线路', '如意线路', '奇异线路']),
        '奇异线路',
      );
      expect(
        pickJiaofuPreferredLine(<String>['暴风线路', '如意线路']),
        '暴风线路',
      );
      expect(pickJiaofuPreferredLine(<String>[]), isNull);
    });
  });

  group('剧集解析', () {
    test('抽 /py/ 链接并按 href 去重', () {
      const String html = '''
<html><body>
<a href="/py/E6oBz/1">HD中字</a>
<a href="/py/E6oBz/1">HD中字</a>
<a href="/py/E6oBz/2">HD中字 2</a>
</body></html>
''';
      final List<JiaofuEpisode> episodes = parseJiaofuEpisodesHtml(html);
      expect(episodes, hasLength(2));
      expect(episodes[0].href, '/py/E6oBz/1');
      expect(episodes[0].label, 'HD中字');
      expect(episodes[1].href, '/py/E6oBz/2');
    });
  });

  group('嗅探识别', () {
    test('按 path 后缀认 m3u8 / mpd / mp4（query 不影响）', () {
      expect(
        jiaofuMediaKindOf(
          'https://c1.bfedge3eu261208.com/video/zhizhuxia/HD%E4%B8%AD%E5%AD%97/index.m3u8',
        ),
        JiaofuMediaKind.hls,
      );
      expect(
        jiaofuMediaKindOf('https://cdn.example/a/b.m3u8?token=1&x=2'),
        JiaofuMediaKind.hls,
      );
      expect(jiaofuMediaKindOf('https://cdn.example/a/b.mp4?sig=x'),
          JiaofuMediaKind.mp4);
      expect(jiaofuMediaKindOf('https://cdn.example/a/b.mpd'),
          JiaofuMediaKind.dash);
      expect(jiaofuMediaKindOf('https://www.xn--wcv59z.com/mv/Mw47'), isNull);
      expect(jiaofuMediaKindOf('not a url'), isNull);
    });

    test('过滤非媒体、去重、主 playlist 优先、预告降权', () {
      final List<String> ranked = rankJiaofuMediaUrls(<String>[
        'https://cdn.example/trailer.mp4',
        'https://cdn.example/x/index.m3u8',
        'https://cdn.example/x/index.m3u8',
        'https://cdn.example/page.html',
        'https://cdn.example/x/seg-1.m3u8',
      ]);
      expect(ranked, hasLength(3));
      expect(ranked[0], 'https://cdn.example/x/index.m3u8');
      expect(ranked[1], 'https://cdn.example/x/seg-1.m3u8');
      expect(ranked[2], 'https://cdn.example/trailer.mp4');
    });

    test('空输入 → 空列表', () {
      expect(rankJiaofuMediaUrls(const <String>[]), isEmpty);
    });
  });
}
