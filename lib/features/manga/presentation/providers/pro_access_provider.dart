import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Kept as a compatibility provider for feature surfaces that share older
/// tests and state wiring. All formerly Pro-gated features are available.
class ProUnlockedNotifier extends AsyncNotifier<bool> {
  @override
  FutureOr<bool> build() => true;

  Future<void> refreshIfDue() async {}

  Future<void> forceRefresh() async {}
}

final proUnlockedProvider = AsyncNotifierProvider<ProUnlockedNotifier, bool>(
  ProUnlockedNotifier.new,
);

bool proUnlockedValue(AsyncValue<bool> _) => true;
