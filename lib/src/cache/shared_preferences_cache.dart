/// SharedPreferences-based cache implementation for Flutter
library;

import 'package:shared_preferences/shared_preferences.dart';

import '../exceptions/exceptions.dart';
import 'cache.dart';

/// Cache implementation using Flutter's SharedPreferences
///
/// Suitable for Flutter mobile apps. Persists rules to the device's
/// local storage. An app that starts while the API can't be reached uses them,
/// however old they are.
///
/// Each isolate reads the device's storage once, and doesn't see what another
/// isolate or process saves after that. If several save rules, the last one
/// wins. The plugin can read the storage again, but that could undo a change the
/// app makes to its own preferences at the same moment, so this class doesn't.
final class SharedPreferencesCache implements Cache {
  /// Creates a new SharedPreferencesCache
  ///
  /// Rules are saved under `zenmanage.v2.<namespace>` (`zenmanage.v2.rules` by
  /// default). Releases before hashed identifiers saved them under
  /// `zenmanage_<namespace>`, and this release doesn't read that key: a rules
  /// file saved here can hold hashed identifiers, which an older release would
  /// compare with raw ones if it read it after a downgrade. The new keys don't
  /// start with `zenmanage_`, so no namespace of an older release can name one.
  SharedPreferencesCache({
    String? namespace,
  }) : _namespace = 'zenmanage.v2.${namespace ?? 'rules'}';

  final String _namespace;
  SharedPreferences? _prefs;

  /// Initializes the cache by loading SharedPreferences instance
  Future<void> initialize() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (e) {
      throw CacheException(
        'Failed to initialize SharedPreferences: ${e.toString()}',
      );
    }
  }

  @override
  Future<bool> setRules(String rules) async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      return await _prefs!.setString(_namespace, rules);
    } catch (e) {
      throw CacheException(
        'Failed to cache rules: ${e.toString()}',
      );
    }
  }

  @override
  Future<String?> getRules() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      return _prefs!.getString(_namespace);
    } catch (e) {
      throw CacheException(
        'Failed to retrieve cached rules: ${e.toString()}',
      );
    }
  }

  @override
  Future<void> clear() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs!.remove(_namespace);
    } catch (e) {
      throw CacheException(
        'Failed to clear cache: ${e.toString()}',
      );
    }
  }

  @override
  String get backendName => 'shared_preferences';
}
