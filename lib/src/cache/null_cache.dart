/// Null cache implementation (no caching)
library;

import 'cache.dart';

/// A cache implementation that doesn't cache anything
///
/// Useful for testing or when caching is not desired.
/// The rules are still kept in memory for the cache TTL, so the API is asked for
/// them each time the app starts.
final class NullCache implements Cache {
  @override
  Future<bool> setRules(String rules) async => true;

  @override
  Future<String?> getRules() async => null;

  @override
  Future<void> clear() async {}

  @override
  String get backendName => 'null';
}
