/// Flag manager for evaluating feature flags
library;

import 'dart:async';

import 'flag.dart';
import '../api_client.dart';
import '../rule_engine.dart';
import '../rules_body.dart';
import '../cache/cache.dart';
import '../context/context.dart';
import '../exceptions/exceptions.dart';
import '../logging/logger.dart';

/// The rules fetched from the API, shared by a [FlagManager] and every manager
/// forked from it so they all read (and refresh) one copy.
class _RulesStore {
  String? cachedRules;
  DateTime? lastFetchTime;
}

/// Manages feature flag evaluation
///
/// Provides methods to check flags and retrieve flag values with type-safe accessors.
///
/// The context set with [withContext] / [withContexts] belongs to this manager
/// only. [Zenmanage.flags] returns a new manager on every call, so a read never
/// picks up the context of another read.
class FlagManager {
  /// Creates a flag manager
  FlagManager({
    required ApiClient apiClient,
    required Cache cache,
    required RuleEngine ruleEngine,
    int cacheTtl = 3600,
    ZenmanageLogger? logger,
  })  : _apiClient = apiClient,
        _cache = cache,
        _ruleEngine = ruleEngine,
        _cacheTtl = cacheTtl,
        _logger = logger ?? const NullLogger(),
        _rules = _RulesStore();

  FlagManager._fork(FlagManager parent)
      : _apiClient = parent._apiClient,
        _cache = parent._cache,
        _ruleEngine = parent._ruleEngine,
        _cacheTtl = parent._cacheTtl,
        _logger = parent._logger,
        _rules = parent._rules;

  final ApiClient _apiClient;
  final Cache _cache;
  final RuleEngine _ruleEngine;
  final int _cacheTtl;
  final ZenmanageLogger _logger;
  final _RulesStore _rules;
  final List<Context> _contexts = [];

  /// Returns a new manager with no context that shares this manager's rules
  /// and caches.
  ///
  /// Each read should use its own manager, so that its context can't be
  /// replaced by another read that is in flight at the same time. This is what
  /// [Zenmanage.flags] does for you.
  FlagManager fork() => FlagManager._fork(this);

  /// Sets context for the next flag evaluations
  ///
  /// Context is used for personalization and targeting. Call this before
  /// checking flags if you want to provide user/entity information.
  ///
  /// The context applies to this manager only.
  ///
  /// Example:
  /// ```dart
  /// final manager = zenmanage.flags();
  /// manager.withContext(Context.user(id: 'user123', name: 'John'));
  /// final flag = await manager.single('new-dashboard');
  /// ```
  FlagManager withContext(Context context) {
    _contexts.clear();
    _contexts.add(context);
    return this;
  }

  /// Sets multiple contexts for the next flag evaluations
  FlagManager withContexts(List<Context> contexts) {
    _contexts.clear();
    _contexts.addAll(contexts);
    return this;
  }

  /// Clears all context
  FlagManager clearContext() {
    _contexts.clear();
    return this;
  }

  /// Prefetches and caches rules.
  ///
  /// Call this during app startup to warm up the SDK before first flag access.
  /// The [contexts] are used for this fetch only; they are not kept for later
  /// reads.
  ///
  /// Throws [ApiException] if the rules can't be loaded and there are none from
  /// an earlier load to serve. [single] and [all] don't, so call this (or
  /// [Zenmanage.initialize]) to find out why a load failed.
  Future<void> prefetch({List<Context>? contexts}) async {
    await _getRulesJson(List<Context>.of(contexts ?? _contexts));
  }

  /// Evaluates a single flag by key
  ///
  /// Fetches rules from the API if not cached, then evaluates locally.
  ///
  /// When [defaultValue] is given, it is returned (and reported as the default
  /// used) if the flag isn't in the rules, and also if the rules can't be
  /// loaded at all: an invalid key, no network, and nothing cached.
  ///
  /// Without a [defaultValue], throws [FlagNotFoundException] in both cases. It
  /// never throws the error that made the load fail: that is logged, and
  /// [prefetch] throws it.
  ///
  /// Example:
  /// ```dart
  /// final flag = await zenmanage.flags().single('new-dashboard');
  /// if (flag.isEnabled()) {
  ///   showNewDashboard();
  /// }
  /// ```
  Future<Flag> single(String flagKey, {dynamic defaultValue}) async {
    // Take this read's contexts now. The rules fetch below is async, and the
    // contexts must not change under it if this manager is reused meanwhile.
    final contexts = List<Context>.of(_contexts);

    final rules = await _rulesForRead(contexts);

    final flag = rules == null
        ? null
        : _ruleEngine.evaluateFlag(
            flagKey: flagKey,
            rulesJson: rules,
            contexts: contexts.isNotEmpty ? contexts : null,
            defaultValue: defaultValue,
          );

    if (flag != null) {
      // Report usage in background, including the default value so it's
      // recorded even when the flag was found and evaluated normally
      unawaited(_apiClient.reportUsage(
        flagKey: flagKey,
        flagValue: flag.value,
        context: contexts.isNotEmpty ? contexts.first : null,
        defaultValue: defaultValue,
      ));

      return flag;
    }

    if (defaultValue != null) {
      final fallbackFlag = _flagFromDefault(flagKey, defaultValue);

      // Report usage in background, including the default value that was used
      unawaited(_apiClient.reportUsage(
        flagKey: flagKey,
        flagValue: fallbackFlag.value,
        context: contexts.isNotEmpty ? contexts.first : null,
        defaultValue: defaultValue,
      ));

      return fallbackFlag;
    }

    throw FlagNotFoundException(flagKey);
  }

  /// Builds a [Flag] from a caller-supplied default value when the flag
  /// couldn't be resolved from rules.
  Flag _flagFromDefault(String flagKey, dynamic defaultValue) {
    final String type;
    if (defaultValue is bool) {
      type = 'boolean';
    } else if (defaultValue is num) {
      type = 'number';
    } else if (defaultValue is Map || defaultValue is List) {
      type = 'json';
    } else {
      type = 'string';
    }

    return Flag(key: flagKey, value: defaultValue, type: type);
  }

  /// Retrieves all available flags
  ///
  /// Returns a list of all flags from the rules. The list is empty if the rules
  /// have no flags, and also if they can't be loaded and there are none from an
  /// earlier load to serve. It doesn't throw then: the failure is logged, and
  /// [prefetch] throws it.
  ///
  /// Example:
  /// ```dart
  /// final flags = await zenmanage.flags().all();
  /// for (final flag in flags) {
  ///   print('\${flag.key}: \${flag.value}');
  /// }
  /// ```
  Future<List<Flag>> all() async {
    final contexts = List<Context>.of(_contexts);
    final rules = await _rulesForRead(contexts);
    if (rules == null) return [];

    return _ruleEngine.evaluateAllFlags(
      rulesJson: rules,
      contexts: contexts.isNotEmpty ? contexts : null,
    );
  }

  /// Retrieves a flag, or returns a default if not found
  ///
  /// [defaultFlag] is also returned if the rules can't be loaded.
  ///
  /// Useful when you want a default value instead of an exception.
  ///
  /// Example:
  /// ```dart
  /// final flag = await zenmanage.flags()
  ///   .singleOrDefault('new-dashboard', Flag(
  ///     key: 'new-dashboard',
  ///     value: false,
  ///     type: 'boolean',
  ///   ));
  /// ```
  Future<Flag> singleOrDefault(String flagKey, Flag defaultFlag) async {
    try {
      return await single(flagKey);
    } catch (e) {
      return defaultFlag;
    }
  }

  /// Clears the rules cache
  Future<void> clearCache() async {
    await _cache.clear();
    _rules.cachedRules = null;
    _rules.lastFetchTime = null;
  }

  /// The rules to evaluate a flag with, or null if there are none to serve.
  ///
  /// A read never throws because of a failed load, whatever the error: one that
  /// comes from the app's own [Cache] or logger must not break a flag read
  /// either. [_getRulesJson] has logged the error, and [prefetch] throws it.
  Future<String?> _rulesForRead(List<Context> contexts) async {
    try {
      return await _getRulesJson(contexts);
    } catch (_) {
      return null;
    }
  }

  /// Retrieves and caches rules from the API
  ///
  /// If that fails, returns the rules of an earlier load. Throws the error of
  /// the load, after logging it, only when there are none.
  Future<String> _getRulesJson(List<Context> contexts) async {
    // Check if we have fresh cached rules
    final cached = _rules.cachedRules;
    final fetchedAt = _rules.lastFetchTime;
    if (cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt).inSeconds < _cacheTtl) {
      return cached;
    }

    // Try to fetch from API
    try {
      final response = await _apiClient.fetchRules(
        contexts: contexts.isNotEmpty ? contexts : null,
      );

      final rulesJson = response['rules'] as String? ?? '';
      // Check the body before it replaces anything: an unreadable file is a
      // failed load, and the rules already in memory and saved stay.
      if (!isRulesBody(rulesJson)) {
        throw ApiException('Rules response is not a valid rules file');
      }

      _rules.cachedRules = rulesJson;
      _rules.lastFetchTime = DateTime.now();

      // Update persistent cache
      await _cache.setRules(rulesJson);

      return rulesJson;
    } catch (e) {
      // Fall back to persistent cache
      final cachedRules = await _savedRules();
      if (cachedRules != null) {
        _rules.cachedRules = cachedRules;
        return cachedRules;
      }

      // Nothing usable is saved. Keep serving the rules already in memory,
      // without marking them fresh, so the next call tries the fetch again.
      final stale = _rules.cachedRules;
      if (stale != null) return stale;

      // There is nothing to serve. This is logged here, where the load ends,
      // and not in the reads that asked for it, so it is said once for a load.
      _logger.warn('Failed to load rules, falling back to defaults', {
        'error': _messageOf(e),
        if (e is ApiException && e.statusCode != null)
          'statusCode': e.statusCode,
      });
      rethrow;
    }
  }

  /// The rules in the persistent cache, or null if it has no usable ones.
  ///
  /// A cache that can't be read counts as an empty one. Its error must not
  /// replace the one that made the load fail, or hide the rules in memory.
  Future<String?> _savedRules() async {
    try {
      final saved = await _cache.getRules();
      return saved != null && isRulesBody(saved) ? saved : null;
    } catch (e) {
      _logger.warn('Failed to read the saved rules', {'error': _messageOf(e)});
      return null;
    }
  }

  static String _messageOf(Object error) =>
      error is ZenmanageException ? error.message : error.toString();
}
