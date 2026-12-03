import 'package:drift/drift.dart';

import '../../../../core/database/database_provider.dart';

/// CRUD for the stats tables. Writes are small and infrequent (a few rows
/// per day); readers watch the full table and aggregate in memory.
class StatsRepository {
  StatsRepository(this._db);

  final AppDatabase _db;

  Future<void> insertSession(ReadingSessionsCompanion entry) =>
      _db.into(_db.readingSessions).insert(entry);

  Future<void> insertWordEvent({
    required String kind,
    required String expression,
    String source = 'other',
  }) => _db
      .into(_db.wordEvents)
      .insert(
        WordEventsCompanion.insert(
          kind: kind,
          expression: expression,
          source: Value(source),
        ),
      );

  /// Stores a session summary in the local reading statistics database.
  Future<void> recordSessionSummary({
    required Map<String, Object> summary,
    int? bookId,
  }) async {
    try {
      final durationMs = summary['duration_ms'] as int;
      await insertSession(
        ReadingSessionsCompanion.insert(
          bookId: Value(bookId),
          bookFormat: summary['book_format'] as String,
          startedAt: DateTime.now().subtract(
            Duration(milliseconds: durationMs),
          ),
          durationMs: durationMs,
          pagesTurned: Value(summary['pages_turned'] as int),
          charactersRead: Value(summary['characters_read'] as int),
          lookups: Value(summary['lookups'] as int),
          wordsSaved: Value(summary['words_saved'] as int),
        ),
      );
    } catch (_) {
      // The local stats screen is optional and must not interrupt reading.
    }
  }

  Stream<List<ReadingSession>> watchAllSessions() => _sessionsQuery().watch();

  Stream<List<WordEvent>> watchAllWordEvents() => _wordEventsQuery().watch();

  Future<List<ReadingSession>> getAllSessions() => _sessionsQuery().get();

  Future<List<WordEvent>> getAllWordEvents() => _wordEventsQuery().get();

  /// Every session, oldest first — the order the aggregator's windowing
  /// assumes.
  SimpleSelectStatement<$ReadingSessionsTable, ReadingSession>
  _sessionsQuery() =>
      _db.select(_db.readingSessions)
        ..orderBy([(t) => OrderingTerm.asc(t.startedAt)]);

  /// Every word event, oldest first — `cumulativeUniqueWords` credits an
  /// expression to its first event, so the order is load-bearing.
  SimpleSelectStatement<$WordEventsTable, WordEvent> _wordEventsQuery() =>
      _db.select(_db.wordEvents)
        ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]);
}
