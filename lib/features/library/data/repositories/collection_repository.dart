import 'package:drift/drift.dart';

import '../../../../core/database/database_provider.dart';
import '../models/collection.dart'
    show
        isLibraryCategoryName,
        storedLibraryCategoryName,
        isLibraryTagName,
        storedLibraryTagName,
        libraryTagNameFromStoredName;

/// CRUD for user-created collections and book membership.
///
/// PRAGMA foreign_keys is off app-wide, so membership cleanup is enforced
/// here (and in [BookRepository.deleteBook]) rather than by the schema.
class CollectionRepository {
  final AppDatabase _db;

  CollectionRepository(this._db);

  Future<List<Collection>> getCollections() =>
      _db.select(_db.collections).get();

  Stream<List<Collection>> watchCollections() {
    return (_db.select(
      _db.collections,
    )..orderBy([(t) => OrderingTerm(expression: t.name)])).watch();
  }

  Stream<List<BookCollection>> watchMemberships() {
    return _db.select(_db.bookCollections).watch();
  }

  /// Returns the new collection's id.
  Future<int> createCollection(String name) async {
    final id = await _db
        .into(_db.collections)
        .insert(CollectionsCompanion.insert(name: name));
    return id;
  }

  Future<int> createTag(String name) async {
    final normalized = name.trim();
    if (normalized.isEmpty || normalized.length > 40) {
      throw ArgumentError.value(name, 'name');
    }
    final existing = await _db.select(_db.collections).get();
    if (existing.any(
      (collection) =>
          isLibraryTagName(collection.name) &&
          libraryTagNameFromStoredName(collection.name).toLowerCase() ==
              normalized.toLowerCase(),
    )) {
      throw StateError('library_tag_name_exists');
    }
    return createCollection(storedLibraryTagName(normalized));
  }

  Future<void> setBookTags(int bookId, Set<int> tagIds) async {
    final tags = await _db.select(_db.collections).get();
    final validTagIds = {
      for (final tag in tags)
        if (isLibraryTagName(tag.name) && tagIds.contains(tag.id)) tag.id,
    };
    final current = await (_db.select(
      _db.bookCollections,
    )..where((membership) => membership.bookId.equals(bookId))).get();
    final currentTagIds = {
      for (final membership in current)
        if (tags.any(
          (tag) =>
              tag.id == membership.collectionId && isLibraryTagName(tag.name),
        ))
          membership.collectionId,
    };
    await setBookCollections(bookId, {
      ...current
          .map((membership) => membership.collectionId)
          .toSet()
          .difference(currentTagIds),
      ...validTagIds,
    });
  }

  Future<void> addTagsToBooks(Set<int> bookIds, Set<int> tagIds) async {
    for (final bookId in bookIds) {
      final current = await (_db.select(
        _db.bookCollections,
      )..where((membership) => membership.bookId.equals(bookId))).get();
      final tags = await _db.select(_db.collections).get();
      final existingTagIds = {
        for (final membership in current)
          if (tags.any(
            (tag) =>
                tag.id == membership.collectionId && isLibraryTagName(tag.name),
          ))
            membership.collectionId,
      };
      await setBookTags(bookId, {...existingTagIds, ...tagIds});
    }
  }

  /// Creates a category that owns a separate library page. Library
  /// categories share the collection table so existing backups preserve
  /// them, but their membership is kept exclusive by [assignBooksToLibrary].
  Future<int> createLibraryCategory(String name) async {
    final normalized = name.trim();
    if (normalized.isEmpty) throw ArgumentError.value(name, 'name');
    final existing = await _db.select(_db.collections).get();
    if (existing.any(
      (collection) =>
          isLibraryCategoryName(collection.name) &&
          collection.name
                  .substring(storedLibraryCategoryName('').length)
                  .toLowerCase() ==
              normalized.toLowerCase(),
    )) {
      throw StateError('library_category_name_exists');
    }
    return createCollection(storedLibraryCategoryName(normalized));
  }

  Future<void> renameLibraryCategory(int id, String name) async {
    final normalized = name.trim();
    if (normalized.isEmpty) throw ArgumentError.value(name, 'name');
    final existing = await _db.select(_db.collections).get();
    if (existing.any(
      (collection) =>
          collection.id != id &&
          isLibraryCategoryName(collection.name) &&
          collection.name
                  .substring(storedLibraryCategoryName('').length)
                  .toLowerCase() ==
              normalized.toLowerCase(),
    )) {
      throw StateError('library_category_name_exists');
    }
    await renameCollection(id, storedLibraryCategoryName(normalized));
  }

  Future<void> renameCollection(int id, String name) async {
    await (_db.update(_db.collections)..where((t) => t.id.equals(id))).write(
      CollectionsCompanion(name: Value(name)),
    );
  }

  Future<void> setFavorite(int id, bool favorite) =>
      (_db.update(_db.collections)..where((t) => t.id.equals(id))).write(
        CollectionsCompanion(isFavorite: Value(favorite)),
      );

  /// Deletes the collection and its memberships. Books are never deleted.
  ///
  /// Membership rows dropped here (and by [BookRepository.deleteBook]) are
  /// deliberately not counted in `collection.books_removed` — that metric
  /// tracks explicit unfiling only.
  Future<void> deleteCollection(int id) async {
    await _db.transaction(() async {
      await (_db.delete(
        _db.bookCollections,
      )..where((t) => t.collectionId.equals(id))).go();
      await (_db.delete(_db.collections)..where((t) => t.id.equals(id))).go();
    });
  }

  /// Deletes a user-created tag and all of its book memberships. Other
  /// collections, including library categories, cannot be removed here.
  Future<void> deleteTag(int id) async {
    final tag = await (_db.select(
      _db.collections,
    )..where((collection) => collection.id.equals(id))).getSingleOrNull();
    if (tag == null || !isLibraryTagName(tag.name)) {
      throw StateError('library_tag_not_found');
    }
    await deleteCollection(id);
  }

  /// Next free position in [collectionId] — max + 1, or 0 when empty.
  Future<int> _nextPosition(int collectionId) async {
    final max = _db.bookCollections.position.max();
    final row =
        await (_db.selectOnly(_db.bookCollections)
              ..addColumns([max])
              ..where(_db.bookCollections.collectionId.equals(collectionId)))
            .getSingle();
    final current = row.read(max);
    return current == null ? 0 : current + 1;
  }

  /// Replaces [bookId]'s memberships with [collectionIds], diff-style.
  /// Rewriting every row would reset the manual [BookCollections.position]
  /// in each folder the book stays in, on every checkbox toggle.
  Future<void> setBookCollections(int bookId, Set<int> collectionIds) async {
    final (added, removed) = await _db.transaction(() async {
      final current = await (_db.select(
        _db.bookCollections,
      )..where((t) => t.bookId.equals(bookId))).get();
      final currentIds = {for (final m in current) m.collectionId};
      final removedIds = currentIds.difference(collectionIds);
      if (removedIds.isNotEmpty) {
        await (_db.delete(_db.bookCollections)..where(
              (t) => t.bookId.equals(bookId) & t.collectionId.isIn(removedIds),
            ))
            .go();
      }
      final addedIds = collectionIds.difference(currentIds);
      for (final id in addedIds) {
        await _db
            .into(_db.bookCollections)
            .insert(
              BookCollectionsCompanion.insert(
                bookId: bookId,
                collectionId: id,
                position: Value(await _nextPosition(id)),
              ),
            );
      }
      return (addedIds.length, removedIds.length);
    });
  }

  /// Appends [bookIds] to [collectionId]. Books already filed there keep
  /// their place.
  Future<void> addBooksToCollection(int collectionId, Set<int> bookIds) async {
    final added = await _db.transaction(() async {
      final existing = await (_db.select(
        _db.bookCollections,
      )..where((t) => t.collectionId.equals(collectionId))).get();
      final existingIds = {for (final m in existing) m.bookId};
      final toAdd = bookIds.difference(existingIds);
      var position = await _nextPosition(collectionId);
      for (final bookId in toAdd) {
        await _db
            .into(_db.bookCollections)
            .insert(
              BookCollectionsCompanion.insert(
                bookId: bookId,
                collectionId: collectionId,
                position: Value(position++),
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
      return toAdd.length;
    });
  }

  /// Places each selected book in at most one library category. Normal
  /// collections are left untouched; [targetLibraryId] is null for the
  /// default library.
  Future<void> assignBooksToLibrary({
    required Set<int> bookIds,
    required int? targetLibraryId,
  }) async {
    if (bookIds.isEmpty) return;

    await _db.transaction(() async {
      // Re-read inside the transaction. A category can be removed while an
      // import batch or assignment sheet is open; such books go to Main.
      final categoryIds = {
        for (final category in await _db.select(_db.collections).get())
          if (isLibraryCategoryName(category.name)) category.id,
      };
      final effectiveTarget =
          targetLibraryId != null && categoryIds.contains(targetLibraryId)
          ? targetLibraryId
          : null;
      final rows = await (_db.select(
        _db.bookCollections,
      )..where((t) => t.bookId.isIn(bookIds))).get();
      final byBook = <int, List<BookCollection>>{};
      for (final row in rows) {
        byBook.putIfAbsent(row.bookId, () => []).add(row);
      }

      for (final bookId in bookIds) {
        final current = byBook[bookId] ?? const <BookCollection>[];
        final removeIds = {
          for (final membership in current)
            if (categoryIds.contains(membership.collectionId) &&
                membership.collectionId != effectiveTarget)
              membership.collectionId,
        };
        if (removeIds.isNotEmpty) {
          await (_db.delete(_db.bookCollections)..where(
                (t) => t.bookId.equals(bookId) & t.collectionId.isIn(removeIds),
              ))
              .go();
        }

        if (effectiveTarget != null &&
            !current.any((m) => m.collectionId == effectiveTarget)) {
          await _db
              .into(_db.bookCollections)
              .insert(
                BookCollectionsCompanion.insert(
                  bookId: bookId,
                  collectionId: effectiveTarget,
                  position: Value(await _nextPosition(effectiveTarget)),
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }
      }
    });
  }

  /// Removes [bookIds] from [collectionId]. Remaining positions keep their
  /// gaps — only relative order is ever read.
  Future<void> removeBooksFromCollection(
    int collectionId,
    Set<int> bookIds,
  ) async {
    final removed =
        await (_db.delete(_db.bookCollections)..where(
              (t) =>
                  t.collectionId.equals(collectionId) & t.bookId.isIn(bookIds),
            ))
            .go();
  }

  /// Rewrites [collectionId]'s order as dense 0..n-1, mirroring
  /// DictionaryRepository.reorderDictionaries.
  Future<void> reorderCollectionBooks(
    int collectionId,
    List<int> orderedBookIds,
  ) async {
    await _db.transaction(() async {
      for (var i = 0; i < orderedBookIds.length; i++) {
        await (_db.update(_db.bookCollections)..where(
              (t) =>
                  t.collectionId.equals(collectionId) &
                  t.bookId.equals(orderedBookIds[i]),
            ))
            .write(BookCollectionsCompanion(position: Value(i)));
      }
    });
  }
}
