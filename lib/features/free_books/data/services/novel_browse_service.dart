import 'dart:async';
import 'dart:convert';

import 'package:html/dom.dart' as dom;

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:mekuru/core/services/http_transport.dart';
import 'package:mekuru/features/free_books/data/models/novel_browse_work.dart';

const _requestTimeout = Duration(seconds: 18);
const _pageSize = 20;
const _narouFields = 'n-t-w-s-ga-gp-f';
const _userAgent =
    'Mozilla/5.0 (Linux; Android 14; ReVooks) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36';
const _kakuyomuMinRequestInterval = Duration(milliseconds: 300);

class KakuyomuEpisodeRef {
  const KakuyomuEpisodeRef({
    required this.id,
    required this.title,
    required this.url,
  });

  final String id;
  final String title;
  final Uri url;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'url': url.toString(),
  };

  factory KakuyomuEpisodeRef.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final url = Uri.tryParse(json['url'] as String? ?? '');
    if (id is! String ||
        !RegExp(r'^[0-9]+$').hasMatch(id) ||
        title is! String ||
        url == null ||
        !_isAllowedKakuyomuEpisodeUrl(url)) {
      throw const FormatException('保存済みのエピソード情報が不正です');
    }
    return KakuyomuEpisodeRef(id: id, title: title, url: url);
  }
}

class NovelEpisodeText {
  const NovelEpisodeText({required this.title, required this.body});

  final String title;
  final String body;
}

typedef KakuyomuEpisodeText = NovelEpisodeText;

bool _isAllowedKakuyomuEpisodeUrl(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'kakuyomu.jp' &&
    uri.userInfo.isEmpty &&
    RegExp(r'^/works/[0-9]+/episodes/[0-9]+$').hasMatch(uri.path);

class NarouEpisodeRef {
  const NarouEpisodeRef({
    required this.id,
    required this.title,
    required this.url,
  });

  final String id;
  final String title;
  final Uri url;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'url': url.toString(),
  };

  factory NarouEpisodeRef.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final url = Uri.tryParse(json['url'] as String? ?? '');
    if (id is! String ||
        !RegExp(r'^[0-9]+$').hasMatch(id) ||
        title is! String ||
        url == null ||
        !_isAllowedNarouEpisodeUrl(url)) {
      throw const FormatException('保存済みのエピソード情報が不正です');
    }
    return NarouEpisodeRef(id: id, title: title, url: url);
  }
}

bool _isAllowedNarouEpisodeUrl(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'ncode.syosetu.com' &&
    uri.userInfo.isEmpty &&
    RegExp(
      r'^/n\d{4,}[a-z]{2}/(?:\d+/)?$',
      caseSensitive: false,
    ).hasMatch(uri.path);

class NovelBrowseHttpException implements Exception {
  const NovelBrowseHttpException(this.statusCode);

  final int statusCode;

  @override
  String toString() => 'NovelBrowseHttpException($statusCode)';
}

/// Searches public catalogs and fetches a chapter only when the user opens it.
/// The service has no bulk work-download operation.
class NovelBrowseService {
  NovelBrowseService({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  Future<void> _kakuyomuRequestTail = Future.value();
  DateTime? _lastKakuyomuRequestAt;

  Future<NovelBrowseResults> search({
    required NovelBrowseSite site,
    required String query,
  }) async {
    final term = query.trim();
    if (term.isEmpty) {
      return NovelBrowseResults(works: const [], total: 0);
    }

    final uri = switch (site) {
      NovelBrowseSite.narou => Uri.https('api.syosetu.com', '/novelapi/api', {
        'word': term,
        'out': 'json',
        'lim': '$_pageSize',
        'st': '1',
        'order': 'hyoka',
        'of': _narouFields,
      }),
      NovelBrowseSite.kakuyomu => Uri.https('kakuyomu.jp', '/search', {
        'q': term,
      }),
    };

    final request = http.Request('GET', uri)
      ..headers.addAll({
        'Accept': site == NovelBrowseSite.narou
            ? 'application/json'
            : 'text/html,application/xhtml+xml',
        'Accept-Language': 'ja,en;q=0.8',
        'User-Agent': _userAgent,
      });
    final response = await sendWithTimeout(
      _client,
      request,
      timeout: _requestTimeout,
    );
    if (response.statusCode != 200) {
      throw NovelBrowseHttpException(response.statusCode);
    }

    final body = utf8.decode(response.bodyBytes);
    return switch (site) {
      NovelBrowseSite.narou => _parseNarou(body),
      NovelBrowseSite.kakuyomu => _parseKakuyomu(body),
    };
  }

  /// Returns a public ranking. Narou uses its public Novel API; Kakuyomu uses
  /// the public ranking page and Apollo data consumed by Novelty.
  Future<NovelBrowseResults> rankings({
    required NovelBrowseSite site,
    required NovelRankingPeriod period,
  }) async {
    switch (site) {
      case NovelBrowseSite.narou:
        final order = switch (period) {
          NovelRankingPeriod.daily => 'dailypoint',
          NovelRankingPeriod.weekly => 'weeklypoint',
          NovelRankingPeriod.monthly => 'monthlypoint',
          NovelRankingPeriod.quarterly => 'quarterpoint',
          NovelRankingPeriod.yearly => 'yearlypoint',
          NovelRankingPeriod.entire => 'hyoka',
        };
        final uri = Uri.https('api.syosetu.com', '/novelapi/api', {
          'out': 'json',
          'lim': '$_pageSize',
          'st': '1',
          'order': order,
          'of': _narouFields,
        });
        final request = http.Request('GET', uri)
          ..headers.addAll({
            'Accept': 'application/json',
            'Accept-Language': 'ja,en;q=0.8',
            'User-Agent': _userAgent,
          });
        final response = await sendWithTimeout(
          _client,
          request,
          timeout: _requestTimeout,
        );
        if (response.statusCode != 200) {
          throw NovelBrowseHttpException(response.statusCode);
        }
        return _parseNarou(utf8.decode(response.bodyBytes));
      case NovelBrowseSite.kakuyomu:
        if (period == NovelRankingPeriod.quarterly) {
          throw ArgumentError.value(
            period,
            'period',
            'Not available on Kakuyomu',
          );
        }
        final slug = switch (period) {
          NovelRankingPeriod.daily => 'daily',
          NovelRankingPeriod.weekly => 'weekly',
          NovelRankingPeriod.monthly => 'monthly',
          NovelRankingPeriod.quarterly => throw StateError('unreachable'),
          NovelRankingPeriod.yearly => 'yearly',
          NovelRankingPeriod.entire => 'entire',
        };
        final uri = Uri.https('kakuyomu.jp', '/rankings/all/$slug', {
          'work_variation': 'long',
        });
        return _parseKakuyomu(await _getKakuyomu(uri), ranking: true);
    }
  }

  void close() {
    if (_ownsClient) _client.close();
  }

  /// Public Kakuyomu table of contents from the work page and its
  /// `episode_sidebar` endpoint. Both paths are allowed by the bundled
  /// robots review; the `/read` endpoint is deliberately never requested.
  Future<List<KakuyomuEpisodeRef>> fetchKakuyomuToc(String workId) async {
    if (!RegExp(r'^[0-9]+$').hasMatch(workId)) {
      throw ArgumentError.value(workId, 'workId');
    }
    final workUri = Uri.https('kakuyomu.jp', '/works/$workId');
    final workHtml = await _getKakuyomu(workUri);
    final document = html_parser.parse(workHtml);
    final script = document.querySelector('script#__NEXT_DATA__');
    if (script == null) {
      throw const FormatException('カクヨムの作品情報が見つかりません');
    }
    final data = jsonDecode(script.text);
    final apollo = _kakuyomuApolloState(data);
    final work = apollo['Work:$workId'];
    final firstRef = work is Map && work['firstPublicEpisodeUnion'] is Map
        ? (work['firstPublicEpisodeUnion'] as Map)['__ref']
        : null;
    if (firstRef is! String || !firstRef.startsWith('Episode:')) {
      throw const FormatException('カクヨムの初回エピソードが見つかりません');
    }
    final firstEpisodeId = firstRef.substring('Episode:'.length);
    if (!RegExp(r'^[0-9]+$').hasMatch(firstEpisodeId)) {
      throw const FormatException('カクヨムのエピソードIDが不正です');
    }

    final sidebarUri = Uri.https(
      'kakuyomu.jp',
      '/works/$workId/episodes/$firstEpisodeId/episode_sidebar',
    );
    final sidebarHtml = await _getKakuyomu(sidebarUri);
    final sidebar = html_parser.parse(sidebarHtml);
    final episodes = <KakuyomuEpisodeRef>[];
    for (final item in sidebar.querySelectorAll('li.widget-toc-episode')) {
      final link = item.querySelector('a.widget-toc-episode-episodeTitle');
      final href = link?.attributes['href'];
      if (href == null) continue;
      final uri = Uri.parse(href).hasScheme
          ? Uri.parse(href)
          : Uri.https('kakuyomu.jp', href);
      if (!_isAllowedKakuyomuEpisodeUrl(uri) || uri.pathSegments[1] != workId) {
        continue;
      }
      final episodeId = uri.pathSegments.last;
      final title = item
          .querySelector('.widget-toc-episode-titleLabel')
          ?.text
          .trim();
      if (title == null || title.isEmpty) continue;
      episodes.add(KakuyomuEpisodeRef(id: episodeId, title: title, url: uri));
    }
    if (episodes.isEmpty) {
      throw const FormatException('カクヨムの目次を読み取れません');
    }
    return episodes;
  }

  /// On-demand public episode list, following the same URL and DOM contract
  /// as Novelty. Each work and each chapter is fetched only when opened.
  Future<List<NarouEpisodeRef>> fetchNarouToc(String workId) async {
    return fetchNarouTocPage(workId, page: 1);
  }

  /// Narou paginates serial-novel tables of contents in groups of 100. Pages
  /// after the first are fetched only when the reader reaches the loaded end.
  Future<List<NarouEpisodeRef>> fetchNarouTocPage(
    String workId, {
    required int page,
  }) async {
    final normalized = workId.toLowerCase();
    if (!RegExp(r'^n\d{4,}[a-z]{2}$').hasMatch(normalized) || page < 1) {
      throw ArgumentError.value(workId, 'workId');
    }
    final html = await _getNarou(
      Uri.https(
        'ncode.syosetu.com',
        '/$normalized/',
        page == 1 ? null : {'p': '$page'},
      ),
    );
    final document = html_parser.parse(html);
    final toc = document.querySelectorAll('.p-eplist__sublist');
    final episodes = <NarouEpisodeRef>[];
    for (final item in toc) {
      final link = item.querySelector('.p-eplist__subtitle');
      final href = link?.attributes['href'];
      final title = link?.text.trim();
      if (href == null || title == null || title.isEmpty) continue;
      final uri = Uri.parse(href).hasScheme
          ? Uri.parse(href)
          : Uri.https('ncode.syosetu.com', href);
      if (!_isAllowedNarouEpisodeUrl(uri) ||
          uri.pathSegments.first.toLowerCase() != normalized) {
        continue;
      }
      final id = uri.pathSegments.length > 1 ? uri.pathSegments[1] : '1';
      episodes.add(NarouEpisodeRef(id: id, title: title, url: uri));
    }
    if (episodes.isEmpty && page == 1) {
      // Short stories have the work page itself as their one episode.
      episodes.add(
        NarouEpisodeRef(
          id: '1',
          title:
              document.querySelector('h1.p-novel__title')?.text.trim() ?? '第1話',
          url: Uri.https('ncode.syosetu.com', '/$normalized/'),
        ),
      );
    }
    // Episode URLs carry the stable Narou episode number. Use it to keep
    // order correct even if the site changes the visual order of a page.
    episodes.sort((a, b) => int.parse(a.id).compareTo(int.parse(b.id)));
    return episodes;
  }

  /// Reads one chapter opened by the user and returns plain text for the
  /// native reader. This does not provide a bulk-download endpoint.
  Future<NovelEpisodeText> fetchNarouEpisode(
    Uri uri, {
    required String workId,
  }) async {
    final normalized = workId.toLowerCase();
    if (!_isAllowedNarouEpisodeUrl(uri) ||
        uri.pathSegments.first.toLowerCase() != normalized) {
      throw ArgumentError.value(uri, 'uri');
    }
    final html = await _getNarou(uri);
    final document = html_parser.parse(html);
    final title = document
        .querySelector('h1.p-novel__title, h1.p-novel__title--rensai')
        ?.text
        .trim();
    final sections = document.querySelectorAll(
      '.p-novel__text:not(.p-novel__text--preface):not(.p-novel__text--afterword)',
    );
    if (sections.isEmpty) {
      throw const FormatException('なろうの本文が見つかりません');
    }
    final body = sections.map(_novelText).join('\n\n').trim();
    if (body.isEmpty || body.length > 2 * 1024 * 1024) {
      throw const FormatException('なろうの本文が空か大きすぎます');
    }
    return NovelEpisodeText(title: title ?? '', body: body);
  }

  /// Fetches one public episode page and converts its text to plain text for
  /// ReVooks' native Flutter reader. Text is cached by the reader after this
  /// method returns. The forbidden `/read` URL is not accepted.
  Future<NovelEpisodeText> fetchKakuyomuEpisode(
    Uri uri, {
    required String workId,
  }) async {
    if (!_isAllowedKakuyomuEpisodeUrl(uri) || uri.pathSegments[1] != workId) {
      throw ArgumentError.value(uri, 'uri');
    }
    final html = await _getKakuyomu(uri);
    final document = html_parser.parse(html);
    final body = document.querySelector('.widget-episodeBody');
    if (body == null) {
      throw const FormatException('カクヨムの本文が見つかりません');
    }
    if (body.text.length > 2 * 1024 * 1024) {
      throw const FormatException('エピソードが大きすぎます');
    }
    final title = document.querySelector('.widget-episodeTitle')?.text.trim();
    final text = _kakuyomuText(body).trim();
    if (text.isEmpty) {
      throw const FormatException('カクヨムの本文を読み取れません');
    }
    return NovelEpisodeText(title: title ?? '', body: text);
  }

  Future<String> _getKakuyomu(Uri uri) async {
    if (uri.scheme != 'https' || uri.host != 'kakuyomu.jp') {
      throw ArgumentError.value(uri, 'uri');
    }
    final path = uri.path;
    final allowed =
        RegExp(r'^/works/[0-9]+$').hasMatch(path) ||
        RegExp(
          r'^/works/[0-9]+/episodes/[0-9]+(/episode_sidebar)?$',
        ).hasMatch(path) ||
        RegExp(
          r'^/rankings/all/(daily|weekly|monthly|yearly|entire)$',
        ).hasMatch(path);
    if (!allowed) throw ArgumentError.value(uri, 'uri');

    final previous = _kakuyomuRequestTail;
    final gate = Completer<void>();
    _kakuyomuRequestTail = gate.future;
    await previous;
    try {
      final last = _lastKakuyomuRequestAt;
      if (last != null) {
        final wait =
            _kakuyomuMinRequestInterval - DateTime.now().difference(last);
        if (wait > Duration.zero) await Future<void>.delayed(wait);
      }
      final request = http.Request('GET', uri)
        ..headers.addAll({
          'Accept': 'text/html,application/xhtml+xml',
          'Accept-Language': 'ja,en;q=0.8',
          'User-Agent': _userAgent,
        });
      final response = await sendWithTimeout(
        _client,
        request,
        timeout: _requestTimeout,
      );
      if (response.statusCode != 200) {
        throw NovelBrowseHttpException(response.statusCode);
      }
      if (response.bodyBytes.length > 16 * 1024 * 1024) {
        throw const FormatException('カクヨムのページが大きすぎます');
      }
      return utf8.decode(response.bodyBytes);
    } finally {
      _lastKakuyomuRequestAt = DateTime.now();
      gate.complete();
    }
  }

  Future<String> _getNarou(Uri uri) async {
    if (uri.scheme != 'https' ||
        uri.host != 'ncode.syosetu.com' ||
        !_isAllowedNarouEpisodeUrl(uri)) {
      throw ArgumentError.value(uri, 'uri');
    }
    return _getSerialized(uri, accept: 'text/html,application/xhtml+xml');
  }

  Future<String> _getSerialized(Uri uri, {required String accept}) async {
    final previous = _kakuyomuRequestTail;
    final gate = Completer<void>();
    _kakuyomuRequestTail = gate.future;
    await previous;
    try {
      final last = _lastKakuyomuRequestAt;
      if (last != null) {
        final wait =
            _kakuyomuMinRequestInterval - DateTime.now().difference(last);
        if (wait > Duration.zero) await Future<void>.delayed(wait);
      }
      final request = http.Request('GET', uri)
        ..headers.addAll({
          'Accept': accept,
          'Accept-Language': 'ja,en;q=0.8',
          'User-Agent': _userAgent,
        });
      final response = await sendWithTimeout(
        _client,
        request,
        timeout: _requestTimeout,
      );
      if (response.statusCode != 200) {
        throw NovelBrowseHttpException(response.statusCode);
      }
      if (response.bodyBytes.length > 16 * 1024 * 1024) {
        throw const FormatException('小説ページが大きすぎます');
      }
      return utf8.decode(response.bodyBytes);
    } finally {
      _lastKakuyomuRequestAt = DateTime.now();
      gate.complete();
    }
  }

  static Map _kakuyomuApolloState(Object? data) {
    if (data is! Map) throw const FormatException('カクヨムの情報が不正です');
    final props = data['props'];
    final pageProps = props is Map ? props['pageProps'] : null;
    final apollo = pageProps is Map ? pageProps['__APOLLO_STATE__'] : null;
    if (apollo is! Map) {
      throw const FormatException('カクヨムの作品情報が不正です');
    }
    return apollo;
  }

  static String _kakuyomuText(dom.Node node) {
    if (node is dom.Text) return node.text;
    if (node is! dom.Element) {
      return node.nodes.map(_kakuyomuText).join();
    }
    final tag = node.localName;
    if (tag == 'rt' || tag == 'rp') return '';
    if (tag == 'br') return '\n';
    final text = node.nodes.map(_kakuyomuText).join();
    return switch (tag) {
      'p' => '$text\n\n',
      'div' || 'li' => '$text\n',
      _ => text,
    };
  }

  static String _novelText(dom.Node node) {
    if (node is dom.Text) return node.text;
    if (node is! dom.Element) return node.nodes.map(_novelText).join();
    final tag = node.localName;
    if (tag == 'rp') return '';
    if (tag == 'br') return '\n';
    if (tag == 'ruby') {
      final base =
          node.querySelector('rb')?.text ??
          node.nodes
              .where((child) => child is dom.Text)
              .map((child) => child.text)
              .join();
      final reading = node.querySelector('rt')?.text.trim();
      return reading == null || reading.isEmpty ? base : '$base（$reading）';
    }
    final text = node.nodes.map(_novelText).join();
    return switch (tag) {
      'p' => '$text\n\n',
      'div' => '$text\n',
      _ => text,
    };
  }

  NovelBrowseResults _parseNarou(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! List || decoded.isEmpty || decoded.first is! Map) {
      throw const FormatException('なろうAPIの検索結果形式が不正です');
    }
    final metadata = Map<String, dynamic>.from(decoded.first as Map);
    final total = _intValue(metadata['allcount']);
    if (total == null) {
      throw const FormatException('なろうAPIの件数情報がありません');
    }

    final works = <NovelBrowseWork>[];
    for (final item in decoded.skip(1)) {
      if (item is! Map) continue;
      final row = Map<String, dynamic>.from(item);
      final id = _stringValue(row['ncode'])?.toLowerCase();
      final title = _stringValue(row['title']);
      if (id == null ||
          !RegExp(r'^n\d{4,}[a-z]{2}$').hasMatch(id) ||
          title == null) {
        continue;
      }
      works.add(
        NovelBrowseWork(
          site: NovelBrowseSite.narou,
          id: id,
          title: title,
          author: _stringValue(row['writer']) ?? '',
          story: _plainText(row['story']),
          episodeCount: _intValue(row['general_all_no']),
          points: _intValue(row['global_point']),
        ),
      );
    }
    if (total > 0 && works.isEmpty) {
      throw const FormatException('なろうAPIから作品情報を読み取れません');
    }
    return NovelBrowseResults(works: works, total: total);
  }

  NovelBrowseResults _parseKakuyomu(String body, {bool ranking = false}) {
    final document = html_parser.parse(body);
    final script = document.querySelector('script#__NEXT_DATA__');
    if (script == null) {
      throw const FormatException('カクヨムの検索データが見つかりません');
    }
    final decoded = jsonDecode(script.text);
    if (decoded is! Map) {
      throw const FormatException('カクヨムの検索データが不正です');
    }
    final props = decoded['props'];
    final pageProps = props is Map ? props['pageProps'] : null;
    final apollo = pageProps is Map ? pageProps['__APOLLO_STATE__'] : null;
    if (apollo is! Map) {
      throw const FormatException('カクヨムの作品一覧が見つかりません');
    }
    final rootQuery = apollo['ROOT_QUERY'];
    if (rootQuery is! Map) {
      throw const FormatException('カクヨムの検索一覧が不正です');
    }
    final connectionPrefix = ranking ? 'rankedWorks(' : 'searchWorks(';
    Map? connection;
    for (final entry in rootQuery.entries) {
      if (entry.key is String &&
          (entry.key as String).startsWith(connectionPrefix) &&
          entry.value is Map) {
        connection = entry.value as Map;
        break;
      }
    }
    if (connection == null) {
      throw FormatException(ranking ? 'カクヨムのランキングがありません' : 'カクヨムの検索結果がありません');
    }
    final total = _intValue(connection['totalCount']) ?? 0;
    final nodes = connection['nodes'];
    if (nodes is! List) {
      throw const FormatException('カクヨムの作品一覧が不正です');
    }

    final works = <NovelBrowseWork>[];
    for (final node in nodes) {
      if (node is! Map) continue;
      final ref = node['__ref'];
      final work = ref is String ? apollo[ref] : null;
      if (work is! Map) continue;
      final id = _stringValue(work['id']);
      final title = _stringValue(work['title']);
      if (id == null || !RegExp(r'^\d+$').hasMatch(id) || title == null) {
        continue;
      }
      final authorRef = work['author'] is Map
          ? (work['author'] as Map)['__ref']
          : null;
      final author = authorRef is String ? apollo[authorRef] : null;
      works.add(
        NovelBrowseWork(
          site: NovelBrowseSite.kakuyomu,
          id: id,
          title: title,
          author: author is Map
              ? (_stringValue(author['activityName']) ??
                    _stringValue(author['name']) ??
                    '')
              : '',
          story: _plainText(work['introduction']),
          episodeCount: _intValue(work['publicEpisodeCount']),
          points: _intValue(work['totalReviewPoint']),
        ),
      );
    }
    if (total > 0 && works.isEmpty) {
      throw const FormatException('カクヨムから作品情報を読み取れません');
    }
    return NovelBrowseResults(
      works: works,
      total: total > 0 ? total : works.length,
    );
  }

  static int? _intValue(Object? value) => switch (value) {
    int number => number,
    String text => int.tryParse(text),
    _ => null,
  };

  static String? _stringValue(Object? value) => switch (value) {
    String text when text.trim().isNotEmpty => text.trim(),
    _ => null,
  };

  static String _plainText(Object? value) {
    final text = _stringValue(value);
    if (text == null) return '';
    return html_parser.parseFragment(text).text?.trim() ?? '';
  }
}
