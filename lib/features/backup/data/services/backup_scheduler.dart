import 'package:shared_preferences/shared_preferences.dart';

/// Auto-backup interval options.
enum BackupInterval { off, daily, weekly }

/// Checks if auto-backup is due at app startup.
class BackupScheduler {
  static const intervalKey = 'backup.auto_interval';
  static const _lastAutoKey = 'backup.last_auto_at';
  static const fullIntervalKey = 'backup.full_auto_interval';
  static const _fullLastAutoKey = 'backup.full_last_auto_at';
  static const _fullAutoPendingKey = 'backup.full_auto_pending';
  static const fullTargetTreeUriKey = 'backup.full_target_tree_uri';

  /// Check if auto-backup is due based on configured interval and last backup.
  Future<bool> isBackupDue() async {
    final prefs = await SharedPreferences.getInstance();
    final interval = getIntervalFromString(prefs.getString(intervalKey));
    if (interval == BackupInterval.off) return false;

    final lastAutoStr = prefs.getString(_lastAutoKey);
    if (lastAutoStr == null) return true; // never backed up

    final lastAuto = DateTime.tryParse(lastAutoStr);
    if (lastAuto == null) return true;

    final elapsed = DateTime.now().difference(lastAuto);
    return switch (interval) {
      BackupInterval.daily => elapsed.inHours >= 24,
      BackupInterval.weekly => elapsed.inDays >= 7,
      BackupInterval.off => false,
    };
  }

  /// Record that an auto-backup was just performed.
  Future<void> recordAutoBackup() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _lastAutoKey,
      DateTime.now().toUtc().toIso8601String(),
    );
  }

  /// Get the currently configured interval.
  Future<BackupInterval> getInterval() async {
    final prefs = await SharedPreferences.getInstance();
    return getIntervalFromString(prefs.getString(intervalKey));
  }

  /// Set the auto-backup interval.
  Future<void> setInterval(BackupInterval interval) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(intervalKey, interval.name);
  }

  /// Full backups have their own schedule and destination. These preferences
  /// are device-local because a SAF tree grant cannot be restored elsewhere.
  Future<BackupInterval> getFullBackupInterval() async {
    final prefs = await SharedPreferences.getInstance();
    return getIntervalFromString(prefs.getString(fullIntervalKey));
  }

  Future<void> setFullBackupInterval(BackupInterval interval) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(fullIntervalKey, interval.name);
  }

  Future<String?> getFullBackupTreeUri() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(fullTargetTreeUriKey);
  }

  Future<void> setFullBackupTreeUri(String? treeUri) async {
    final prefs = await SharedPreferences.getInstance();
    if (treeUri == null || treeUri.isEmpty) {
      await prefs.remove(fullTargetTreeUriKey);
      return;
    }
    await prefs.setString(fullTargetTreeUriKey, treeUri);
  }

  Future<bool> isFullBackupDue() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(fullTargetTreeUriKey) == null) return false;
    final interval = getIntervalFromString(prefs.getString(fullIntervalKey));
    if (interval == BackupInterval.off) return false;
    final previous = DateTime.tryParse(prefs.getString(_fullLastAutoKey) ?? '');
    if (prefs.getBool(_fullAutoPendingKey) ?? false) {
      // Normally the native job reports its terminal state. If the process
      // and job both disappeared, release the schedule after a generous
      // recovery window rather than leave automatic backups disabled forever.
      if (previous == null ||
          DateTime.now().difference(previous).inHours >= 48) {
        await prefs.remove(_fullAutoPendingKey);
        await prefs.remove(_fullLastAutoKey);
      } else {
        return false;
      }
    }
    if (previous == null) return true;
    final elapsed = DateTime.now().difference(previous);
    return switch (interval) {
      BackupInterval.daily => elapsed.inHours >= 24,
      BackupInterval.weekly => elapsed.inDays >= 7,
      BackupInterval.off => false,
    };
  }

  Future<void> markFullBackupAutoStarted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _fullLastAutoKey,
      DateTime.now().toUtc().toIso8601String(),
    );
    await prefs.setBool(_fullAutoPendingKey, true);
  }

  Future<void> completeFullAutoBackup({required bool success}) async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_fullAutoPendingKey) ?? false)) return;
    await prefs.remove(_fullAutoPendingKey);
    if (success) {
      await prefs.setString(
        _fullLastAutoKey,
        DateTime.now().toUtc().toIso8601String(),
      );
    } else {
      await prefs.remove(_fullLastAutoKey);
    }
  }

  /// Get the timestamp of the last auto-backup, or null if never performed.
  Future<DateTime?> getLastAutoBackupTime() async {
    final prefs = await SharedPreferences.getInstance();
    final str = prefs.getString(_lastAutoKey);
    if (str == null) return null;
    return DateTime.tryParse(str);
  }

  static BackupInterval getIntervalFromString(String? value) => switch (value) {
    'daily' => BackupInterval.daily,
    'weekly' => BackupInterval.weekly,
    _ => BackupInterval.off,
  };

  static String intervalLabel(BackupInterval interval) => switch (interval) {
    BackupInterval.off => 'Off',
    BackupInterval.daily => 'Daily',
    BackupInterval.weekly => 'Weekly',
  };
}
