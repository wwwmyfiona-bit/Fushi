// 教父站分片的本地 loopback 中继（2026-12-25 实测方案）。
//
// 为什么需要：奇异线路的 m3u8 分片是「28×28 PNG 头(181 字节) + MPEG-TS」，而
// ffmpeg 的 hls demuxer 会按 URL 扩展名拒掉 .png 分片
// （`not in allowed_segment_extensions`）→ 内部播放器（libmpv/ffmpeg）拉流失败。
// 另外把上游 URL 放在 query 里也会被 ffmpeg 判成 image2（URL 以 .png 结尾）。
//
// 做法：把上游 playlist 改写成 `http://127.0.0.1:<port>/hls/<n>.m3u8` +
// `http://127.0.0.1:<port>/seg/<n>.ts`（内存 token 表，本地 URL 里不出现 .png），
// 中继去上游取字节、按 [jiaofuTsSyncOffset] 剥掉 PNG 头，以 `video/mp2t` 回给播放器。
//
// 约束：只绑 127.0.0.1、随机端口；请求头（Referer/UA）透传上游；每个请求带超时；
// 播放结束 / 页面销毁时 [close] 关掉 server，不留残留。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/media/video/jiaofu/jiaofu_logic.dart';

/// 教父站 loopback 中继。
class JiaofuStreamRelay {
  JiaofuStreamRelay._(this._server, this._headers);

  /// 起一个只绑 loopback 的中继（随机端口）。[headers] 会透传给上游请求
  /// （Referer / User-Agent；不放 Cookie）。
  static Future<JiaofuStreamRelay> start({
    required String playlistUrl,
    required Map<String, String> headers,
  }) async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final JiaofuStreamRelay relay = JiaofuStreamRelay._(
      server,
      Map<String, String>.unmodifiable(headers),
    );
    relay._playlists.add(playlistUrl);
    server.listen(
      (HttpRequest request) => unawaited(relay._serve(request)),
      onError: (Object error) {
        relay._closed = true;
      },
    );
    return relay;
  }

  static const Duration _connectTimeout = Duration(seconds: 10);
  static const Duration _responseTimeout = Duration(seconds: 20);

  final HttpServer _server;
  final Map<String, String> _headers;

  /// token 表：第 n 个 playlist / 分片的上游绝对地址。
  final List<String> _playlists = <String>[];
  final List<String> _segments = <String>[];
  bool _closed = false;

  /// 交给播放器的本地 playlist 地址。
  String get localPlaylistUrl => 'http://127.0.0.1:${_server.port}/hls/0.m3u8';

  /// 关闭中继（播放结束 / 页面销毁时调用）。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _server.close(force: true);
    } on Object {
      // 已经关了：忽略。
    }
  }

  Future<void> _serve(HttpRequest request) async {
    try {
      final String path = request.uri.path;
      if (path.startsWith('/hls/')) {
        final RegExpMatch? match = RegExp(r'^/hls/(\d+)\.m3u8$').firstMatch(path);
        if (match != null) {
          await _servePlaylist(request, int.parse(match.group(1)!));
          return;
        }
      }
      if (path.startsWith('/seg/')) {
        final RegExpMatch? match = RegExp(r'^/seg/(\d+)\.ts$').firstMatch(path);
        if (match != null) {
          await _serveSegment(request, int.parse(match.group(1)!));
          return;
        }
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } on Object {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } on Object {
        // 客户端已经断开：忽略。
      }
    }
  }

  void _applyHeaders(HttpClientRequest request) {
    _headers.forEach((String name, String value) {
      if (value.isEmpty) return;
      request.headers.set(name, value);
    });
  }

  Future<void> _servePlaylist(HttpRequest request, int index) async {
    if (index < 0 || index >= _playlists.length) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final String upstream = _playlists[index];
    final HttpClient client = HttpClient()..connectionTimeout = _connectTimeout;
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse(upstream)).timeout(_connectTimeout);
      _applyHeaders(req);
      final HttpClientResponse resp =
          await req.close().timeout(_responseTimeout);
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
        return;
      }
      final String text =
          await utf8.decodeStream(resp).timeout(_responseTimeout);
      final String base = 'http://127.0.0.1:${_server.port}';
      final StringBuffer out = StringBuffer();
      for (final String line in text.split('\n')) {
        final String trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('#')) {
          out.writeln(line);
          continue;
        }
        final Uri abs = Uri.parse(upstream).resolve(trimmed);
        if (abs.path.toLowerCase().endsWith('.m3u8')) {
          final int id = _playlists.length;
          _playlists.add(abs.toString());
          out.writeln('$base/hls/$id.m3u8');
        } else {
          final int id = _segments.length;
          _segments.add(abs.toString());
          out.writeln('$base/seg/$id.ts');
        }
      }
      request.response.headers
          .set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
      request.response.write(out.toString());
      await request.response.close();
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _serveSegment(HttpRequest request, int index) async {
    if (index < 0 || index >= _segments.length) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final HttpClient client = HttpClient()..connectionTimeout = _connectTimeout;
    try {
      final HttpClientRequest req = await client
          .getUrl(Uri.parse(_segments[index]))
          .timeout(_connectTimeout);
      _applyHeaders(req);
      final HttpClientResponse resp =
          await req.close().timeout(_responseTimeout);
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
        return;
      }
      final List<int> bytes = await resp
          .fold<List<int>>(<int>[], (List<int> acc, List<int> chunk) {
            acc.addAll(chunk);
            return acc;
          })
          .timeout(_responseTimeout);
      final int offset = jiaofuTsSyncOffset(bytes);
      final List<int> ts = offset == 0 ? bytes : bytes.sublist(offset);
      request.response.headers
        ..set(HttpHeaders.contentTypeHeader, 'video/mp2t')
        ..set(HttpHeaders.contentLengthHeader, ts.length.toString());
      request.response.add(ts);
      await request.response.close();
    } finally {
      client.close(force: true);
    }
  }
}
