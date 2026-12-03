import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/core/services/http_transport.dart';
import 'package:mekuru/features/free_books/data/models/aozora_work.dart';
import 'package:mekuru/features/free_books/data/models/novel_browse_work.dart';
import 'package:mekuru/features/free_books/data/models/tadoku_book.dart';
import 'package:mekuru/features/free_books/presentation/providers/free_books_providers.dart';
import 'package:mekuru/features/free_books/presentation/screens/free_books_screen.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';

import '../../test_app.dart';

void main() {
  testWidgets('searches Narou from the Browse web novels tab', (tester) async {
    const query = 'dragon';
    final result = NovelBrowseResults(
      total: 1,
      works: const [
        NovelBrowseWork(
          site: NovelBrowseSite.narou,
          id: 'n1234ab',
          title: 'Dragon Story',
          author: 'Writer',
          story: 'A public synopsis.',
          episodeCount: 4,
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aozoraCatalogProvider.overrideWith((ref) async => <AozoraWork>[]),
          tadokuCatalogProvider.overrideWith((ref) async => <TadokuBook>[]),
          booksProvider.overrideWith((ref) => Stream.value(const <Book>[])),
          novelBrowseResultsProvider((
            NovelBrowseSite.narou,
            query,
          )).overrideWith((ref) async => result),
        ],
        child: buildLocalizedTestApp(
          home: const FreeBooksScreen(),
          locale: const Locale('en'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Web novels'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), query);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();

    expect(find.text('Dragon Story'), findsOneWidget);
    expect(find.text('Writer'), findsOneWidget);
    expect(find.text('A public synopsis.'), findsOneWidget);
  });

  testWidgets('shows a retryable message for network failures', (tester) async {
    const query = 'dragon';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aozoraCatalogProvider.overrideWith((ref) async => <AozoraWork>[]),
          tadokuCatalogProvider.overrideWith((ref) async => <TadokuBook>[]),
          booksProvider.overrideWith((ref) => Stream.value(const <Book>[])),
          novelBrowseResultsProvider((
            NovelBrowseSite.narou,
            query,
          )).overrideWith(
            (ref) async => throw const NetworkException('no connection'),
          ),
        ],
        child: buildLocalizedTestApp(
          home: const FreeBooksScreen(),
          locale: const Locale('en'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Web novels'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), query);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not connect'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });
}
