/// Flag manager for evaluating feature flags
library;

import 'dart:async';

import 'flag.dart';
import 'rule_store.dart';
import '../api_client.dart';
import '../rule_engine.dart';
import '../cache/cache.dart';
import '../context/context.dart';
import '../exceptions/exceptions.dart';
import '../logging/logger.dart';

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
        _ruleEngine = ruleEngine,
        _rules = RuleStore(
          apiClient: apiClient,
          cache: cache,
          cacheTtl: cacheTtl,
          logger: logger ?? const NullLogger(),
        ) {
    ruleStores[this] = _rules;
  }

  FlagManager._fork(FlagManager parent)
      : _apiClient = parent._apiClient,
        _ruleEngine = parent._ruleEngine,
        _rules = parent._rules;

  final ApiClient _apiClient;
  final RuleEngine _ruleEngine;
  final RuleStore _rules;
  final List<Context> _contexts = [];

  /// Returns a new manager with no context that shares this manager's rules,
  /// their load and the wait after a failed one.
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
  /// It makes no request while the rules in memory are good, or while a load is
  /// in progress: it shares the result of that one.
  ///
  /// Throws [ApiException] if the rules can't be loaded and there are none from
  /// an earlier load to serve. [single] and [all] don't, so call this (or
  /// [Zenmanage.initialize]) to find out why a load failed. When there are no
  /// rules at all, it tries again each time you call it, also in the 30 seconds
  /// after a failed load in which flag reads don't. So you can call it from a
  /// Retry button.
  Future<void> prefetch({List<Context>? contexts}) =>
      _rules.prefetch(List<Context>.of(contexts ?? _contexts));

  /// Evaluates a single flag by key
  ///
  /// Fetches rules from the API if they are due, then evaluates locally. They
  /// are due when there are none yet, and after the cache TTL. After a failed
  /// load, no read asks for them for 30 seconds, or for the cache TTL if that is
  /// shorter. Until then reads use the old rules, or the defaults.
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

    final rules = await _rules.rulesForRead(contexts);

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
  /// This reports no usage. Each flag reports it once, when its value is first
  /// read, with the context of this call.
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
    final rules = await _rules.rulesForRead(contexts);
    if (rules == null) return [];

    final flags = _ruleEngine.evaluateAllFlags(
      rulesJson: rules,
      contexts: contexts.isNotEmpty ? contexts : null,
    );

    // A copy, because the app can change the attributes before it reads a flag.
    final context = contexts.isNotEmpty ? _copyOf(contexts.first) : null;
    return [for (final flag in flags) _reportingWhenRead(flag, context)];
  }

  Flag _reportingWhenRead(Flag flag, Context? context) {
    final value = flag.value;
    return reportingWhenRead(
      flag,
      () => unawaited(_apiClient.reportUsage(
        flagKey: flag.key,
        flagValue: value,
        context: context,
      )),
    );
  }

  static Context _copyOf(Context context) => context.copyWith(
        attributes: {
          for (final MapEntry(:key, :value) in context.attributes.entries)
            key: _copyOfValue(value),
        },
      );

  static dynamic _copyOfValue(dynamic value) => switch (value) {
        List() => [for (final inner in value) _copyOfValue(inner)],
        Map() => {
            for (final entry in value.entries)
              entry.key: _copyOfValue(entry.value),
          },
        _ => value,
      };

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

  /// Clears the rules, in memory and saved, for this manager and all its forks
  ///
  /// It also ends the wait after a failed load, so the next read asks the API. If
  /// a load is in progress, the rules it gets from the API after this call are
  /// used and saved. What it already had is not.
  ///
  /// Throws what the cache throws, a [CacheException] for
  /// [SharedPreferencesCache], or if the cache takes longer than 10 seconds. The
  /// rules in memory are gone then too, but the saved ones may still be there.
  Future<void> clearCache() => _rules.clear();
}
