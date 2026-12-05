import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/manga/presentation/screens/manga_reader_screen.dart';
import 'package:mekuru/features/reader/presentation/screens/reader_screen.dart';
import 'package:mekuru/features/free_books/presentation/screens/native_novel_reader_screen.dart';
import 'package:mekuru/features/reader/presentation/screens/audio_book_reader_screen.dart';
import 'package:mekuru/shared/widgets/glass_tab_bar.dart';

/// The one way to push a screen. Stable route names keep navigation and
/// restored deep links consistent across the app.
Route<T> namedRoute<T>(
  String name,
  WidgetBuilder builder, {
  bool fullscreenDialog = false,
}) {
  Widget buildPage(BuildContext context) =>
      _fullBleedRoutes.contains(name)
          ? builder(context)
          : VerticalBarInset(child: builder(context));

  if (_readerRoutes.contains(name)) {
    return PageRouteBuilder<T>(
      settings: RouteSettings(name: name),
      transitionDuration: const Duration(milliseconds: 240),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder:
          (context, animation, secondaryAnimation) => buildPage(context),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        final opacity = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(opacity: opacity, child: child);
      },
    );
  }

  return MaterialPageRoute<T>(
    settings: RouteSettings(name: name),
    builder: buildPage,
    fullscreenDialog: fullscreenDialog,
  );
}

/// Screens that draw under iPhone Duo's strip and place their own content.
const _fullBleedRoutes = {
  'reader',
  'manga_reader',
  'native_novel_reader',
  'audio_book_reader',
  'epub_image_zoom',
  'epub_page_snapshot_zoom',
};
const _readerRoutes = {
  'reader',
  'manga_reader',
  'native_novel_reader',
  'audio_book_reader',
};

/// Opens whichever reader matches the book's type, at [initialCfi] if given.
/// The route is restorable: when the system kills Mekuru in the background,
/// coming back reopens the book at its saved place.
void openBookReader(NavigatorState navigator, Book book, {String? initialCfi}) {
  _openingReader = _readerFor(book, initialCfi: initialCfi);
  try {
    navigator.restorablePushNamed(switch (book.bookType) {
      'manga' => 'manga_reader',
      'native_novel' => 'native_novel_reader',
      'audio' => 'audio_book_reader',
      _ => 'reader',
    }, arguments: book.id);
  } finally {
    _openingReader = null;
  }
}

/// The reader [openBookReader] is pushing. The navigator builds the route
/// inside the push, so a live open needs no second read of the book.
Widget? _openingReader;

/// The app navigator's `onGenerateRoute`: builds the readers [openBookReader]
/// pushes, and rebuilds one from its book id when the navigator restores it.
/// They are pushed by name, not with `restorablePush`, whose callback handles
/// resolve through a file iOS may purge from Caches; restoring then throws.
Route<void>? onGenerateAppRoute(RouteSettings settings) {
  final name = settings.name;
  if (name != 'reader' &&
      name != 'manga_reader' &&
      name != 'native_novel_reader' &&
      name != 'audio_book_reader') {
    return null;
  }
  final reader =
      _openingReader ?? _RestoredBookReader(settings.arguments! as int);
  return namedRoute<void>(name!, (_) => reader);
}

Widget _readerFor(Book book, {String? initialCfi}) =>
    book.bookType == 'manga'
        ? MangaReaderScreen(book: book, initialCfi: initialCfi)
        : book.bookType == 'native_novel'
        ? NativeNovelReaderScreen(book: book, initialCfi: initialCfi)
        : book.bookType == 'audio'
        ? AudioBookReaderScreen(book: book)
        : ReaderScreen(book: book, initialCfi: initialCfi);

/// A reader the navigator restored: the book is read again (with the place
/// saved when the app went to the background), and the route closes if the
/// book was deleted in the meantime.
class _RestoredBookReader extends ConsumerStatefulWidget {
  const _RestoredBookReader(this.bookId);

  final int bookId;

  @override
  ConsumerState<_RestoredBookReader> createState() =>
      _RestoredBookReaderState();
}

class _RestoredBookReaderState extends ConsumerState<_RestoredBookReader> {
  Book? _book;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final book = await ref
        .read(bookRepositoryProvider)
        .getBookById(widget.bookId);
    if (!mounted) return;
    if (book == null) {
      Navigator.of(context).pop();
    } else {
      setState(() => _book = book);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    return book == null ? const Scaffold() : _readerFor(book);
  }
}
