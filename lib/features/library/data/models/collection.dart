import 'package:drift/drift.dart';

import 'book.dart';

/// A reserved prefix for collections used as independent library categories.
/// The rest of the collection system stays unchanged, and the marker travels
/// with existing collection backup data.
const libraryCategoryPrefix = '\uE000mekuru.library:';

bool isLibraryCategoryName(String name) =>
    name.startsWith(libraryCategoryPrefix);

String libraryCategoryNameFromStoredName(String name) =>
    isLibraryCategoryName(name)
        ? name.substring(libraryCategoryPrefix.length)
        : name;

String storedLibraryCategoryName(String displayName) =>
    '$libraryCategoryPrefix${displayName.trim()}';

/// Tags share the collection/membership tables, so the existing backup
/// format preserves them without a schema migration.
const libraryTagPrefix = '\uE001mekuru.tag:';

bool isLibraryTagName(String name) => name.startsWith(libraryTagPrefix);

String libraryTagNameFromStoredName(String name) => isLibraryTagName(name)
    ? name.substring(libraryTagPrefix.length)
    : name;

String storedLibraryTagName(String tag) => '$libraryTagPrefix${tag.trim()}';

/// User-created shelves for organizing the library. A book can belong to any
/// number of collections.
class Collections extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();

  /// Favorite folders come first on the library page.
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
}

/// Book ↔ collection membership. The references are documentation only:
/// PRAGMA foreign_keys is off app-wide (as with Bookmarks/Highlights), so
/// cascade deletes are enforced in repository code instead.
class BookCollections extends Table {
  IntColumn get bookId => integer().references(Books, #id)();
  IntColumn get collectionId => integer().references(Collections, #id)();

  /// Manual order within one collection. Rows written before v22 all sit
  /// at 0; the folder grid tie-breaks those by the library sort, so an
  /// un-reordered collection looks exactly as it did.
  IntColumn get position => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {bookId, collectionId};
}
