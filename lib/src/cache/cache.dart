/// Cache interface for Zenmanage
library;

/// Interface for caching rules and flag evaluations
///
/// The SDK keeps the rules in memory too. It writes the cache after each load,
/// and reads it when a load failed and just before it saves. A cache that throws
/// or takes longer than 10 seconds doesn't break a flag read: a warning is
/// logged, and the SDK goes on without it.
abstract interface class Cache {
  /// Stores rules in cache
  ///
  /// [rules] is the rules file, with the time the API was asked for it in the
  /// field `zenmanage_asked_at`, in Unix seconds. Store it as it is.
  ///
  /// Returns true if successful, false otherwise
  Future<bool> setRules(String rules);

  /// Retrieves cached rules
  ///
  /// Returns null if not found. The SDK uses saved rules however old they are
  /// when the API can't be reached, so an app that starts offline has its flags.
  Future<String?> getRules();

  /// Clears all cached data
  Future<void> clear();

  /// Gets the cache backend name
  String get backendName;
}
