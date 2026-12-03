/// Runs a longer operation at call sites that keep its work in a callback.
Future<T> runOperation<T>(
  String operation, {
  required Future<T> Function() action,
  Map<String, Object>? attributes,
}) =>
    action();
