import 'package:flutter/foundation.dart';

/// A public work returned by one of the online novel catalogs.
enum NovelBrowseSite { narou, kakuyomu }

/// Ranking periods supported by the public Narou API and Kakuyomu pages.
/// Kakuyomu does not publish a quarterly ranking.
enum NovelRankingPeriod { daily, weekly, monthly, quarterly, yearly, entire }

extension NovelBrowseSiteInfo on NovelBrowseSite {
  String get label => switch (this) {
    NovelBrowseSite.narou => '小説家になろう',
    NovelBrowseSite.kakuyomu => 'カクヨム',
  };

  Uri workUri(String workId) => switch (this) {
    NovelBrowseSite.narou => Uri.https('ncode.syosetu.com', '/$workId/'),
    NovelBrowseSite.kakuyomu => Uri.https('kakuyomu.jp', '/works/$workId'),
  };
}

@immutable
class NovelBrowseWork {
  const NovelBrowseWork({
    required this.site,
    required this.id,
    required this.title,
    required this.author,
    required this.story,
    this.episodeCount,
    this.points,
  });

  final NovelBrowseSite site;
  final String id;
  final String title;
  final String author;
  final String story;
  final int? episodeCount;
  final int? points;

  Uri get url => site.workUri(id);
}

@immutable
class NovelBrowseResults {
  NovelBrowseResults({
    required List<NovelBrowseWork> works,
    required this.total,
  }) : works = List.unmodifiable(works);

  final List<NovelBrowseWork> works;
  final int total;
}
