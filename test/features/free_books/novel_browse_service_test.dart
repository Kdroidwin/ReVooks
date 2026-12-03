import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mekuru/core/services/http_transport.dart';
import 'package:mekuru/features/free_books/data/models/novel_browse_work.dart';
import 'package:mekuru/features/free_books/data/services/novel_browse_service.dart';

void main() {
  group('NovelBrowseService', () {
    test('uses the Narou API and parses work metadata', () async {
      late Uri requestedUri;
      final service = NovelBrowseService(
        client: MockClient((request) async {
          requestedUri = request.url;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode([
                {'allcount': 1},
                {
                  'ncode': 'N1234AB',
                  'title': '物語',
                  'writer': '作者',
                  'story': '<p>あらすじ</p>',
                  'general_all_no': 12,
                  'global_point': 34,
                },
              ]),
            ),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final results = await service.search(
        site: NovelBrowseSite.narou,
        query: '  魔王  ',
      );

      expect(requestedUri.host, 'api.syosetu.com');
      expect(requestedUri.path, '/novelapi/api');
      expect(requestedUri.queryParameters['word'], '魔王');
      expect(requestedUri.queryParameters['out'], 'json');
      expect(results.total, 1);
      expect(results.works.single.id, 'n1234ab');
      expect(results.works.single.title, '物語');
      expect(results.works.single.story, 'あらすじ');
      expect(
        results.works.single.url.toString(),
        'https://ncode.syosetu.com/n1234ab/',
      );
    });

    test('parses Kakuyomu search data from Next.js Apollo state', () async {
      final nextData = {
        'props': {
          'pageProps': {
            '__APOLLO_STATE__': {
              'ROOT_QUERY': {
                'searchWorks({"q":"剣"})': {
                  'totalCount': 1,
                  'nodes': [
                    {'__ref': 'Work:12345'},
                  ],
                },
              },
              'Work:12345': {
                'id': '12345',
                'title': '剣の物語',
                'author': {'__ref': 'UserAccount:9'},
                'introduction': '<p>あらすじ&nbsp;です</p>',
                'publicEpisodeCount': 8,
                'totalReviewPoint': 90,
              },
              'UserAccount:9': {'activityName': '書き手'},
            },
          },
        },
      };
      final service = NovelBrowseService(
        client: MockClient((request) async {
          expect(request.url.host, 'kakuyomu.jp');
          expect(request.url.path, '/search');
          expect(request.url.queryParameters['q'], '剣');
          return http.Response(
            '<html><script id="__NEXT_DATA__" type="application/json">'
            '${jsonEncode(nextData)}</script></html>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );

      final results = await service.search(
        site: NovelBrowseSite.kakuyomu,
        query: '剣',
      );

      expect(results.total, 1);
      expect(results.works.single.title, '剣の物語');
      expect(results.works.single.author, '書き手');
      expect(results.works.single.story, 'あらすじ です');
      expect(results.works.single.episodeCount, 8);
      expect(
        results.works.single.url.toString(),
        'https://kakuyomu.jp/works/12345',
      );
    });

    test('fetches and parses Narou chapters one at a time', () async {
      final requested = <Uri>[];
      final service = NovelBrowseService(
        client: MockClient((request) async {
          requested.add(request.url);
          if (request.url.path == '/n1234ab/') {
            return http.Response(
              '<h1 class="p-novel__title">作品名</h1>'
              '<div class="p-eplist__sublist">'
              '<a class="p-eplist__subtitle" href="/n1234ab/1/">第一話</a>'
              '</div>'
              '<div class="p-eplist__sublist">'
              '<a class="p-eplist__subtitle" href="/n1234ab/2/">第二話</a>'
              '</div>',
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return http.Response(
            '<h1 class="p-novel__title">第二話</h1>'
            '<div class="p-novel__text p-novel__text--preface">前書き</div>'
            '<div class="p-novel__text"><p>本文<br>つづき</p>'
            '<p><ruby>漢字<rt>かんじ</rt></ruby>です。</p></div>'
            '<div class="p-novel__text p-novel__text--afterword">あとがき</div>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );

      final toc = await service.fetchNarouToc('N1234AB');
      final episode = await service.fetchNarouEpisode(
        toc.last.url,
        workId: 'n1234ab',
      );

      expect(toc.map((episode) => episode.title), ['第一話', '第二話']);
      expect(toc.last.url.toString(), 'https://ncode.syosetu.com/n1234ab/2/');
      expect(episode.title, '第二話');
      expect(episode.body, contains('本文\nつづき'));
      expect(episode.body, contains('漢字（かんじ）です。'));
      expect(episode.body, isNot(contains('前書き')));
      expect(episode.body, isNot(contains('あとがき')));
      expect(requested, hasLength(2));
      expect(requested.every((uri) => uri.host == 'ncode.syosetu.com'), isTrue);
    });

    test('loads Kakuyomu table of contents and native episode text', () async {
      final requested = <Uri>[];
      final nextData = {
        'props': {
          'pageProps': {
            '__APOLLO_STATE__': {
              'Work:12345': {
                'firstPublicEpisodeUnion': {'__ref': 'Episode:67890'},
              },
            },
          },
        },
      };
      final service = NovelBrowseService(
        client: MockClient((request) async {
          requested.add(request.url);
          if (request.url.path == '/works/12345') {
            return http.Response(
              '<script id="__NEXT_DATA__">${jsonEncode(nextData)}</script>',
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (request.url.path.endsWith('/episode_sidebar')) {
            return http.Response(
              '<li class="widget-toc-episode">'
              '<a class="widget-toc-episode-episodeTitle" '
              'href="/works/12345/episodes/67890">'
              '<span class="widget-toc-episode-titleLabel">第一話</span>'
              '</a></li>',
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return http.Response(
            '<span class="widget-episodeTitle">第一話</span>'
            '<div class="widget-episodeBody"><p>本文<br>つづき</p>'
            '<p><ruby>漢字<rt>かんじ</rt></ruby>です。</p></div>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );

      final toc = await service.fetchKakuyomuToc('12345');
      final episode = await service.fetchKakuyomuEpisode(
        toc.single.url,
        workId: '12345',
      );

      expect(toc.single.id, '67890');
      expect(toc.single.title, '第一話');
      expect(episode.title, '第一話');
      expect(episode.body, contains('本文\nつづき'));
      expect(episode.body, contains('漢字です。'));
      expect(episode.body, isNot(contains('かんじ')));
      expect(requested.map((uri) => uri.host).toSet(), {'kakuyomu.jp'});
    });

    test('rejects a Narou chapter URL for another work', () async {
      final service = NovelBrowseService(
        client: MockClient((_) async => http.Response('unused', 200)),
      );

      await expectLater(
        service.fetchNarouEpisode(
          Uri.https('ncode.syosetu.com', '/n9999zz/1/'),
          workId: 'n1234ab',
        ),
        throwsArgumentError,
      );
    });

    test('does not send a request for an empty query', () async {
      var requestCount = 0;
      final service = NovelBrowseService(
        client: MockClient((_) async {
          requestCount++;
          return http.Response('', 200);
        }),
      );

      final results = await service.search(
        site: NovelBrowseSite.narou,
        query: '  ',
      );

      expect(requestCount, 0);
      expect(results.works, isEmpty);
      expect(results.total, 0);
    });

    test('reports HTTP failures with their status code', () async {
      final service = NovelBrowseService(
        client: MockClient((_) async => http.Response('unavailable', 503)),
      );

      await expectLater(
        service.search(site: NovelBrowseSite.narou, query: 'test'),
        throwsA(
          isA<NovelBrowseHttpException>().having(
            (error) => error.statusCode,
            'statusCode',
            503,
          ),
        ),
      );
    });

    test('maps a socket failure to the shared network error', () async {
      final service = NovelBrowseService(
        client: MockClient(
          (_) async => throw const SocketException('connection failed'),
        ),
      );

      await expectLater(
        service.search(site: NovelBrowseSite.kakuyomu, query: 'test'),
        throwsA(isA<NetworkException>()),
      );
    });
  });
}
