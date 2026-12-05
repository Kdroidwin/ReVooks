import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/core/services/http_transport.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/features/free_books/data/models/novel_browse_work.dart';
import 'package:mekuru/features/free_books/data/services/novel_browse_service.dart';
import 'package:mekuru/features/free_books/presentation/providers/free_books_providers.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/widgets/glass_tab_bar.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:url_launcher/url_launcher.dart';

/// Search Narou and Kakuyomu catalogs, then add and read works in the app.
class NovelSitesTab extends ConsumerStatefulWidget {
  const NovelSitesTab({super.key});

  @override
  ConsumerState<NovelSitesTab> createState() => _NovelSitesTabState();
}

class _NovelSitesTabState extends ConsumerState<NovelSitesTab> {
  final _controller = TextEditingController();
  NovelBrowseSite _site = NovelBrowseSite.narou;
  final Map<NovelBrowseSite, NovelRankingPeriod> _rankingPeriods = {
    NovelBrowseSite.narou: NovelRankingPeriod.daily,
    NovelBrowseSite.kakuyomu: NovelRankingPeriod.daily,
  };
  String? _submittedQuery;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _search() {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _submittedQuery = query);
  }

  void _clear() {
    _controller.clear();
    setState(() => _submittedQuery = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final query = _submittedQuery;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _controller,
            builder: (context, value, _) => TextField(
              controller: _controller,
              textInputAction: TextInputAction.search,
              onChanged: (_) {
                setState(() => _submittedQuery = null);
              },
              onSubmitted: (_) => _search(),
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              decoration: InputDecoration(
                hintText: l10n.freeBooksNovelSearchHint,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: value.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: l10n.commonClearSearch,
                        onPressed: _clear,
                        icon: const Icon(Icons.clear),
                      ),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: SegmentedButton<NovelBrowseSite>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: NovelBrowseSite.narou,
                      label: Text(l10n.freeBooksNovelSiteNarou),
                    ),
                    ButtonSegment(
                      value: NovelBrowseSite.kakuyomu,
                      label: Text(l10n.freeBooksNovelSiteKakuyomu),
                    ),
                  ],
                  selected: {_site},
                  onSelectionChanged: (selection) {
                    setState(() => _site = selection.first);
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                tooltip: l10n.freeBooksNovelSearch,
                onPressed: _search,
                icon: const Icon(Icons.search),
              ),
            ],
          ),
        ),
        Expanded(
          child: query == null
              ? _controller.text.isEmpty &&
                        ref.watch(showNovelRankingsWhenSearchEmptyProvider)
                    ? _buildRanking(l10n)
                    : _Message(
                        icon: Icons.travel_explore,
                        text: l10n.freeBooksNovelSearchPrompt,
                      )
              : ref
                    .watch(novelBrowseResultsProvider((_site, query)))
                    .when(
                      data: (results) => results.works.isEmpty
                          ? _Message(
                              icon: Icons.menu_book_outlined,
                              text: l10n.freeBooksNovelNoResults,
                            )
                          : _workList(results.works),
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (error, _) => _NetworkError(
                        message: _errorMessage(error, l10n),
                        onRetry: () => ref.invalidate(
                          novelBrowseResultsProvider((_site, query)),
                        ),
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildRanking(AppLocalizations l10n) {
    final period = _rankingPeriods[_site] ?? NovelRankingPeriod.daily;
    final request = (_site, period);
    return ref
        .watch(novelBrowseRankingsProvider(request))
        .when(
          data: (results) => results.works.isEmpty
              ? _Message(
                  icon: Icons.leaderboard_outlined,
                  text: l10n.freeBooksNovelNoResults,
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Row(
                        children: [
                          PopupMenuButton<NovelRankingPeriod>(
                            tooltip:
                                l10n.freeBooksNovelRankingChangePeriodTooltip,
                            initialValue: period,
                            onSelected: (selected) => setState(
                              () => _rankingPeriods[_site] = selected,
                            ),
                            itemBuilder: (context) => [
                              for (final option in NovelRankingPeriod.values)
                                if (_site == NovelBrowseSite.narou ||
                                    option != NovelRankingPeriod.quarterly)
                                  PopupMenuItem(
                                    value: option,
                                    child: Text(_rankingTitle(l10n, option)),
                                  ),
                            ],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _rankingTitle(l10n, period),
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleSmall,
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(Icons.arrow_drop_down, size: 20),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(child: _workList(results.works, showRank: true)),
                  ],
                ),
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => _NetworkError(
            message: _errorMessage(error, l10n),
            onRetry: () => ref.invalidate(novelBrowseRankingsProvider(request)),
          ),
        );
  }

  String _rankingTitle(AppLocalizations l10n, NovelRankingPeriod period) =>
      switch (period) {
        NovelRankingPeriod.daily => l10n.freeBooksNovelRankingDailyTitle,
        NovelRankingPeriod.weekly => l10n.freeBooksNovelRankingWeeklyTitle,
        NovelRankingPeriod.monthly => l10n.freeBooksNovelRankingMonthlyTitle,
        NovelRankingPeriod.quarterly =>
          l10n.freeBooksNovelRankingQuarterlyTitle,
        NovelRankingPeriod.yearly => l10n.freeBooksNovelRankingYearlyTitle,
        NovelRankingPeriod.entire => l10n.freeBooksNovelRankingEntireTitle,
      };

  Widget _workList(List<NovelBrowseWork> works, {bool showRank = false}) {
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + glassTabBarInset(context)),
      itemCount: works.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final tile = _NovelTile(work: works[index]);
        if (!showRank) return tile;
        return Row(
          children: [
            SizedBox(
              width: 32,
              child: Text(
                '${index + 1}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Expanded(child: tile),
          ],
        );
      },
    );
  }

  String _errorMessage(Object error, AppLocalizations l10n) {
    if (error is NetworkException ||
        error is SocketException ||
        error is TlsException ||
        (error is NovelBrowseHttpException &&
            (error.statusCode == 429 || error.statusCode >= 500))) {
      return l10n.freeBooksNovelNetworkError;
    }
    return l10n.freeBooksNovelResponseError;
  }
}

class _NovelTile extends ConsumerWidget {
  const _NovelTile({required this.work});

  final NovelBrowseWork work;

  String get _sourceId => 'novel:${work.site.name}:${work.id}';

  Future<void> _addOrRead(BuildContext context, WidgetRef ref) async {
    final books = ref.read(booksProvider).value ?? const <Book>[];
    Book? book;
    for (final item in books) {
      if (item.sourceId == _sourceId) {
        book = item;
        break;
      }
    }
    if (book == null) {
      try {
        final repository = ref.read(bookRepositoryProvider);
        book = await repository.addNativeNovel(
          site: work.site.name,
          workId: work.id,
          title: work.title,
          author: work.author,
          story: work.story,
          sourceUrl: work.url.toString(),
          episodeCount: work.episodeCount,
        );
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.l10n.freeBooksImportFailed)),
          );
        }
        return;
      }
    }
    // The work may already be in the local library, including a different
    // category. Always apply the selected destination for both existing and
    // newly created books.
    try {
      await ref
          .read(collectionRepositoryProvider)
          .assignBooksToLibrary(
            bookIds: {book.id},
            targetLibraryId: ref.read(activeLibraryCategoryProvider),
          );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.freeBooksImportFailed)),
        );
      }
      return;
    }
    if (!context.mounted) return;
    final navigator = Navigator.of(context);
    openBookReader(navigator, book);
  }

  Future<void> _openWebsite(BuildContext context) async {
    final l10n = context.l10n;
    try {
      final opened = await launchUrl(
        work.url,
        mode: LaunchMode.externalApplication,
      );
      if (!opened && context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.freeBooksNovelOpenFailed)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.freeBooksNovelOpenFailed)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final books = ref.watch(booksProvider).value ?? const <Book>[];
    final isInLibrary = books.any((book) => book.sourceId == _sourceId);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openWebsite(context),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      work.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: context.l10n.freeBooksNovelOpenOfficialSite,
                    onPressed: () => _openWebsite(context),
                    icon: Icon(
                      Icons.open_in_new,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (work.author.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  work.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (work.story.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  work.story,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              const SizedBox(height: 8),
              Text(
                work.site == NovelBrowseSite.narou
                    ? context.l10n.freeBooksNovelSiteNarou
                    : context.l10n.freeBooksNovelSiteKakuyomu,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.tonalIcon(
                  onPressed: () => _addOrRead(context, ref),
                  icon: Icon(isInLibrary ? Icons.menu_book : Icons.library_add),
                  label: Text(
                    isInLibrary
                        ? context.l10n.freeBooksRead
                        : context.l10n.commonAdd,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center),
        ],
      ),
    ),
  );
}

class _NetworkError extends StatelessWidget {
  const _NetworkError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.cloud_off_outlined,
            size: 36,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: Text(context.l10n.commonRetry),
          ),
        ],
      ),
    ),
  );
}
