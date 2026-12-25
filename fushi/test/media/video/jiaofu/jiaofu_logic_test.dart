import 'package:test/test.dart';

import 'package:fushi/src/media/video/jiaofu/jiaofu_logic.dart';

/// 2026-12-25 安全浏览器 /search?q= 实抓的卡片文本（已脱敏：无 Cookie/UA/流地址）。
const List<String> _kSpiderManTexts = <String>[
  '蜘蛛侠 Spider-Man (2002)',
  '蜘蛛侠：英雄归来 Spider-Man: Homecoming (2017)',
  '蜘蛛侠：平行宇宙 Spider-Man: Into the Spider-Verse (2018)',
  '蜘蛛侠：英雄远征 Spider-Man: Far from Home (2019)',
  '蜘蛛侠：纵横宇宙 Spider-Man: Across the Spider-Verse (2023)',
  '蜘蛛侠：莲 Spider-Man: Lotus (2023)',
  '蜘蛛侠：崭新之日 Spider-Man: Brand New Day (2026)',
  '蜘蛛侠：英雄无归 Spider-Man: No Way Home (2021)',
  '蜘蛛侠2 Spider-Man 2 (2004)',
  '蜘蛛侠3 Spider-Man 3 (2007)',
  '蜘蛛侠与复仇者联盟：万圣组队 Marvel\'s Spidey and Iron Man: Avengers Team Up! (second spec) (2026)',
  '超凡蜘蛛侠 The Amazing Spider-Man (2012)',
  '超凡蜘蛛侠2 The Amazing Spider-Man 2 (2014)',
  '乐高蜘蛛侠：缠人的毒液 Lego Marvel Spider-Man: Vexed by Venom (2019)',
  '蜘蛛巢城 蜘蛛巣城 (1957)',
];

const List<String> _kDuneTexts = <String>[
  '沙丘 Dune (2021)',
  '沙丘 Dune (1984)',
  '沙丘 La dune (2014)',
  '沙丘 The Sand Dune (2018)',
  '沙丘 The Dunes (2019)',
  '沙丘虫暴 (2021)',
  '沙丘战将 Dune Drifter (2020)',
  '沙丘2 Dune: Part Two (2024)',
  '沙丘3 Dune: Part Three (2026)',
  '沙丘行星 Planet Dune (2021)',
  '沙丘魔蚁 It Came from the Desert (2017)',
  '沙丘奇兵 Dune Warriors (1990)',
  '佐杜洛夫斯基的沙丘 Jodorowsky&#39;s Dune (2013)',
  '无主之地 Borderlands (2024)',
  '沙漠往事 Однажды в Пустыне (2022)',
];

const List<String> _kGodfatherTexts = <String>[
  '教父 The Godfather (1972)',
  '教父2 The Godfather: Part II (1974)',
  '教父3 The Godfather: Part III (1990)',
  '教父之祖 Lucky Luciano (1973)',
  '松江教父 (2023)',
  '神秘教父 Godfather (2022)',
  '东京教父 東京ゴッドファーザーズ (2003)',
  '小教父 The Outsiders (1983)',
];

final RegExp _kYearSuffix = RegExp(r'[（(]\s*((?:19|20)\d{2})\s*[)）]\s*$');

List<JiaofuSearchHit> _hitsFromTexts(List<String> texts) {
  final List<JiaofuSearchHit> out = <JiaofuSearchHit>[];
  for (int i = 0; i < texts.length; i++) {
    final String text = texts[i];
    final RegExpMatch? match = _kYearSuffix.firstMatch(text);
    out.add(
      JiaofuSearchHit(
        path: '/mv/t$i',
        title: match == null ? text : text.substring(0, match.start).trim(),
        year: match?.group(1),
      ),
    );
  }
  return out;
}

void main() {
  group('教父站 URL', () {
    test('站内搜索是 /search?q= 编码', () {
      final Uri uri = jiaofuSearchUri('蜘蛛侠 2002');
      expect(uri.host, 'www.xn--wcv59z.com');
      expect(uri.path, '/search');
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

  group('搜索结果解析（真实 DOM 形状）', () {
    test('标题锚点文本带 (年份)，海报锚点没文字只贡献海报', () {
      const String html = '''
<html><body>
<div class="v5d">
  <div class="img"><a href="/mv/Mw47"><picture><img data-src="https://img.1234cdn.com/img/mv/Mw47/256.webp" alt=""></picture></a></div>
  <div class="text"><b><a class="d16" href="/mv/Mw47"><em>蜘</em><em>蛛</em><em>侠</em> Spider-Man (2002)</a></b>
  <p>电影 / 美国 / 科幻</p></div>
</div>
<div class="v5d">
  <div class="img"><a href="/mv/kdpw"><img data-src="https://img.1234cdn.com/img/mv/kdpw/256.webp"></a></div>
  <div class="text"><b><a class="d16" href="/mv/kdpw">蜘蛛侠：英雄归来 Spider-Man: Homecoming (2017)</a></b></div>
</div>
<a href="/mv/Mw47"><h3>重复卡片</h3></a>
</body></html>
''';
      final List<JiaofuSearchHit> hits = parseJiaofuSearchHtml(html);
      expect(hits, hasLength(2));
      expect(hits[0].path, '/mv/Mw47');
      expect(hits[0].title, '蜘蛛侠 Spider-Man');
      expect(hits[0].year, '2002');
      expect(hits[0].posterUrl, 'https://img.1234cdn.com/img/mv/Mw47/256.webp');
      expect(hits[1].path, '/mv/kdpw');
      expect(hits[1].title, '蜘蛛侠：英雄归来 Spider-Man: Homecoming');
      expect(hits[1].year, '2017');
    });

    test('没有 /mv/ 链接 → 空列表（调用方降级成直接看网页）', () {
      expect(parseJiaofuSearchHtml('<html><body>nothing</body></html>'), isEmpty);
      expect(parseJiaofuSearchHtml(''), isEmpty);
    });
  });

  group('线路', () {
    test('option 文本 → 线路名（去 (N) 后缀）', () {
      expect(
        parseJiaofuLineOptionNames(<String>['暴风线路(1)', '如意线路(1)', '奇异线路(1)']),
        <String>['暴风线路', '如意线路', '奇异线路'],
      );
    });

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

  group('规范化', () {
    test('小写 / 去空白 / 去标点 / 剥后缀', () {
      expect(normalizeJiaofuTitle('蜘蛛侠：英雄归来'), '蜘蛛侠英雄归来');
      expect(normalizeJiaofuTitle('Spider-Man: Homecoming'), 'spidermanhomecoming');
      expect(normalizeJiaofuTitle(' 沙丘 Dune '), '沙丘dune');
      expect(normalizeJiaofuTitle('沙丘 国语版'), '沙丘');
      expect(normalizeJiaofuTitle('蜘蛛侠（2002）'), '蜘蛛侠2002');
    });

    test('候选片名：整串 + 首段 + 余段', () {
      expect(
        jiaofuTitleCandidates('蜘蛛侠 Spider-Man'),
        <String>['蜘蛛侠 Spider-Man', '蜘蛛侠', 'Spider-Man'],
      );
      expect(jiaofuTitleCandidates('沙丘虫暴'), <String>['沙丘虫暴']);
      expect(jiaofuTitleCandidates('   '), isEmpty);
    });
  });

  group('精确匹配（真实站内结果）', () {
    final List<JiaofuSearchHit> spiderMan = _hitsFromTexts(_kSpiderManTexts);
    final List<JiaofuSearchHit> dune = _hitsFromTexts(_kDuneTexts);
    final List<JiaofuSearchHit> godfather = _hitsFromTexts(_kGodfatherTexts);

    test('蜘蛛侠 2002 → 唯一命中 蜘蛛侠 Spider-Man (2002)', () {
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: spiderMan,
        seed: const JiaofuSearchSeed(title: '蜘蛛侠', originalTitle: 'Spider-Man', year: 2002),
      );
      expect(r.matched, isTrue);
      expect(r.hit!.title, '蜘蛛侠 Spider-Man');
      expect(r.hit!.year, '2002');
    });

    test('同名不同年：沙丘 2021 / 1984 各命中各的', () {
      final JiaofuMatchResult a = matchJiaofuExact(
        hits: dune,
        seed: const JiaofuSearchSeed(title: '沙丘', originalTitle: 'Dune', year: 2021),
      );
      expect(a.matched, isTrue);
      expect(a.hit!.year, '2021');
      final JiaofuMatchResult b = matchJiaofuExact(
        hits: dune,
        seed: const JiaofuSearchSeed(title: '沙丘', originalTitle: 'Dune', year: 1984),
      );
      expect(b.matched, isTrue);
      expect(b.hit!.year, '1984');
      expect(a.hit!.path, isNot(b.hit!.path));
    });

    test('同名但年份不存在 → noExact', () {
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: dune,
        seed: const JiaofuSearchSeed(title: '沙丘', originalTitle: 'Dune', year: 1999),
      );
      expect(r.matched, isFalse);
      expect(r.status, JiaofuMatchStatus.noExact);
    });

    test('同名不同片（蜘蛛侠 2021 只有「英雄无归」）→ noExact，不做子串乱配', () {
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: spiderMan,
        seed: const JiaofuSearchSeed(title: '蜘蛛侠', originalTitle: 'Spider-Man', year: 2021),
      );
      expect(r.status, JiaofuMatchStatus.noExact);
    });

    test('2026 那条长名不能当「蜘蛛侠」匹配', () {
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: spiderMan,
        seed: const JiaofuSearchSeed(title: '蜘蛛侠', year: 2026),
      );
      expect(r.status, JiaofuMatchStatus.noExact);
    });

    test('原名命中：片名「蜘蛛侠」+ 原名 Spider-Man: Homecoming + 2017', () {
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: spiderMan,
        seed: const JiaofuSearchSeed(
          title: '蜘蛛侠',
          originalTitle: 'Spider-Man: Homecoming',
          year: 2017,
        ),
      );
      expect(r.matched, isTrue);
      expect(r.hit!.title, '蜘蛛侠：英雄归来 Spider-Man: Homecoming');
    });

    test('年份缺失 → noYear（不自动进）', () {
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: dune,
        seed: const JiaofuSearchSeed(title: '沙丘', originalTitle: 'Dune'),
      );
      expect(r.status, JiaofuMatchStatus.noYear);
      expect(r.hit, isNull);
    });

    test('教父 1972 命中；教父 1974（教父2 不同名）→ noExact', () {
      expect(
        matchJiaofuExact(
          hits: godfather,
          seed: const JiaofuSearchSeed(title: '教父', originalTitle: 'The Godfather', year: 1972),
        ).matched,
        isTrue,
      );
      expect(
        matchJiaofuExact(
          hits: godfather,
          seed: const JiaofuSearchSeed(title: '教父', originalTitle: 'The Godfather', year: 1974),
        ).status,
        JiaofuMatchStatus.noExact,
      );
    });

    test('多条同名同年候选 → ambiguous（合成数据）', () {
      final List<JiaofuSearchHit> dup = <JiaofuSearchHit>[
        const JiaofuSearchHit(path: '/mv/a', title: '沙丘 Dune', year: '2021'),
        const JiaofuSearchHit(path: '/mv/b', title: '沙丘 沙丘', year: '2021'),
      ];
      final JiaofuMatchResult r = matchJiaofuExact(
        hits: dup,
        seed: const JiaofuSearchSeed(title: '沙丘', originalTitle: 'Dune', year: 2021),
      );
      expect(r.status, JiaofuMatchStatus.ambiguous);
      expect(r.candidateCount, 2);
    });

    test('规范化命中：全角冒号/括号 / 空格 / 后缀差异', () {
      final List<JiaofuSearchHit> hits = <JiaofuSearchHit>[
        const JiaofuSearchHit(path: '/mv/x', title: '蜘蛛侠:英雄归来 Spider-Man: Homecoming', year: '2017'),
        const JiaofuSearchHit(path: '/mv/y', title: '沙丘 Dune 国语版', year: '2021'),
      ];
      expect(
        matchJiaofuExact(
          hits: hits,
          seed: const JiaofuSearchSeed(title: '蜘蛛侠：英雄归来', year: 2017),
        ).matched,
        isTrue,
      );
      expect(
        matchJiaofuExact(
          hits: hits,
          seed: const JiaofuSearchSeed(title: '沙丘', originalTitle: 'Dune', year: 2021),
        ).matched,
        isTrue,
      );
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

  group('分片 PNG 头（TS 同步偏移）', () {
    List<int> fakeSegment({required int pngHeader}) {
      final List<int> bytes = List<int>.filled(pngHeader, 0x89, growable: true);
      // 两帧 TS 同步：0x47 间隔 188
      for (int k = 0; k < 3; k++) {
        bytes.add(0x47);
        bytes.addAll(List<int>.filled(187, 0x00));
      }
      return bytes;
    }

    test('PNG 头 181 字节 → 偏移 181', () {
      expect(jiaofuTsSyncOffset(fakeSegment(pngHeader: 181)), 181);
    });

    test('本来就是 TS → 0', () {
      expect(jiaofuTsSyncOffset(fakeSegment(pngHeader: 0)), 0);
    });

    test('太短 / 乱数据 → 0（原样回）', () {
      expect(jiaofuTsSyncOffset(<int>[1, 2, 3]), 0);
      expect(jiaofuTsSyncOffset(List<int>.filled(500, 1)), 0);
    });
  });
}
