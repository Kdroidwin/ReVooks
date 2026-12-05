import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/database/database_provider.dart' show Book;
import 'package:mekuru/features/free_books/data/services/native_novel_storage.dart';
import 'package:mekuru/features/free_books/presentation/providers/free_books_providers.dart';
import 'package:mekuru/features/library/data/services/plain_text_epub.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/reader/presentation/screens/reader_screen.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class _NovelEpisodeRef {
  const _NovelEpisodeRef({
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

  factory _NovelEpisodeRef.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final uri = Uri.tryParse(json['url'] as String? ?? '');
    final narou =
        uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'ncode.syosetu.com' &&
        RegExp(
          r'^/n\d{4,}[a-z]{2}/(?:\d+/)?$',
          caseSensitive: false,
        ).hasMatch(uri.path);
    final kakuyomu =
        uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'kakuyomu.jp' &&
        RegExp(r'^/works/[0-9]+/episodes/[0-9]+$').hasMatch(uri.path);
    if (id is! String ||
        !RegExp(r'^[0-9]+$').hasMatch(id) ||
        title is! String ||
        uri == null ||
        (!narou && !kakuyomu)) {
      throw const FormatException('保存済みエピソード情報が不正です');
    }
    return _NovelEpisodeRef(id: id, title: title, url: uri);
  }
}

/// Fetches/caches one web-novel episode, wraps it in a temporary EPUB, and
/// opens it in the same reader used for local EPUB and TXT books.
class NativeNovelReaderScreen extends ConsumerStatefulWidget {
  const NativeNovelReaderScreen({
    super.key,
    required this.book,
    this.initialCfi,
  });

  final Book book;
  final String? initialCfi;

  @override
  ConsumerState<NativeNovelReaderScreen> createState() =>
      _NativeNovelReaderScreenState();
}

class _NativeNovelReaderScreenState
    extends ConsumerState<NativeNovelReaderScreen> {
  Map<String, dynamic>? _manifest;
  List<_NovelEpisodeRef> _episodes = const [];
  late int _chapterIndex = _initialChapterIndex();
  bool _loading = true;
  String? _error;
  String? _temporaryEpubPath;
  Book? _readerBook;
  int? _requestedChapterIndex;
  double? _requestedChapterProgress;
  int _narouTocPage = 1;
  bool _narouTocHasMore = false;
  Future<bool>? _nextNarouTocPageRequest;

  int get _novelEpisodeCount {
    final declared = _manifest?['episodeCount'];
    final declaredCount = declared is num ? declared.toInt() : 0;
    return declaredCount > _episodes.length ? declaredCount : _episodes.length;
  }

  String? get _savedCfi {
    for (final value in [widget.initialCfi, widget.book.lastReadCfi]) {
      if (value?.startsWith('epubcfi(') ?? false) return value;
    }
    return null;
  }

  int _initialChapterIndex() {
    for (final value in [widget.initialCfi, widget.book.lastReadCfi]) {
      if (value?.startsWith('novel:') ?? false) {
        return (int.tryParse(value!.substring('novel:'.length)) ?? 0).clamp(
          0,
          100000,
        );
      }
    }
    return 0;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadAndOpen());
  }

  Future<void> _loadAndOpen() async {
    try {
      final manifest = await NativeNovelStorage.readManifest(
        widget.book.filePath,
      );
      var episodes = _parseEpisodes(manifest['episodes']);
      if (episodes.isEmpty && manifest['site'] == 'kakuyomu') {
        final fetched = await ref
            .read(novelBrowseServiceProvider)
            .fetchKakuyomuToc(manifest['workId'] as String);
        episodes = [
          for (final episode in fetched)
            _NovelEpisodeRef(
              id: episode.id,
              title: episode.title,
              url: episode.url,
            ),
        ];
        manifest['episodes'] = episodes
            .map((episode) => episode.toJson())
            .toList();
        await NativeNovelStorage.writeManifest(widget.book.filePath, manifest);
      } else if (episodes.isEmpty && manifest['site'] == 'narou') {
        final fetched = await ref
            .read(novelBrowseServiceProvider)
            .fetchNarouToc(manifest['workId'] as String);
        episodes = [
          for (final episode in fetched)
            _NovelEpisodeRef(
              id: episode.id,
              title: episode.title,
              url: episode.url,
            ),
        ];
        manifest['episodes'] = episodes
            .map((episode) => episode.toJson())
            .toList();
        manifest['narouTocPage'] = 1;
        await NativeNovelStorage.writeManifest(widget.book.filePath, manifest);
      }
      final storedTocPage = manifest['narouTocPage'];
      _narouTocPage = storedTocPage is int
          ? storedTocPage.clamp(1, 100000).toInt()
          : ((episodes.length + 99) ~/ 100).clamp(1, 100000).toInt();
      final declaredEpisodeCount = manifest['episodeCount'];
      final declaredCount = declaredEpisodeCount is num
          ? declaredEpisodeCount.toInt()
          : 0;
      _narouTocHasMore =
          manifest['site'] == 'narou' &&
          (declaredCount > episodes.length || episodes.length % 100 == 0);
      await ref
          .read(bookRepositoryProvider)
          .updateTotalPages(
            widget.book.id,
            declaredCount > episodes.length ? declaredCount : episodes.length,
          );
      if (!mounted) return;
      final savedIndex = manifest['lastEpisodeIndex'];
      final requestedIndex = widget.initialCfi?.startsWith('novel:') ?? false
          ? _chapterIndex
          : widget.initialCfi == null &&
                (widget.book.lastReadCfi?.startsWith('novel:') ?? false)
          ? _chapterIndex
          : savedIndex is int
          ? savedIndex
          : _chapterIndex;
      setState(() {
        _manifest = manifest;
        _episodes = episodes;
        _chapterIndex = requestedIndex.clamp(
          0,
          episodes.isEmpty ? 0 : episodes.length - 1,
        );
        _loading = false;
      });
      if (episodes.isEmpty) {
        setState(() => _error = context.l10n.freeBooksNovelResponseError);
        return;
      }
      await _loadEpisode(_chapterIndex);
      if (mounted && _readerBook != null) {
        await _presentReader(initialCfi: _savedCfi);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _messageForError(error);
      });
    }
  }

  List<_NovelEpisodeRef> _parseEpisodes(Object? value) {
    if (value is! List) return const [];
    final episodes = <_NovelEpisodeRef>[];
    for (final entry in value) {
      if (entry is! Map) continue;
      try {
        episodes.add(
          _NovelEpisodeRef.fromJson(Map<String, dynamic>.from(entry)),
        );
      } on FormatException {
        // Ignore corrupt cached refs; a fresh TOC can repair the cache.
      }
    }
    return episodes;
  }

  Future<void> _loadEpisode(int index) async {
    final manifest = _manifest;
    if (manifest == null || index < 0 || index >= _episodes.length) return;
    setState(() {
      _chapterIndex = index;
      _readerBook = null;
      _loading = true;
      _error = null;
    });
    final reference = _episodes[index];
    try {
      final episode =
          await NativeNovelStorage.readEpisode(
            widget.book.filePath,
            reference.id,
          ) ??
          (manifest['site'] == 'narou'
              ? await ref
                    .read(novelBrowseServiceProvider)
                    .fetchNarouEpisode(
                      reference.url,
                      workId: manifest['workId'] as String,
                    )
              : await ref
                    .read(novelBrowseServiceProvider)
                    .fetchKakuyomuEpisode(
                      reference.url,
                      workId: manifest['workId'] as String,
                    ));
      await NativeNovelStorage.writeEpisode(
        widget.book.filePath,
        reference.id,
        episode,
      );
      final chapterTitle = episode.title.isEmpty
          ? reference.title
          : episode.title;
      final workTitle = manifest['title'] as String? ?? widget.book.title;
      final epubBytes = buildPlainTextEpub(
        title: '$workTitle — ${index + 1}. $chapterTitle',
        sourceBytes: utf8.encode(episode.body),
      );
      final temporaryDirectory = await getTemporaryDirectory();
      final readerDirectory = Directory(
        p.join(temporaryDirectory.path, 'revooks_native_novel'),
      );
      await readerDirectory.create(recursive: true);
      final epubPath = p.join(
        readerDirectory.path,
        'book_${widget.book.id}_$index.epub',
      );
      await File(epubPath).writeAsBytes(epubBytes, flush: true);
      _temporaryEpubPath = epubPath;
      manifest['lastEpisodeIndex'] = index;
      await NativeNovelStorage.writeManifest(widget.book.filePath, manifest);
      await ref
          .read(bookRepositoryProvider)
          .updateProgress(
            widget.book.id,
            'novel:$index',
            progress: _novelEpisodeCount > 0 ? index / _novelEpisodeCount : 0,
          );
      if (!mounted) return;
      setState(() {
        _readerBook = widget.book.copyWith(
          title: '$workTitle — ${index + 1}. $chapterTitle',
          filePath: epubPath,
          bookType: 'epub',
          language: const Value('ja'),
          pageProgressionDirection: const Value('rtl'),
          primaryWritingMode: const Value('vertical-rl'),
          hasVerticalCss: const Value(true),
          lastReadCfi: const Value(null),
          readProgress: 0,
        );
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _messageForError(error);
      });
    }
  }

  Future<void> _presentReader({
    String? initialCfi,
    double? initialProgress,
  }) async {
    var cfi = initialCfi;
    var displayedProgress = initialProgress;
    final navigator = Navigator.of(context);
    while (mounted && _readerBook != null) {
      await navigator.push<void>(
        namedRoute<void>(
          'reader',
          (_) => ReaderScreen(
            book: _readerBook!,
            initialCfi: cfi,
            onShowNativeNovelEpisodes: _showEpisodeList,
            progressFromDisplayedPage: true,
            novelEpisodeIndex: _chapterIndex,
            novelEpisodeCount: _novelEpisodeCount,
            initialDisplayedProgress: displayedProgress,
            onNovelProgressSeek: _seekNovelProgress,
          ),
        ),
      );
      cfi = null;
      displayedProgress = null;
      await _deleteTemporaryEpub();
      if (!mounted) return;
      final nextIndex = _requestedChapterIndex;
      _requestedChapterIndex = null;
      if (nextIndex == null) {
        navigator.pop();
        return;
      }
      final targetProgress = _requestedChapterProgress;
      _requestedChapterProgress = null;
      await _loadEpisode(nextIndex);
      displayedProgress = targetProgress;
    }
  }

  Future<void> _seekNovelProgress(
    BuildContext readerContext,
    int episodeIndex,
    double episodeProgress,
  ) async {
    if (!mounted || !readerContext.mounted || episodeIndex < 0) return;
    try {
      if (!await _ensureEpisodeIndex(episodeIndex) ||
          !mounted ||
          !readerContext.mounted) {
        return;
      }
    } catch (error) {
      if (readerContext.mounted) {
        ScaffoldMessenger.of(readerContext)
            .showSnackBar(SnackBar(content: Text(_messageForError(error))));
      }
      return;
    }
    _requestedChapterIndex = episodeIndex;
    _requestedChapterProgress = episodeProgress.clamp(0.0, 1.0).toDouble();
    Navigator.of(readerContext).pop();
  }

  Future<bool> _ensureEpisodeIndex(int index) async {
    if (index < _episodes.length) return true;
    if (_manifest?['site'] != 'narou') return false;
    while (index >= _episodes.length && _narouTocHasMore) {
      final previousCount = _episodes.length;
      if (!await _loadNextNarouTocPage() || _episodes.length <= previousCount) {
        break;
      }
    }
    return index < _episodes.length;
  }

  Future<bool> _loadNextNarouTocPage() {
    final pending = _nextNarouTocPageRequest;
    if (pending != null) return pending;
    final request = _fetchNextNarouTocPage();
    _nextNarouTocPageRequest = request;
    return request.whenComplete(() {
      if (identical(_nextNarouTocPageRequest, request)) {
        _nextNarouTocPageRequest = null;
      }
    });
  }

  Future<bool> _fetchNextNarouTocPage() async {
    final manifest = _manifest;
    if (manifest == null || !_narouTocHasMore) return false;
    final nextPage = _narouTocPage + 1;
    final fetched = await ref
        .read(novelBrowseServiceProvider)
        .fetchNarouTocPage(manifest['workId'] as String, page: nextPage);
    if (!mounted) return false;
    if (fetched.isEmpty) {
      setState(() => _narouTocHasMore = false);
      return false;
    }

    final mergedById = <String, _NovelEpisodeRef>{
      for (final episode in _episodes) episode.id: episode,
      for (final episode in fetched)
        episode.id: _NovelEpisodeRef(
          id: episode.id,
          title: episode.title,
          url: episode.url,
        ),
    };
    final mergedEpisodes = mergedById.values.toList()
      ..sort((a, b) => int.parse(a.id).compareTo(int.parse(b.id)));
    if (mergedEpisodes.length == _episodes.length) {
      setState(() {
        _narouTocPage = nextPage;
        _narouTocHasMore = false;
      });
      return false;
    }

    _narouTocPage = nextPage;
    final declared = manifest['episodeCount'];
    final declaredCount = declared is num ? declared.toInt() : 0;
    _narouTocHasMore =
        fetched.length >= 100 || declaredCount > mergedEpisodes.length;
    manifest['narouTocPage'] = _narouTocPage;
    manifest['episodeCount'] = declaredCount > mergedEpisodes.length
        ? declaredCount
        : mergedEpisodes.length;
    manifest['episodes'] = mergedEpisodes
        .map((episode) => episode.toJson())
        .toList();
    setState(() => _episodes = mergedEpisodes);
    await NativeNovelStorage.writeManifest(widget.book.filePath, manifest);
    await ref
        .read(bookRepositoryProvider)
        .updateTotalPages(widget.book.id, _novelEpisodeCount);
    return true;
  }

  Future<void> _showEpisodeList(BuildContext readerContext) async {
    if (_episodes.isEmpty || !mounted) return;
    final navigator = Navigator.of(readerContext);
    final index = await showModalBottomSheet<int>(
      context: readerContext,
      builder: (context) => SafeArea(
        child: ListView.builder(
          itemCount: _episodes.length,
          itemBuilder: (context, index) => ListTile(
            selected: index == _chapterIndex,
            title: Text(_episodes[index].title),
            onTap: () => Navigator.of(context).pop(index),
          ),
        ),
      ),
    );
    if (index == null || !mounted || !readerContext.mounted) return;
    _requestedChapterIndex = index;
    navigator.pop();
  }

  Future<void> _retry() async {
    await _loadEpisode(_chapterIndex);
    if (mounted && _readerBook != null) await _presentReader();
  }

  String _messageForError(Object error) {
    if (error is SocketException || error is HttpException) {
      return context.l10n.freeBooksNovelNetworkError;
    }
    return context.l10n.freeBooksNovelResponseError;
  }

  Future<void> _deleteTemporaryEpub() async {
    final path = _temporaryEpubPath;
    _temporaryEpubPath = null;
    if (path == null) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Temporary cache cleanup is best effort.
    }
  }

  @override
  void dispose() {
    unawaited(_deleteTemporaryEpub());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = _manifest?['title'] as String? ?? widget.book.title;
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: Center(
        child: _loading
            ? const CircularProgressIndicator()
            : _error == null
            ? Text(context.l10n.freeBooksNovelResponseError)
            : Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _retry,
                      child: Text(context.l10n.commonRetry),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
