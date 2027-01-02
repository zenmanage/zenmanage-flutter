/// Main Zenmanage SDK class
library;

import 'api_client.dart';
import 'config/config.dart';
import 'context/context.dart';
import 'exceptions/exceptions.dart';
import 'flag/flag_manager.dart';
import 'flag/rule_store.dart';
import 'rule_engine.dart';

/// Main entry point for the Zenmanage Flutter SDK
///
/// Provides access to feature flags with local evaluation.
///
/// Example usage:
/// ```dart
/// final zenmanage = Zenmanage(
///   ConfigBuilder.create()
///     .withEnvironmentToken('mob_your_token_here')
///     .build(),
/// );
///
/// // Check a flag
/// final flag = await zenmanage.flags().single('new-dashboard');
/// if (flag.isEnabled()) {
///   showNewDashboard();
/// }
///
/// // Check a flag with context
/// final userContext = Context.user(id: 'user123', name: 'John');
/// final betaAccess = await zenmanage.flags()
///   .withContext(userContext)
///   .single('beta-program');
///
/// if (betaAccess.isEnabled()) {
///   enableBetaFeatures();
/// }
/// ```
class Zenmanage {
  /// Creates a Zenmanage SDK instance
  Zenmanage(Config config)
      : _config = config,
        _flagManager = _createFlagManager(config) {
    ruleStores[this] = ruleStores[_flagManager];
  }

  final Config _config;
  final FlagManager _flagManager;

  /// Returns a flag manager for evaluating flags.
  ///
  /// Every call returns a new manager with no context, so a context set with
  /// `withContext()` applies to that read only. All managers share one set of
  /// fetched rules, the load that fetches them, and the wait after a failed one.
  FlagManager flags() => _flagManager.fork();

  /// Returns the current cache backend name
  String get cacheBackendName => _config.cache.backendName;

  /// Initializes the SDK asynchronously by prefetching rules.
  ///
  /// Use this during app startup to avoid first-render latency when checking flags.
  ///
  /// Throws [ApiException] if the rules can't be loaded and there are none from
  /// an earlier load to serve. Flag reads don't: they fall back to the default
  /// you give them.
  ///
  /// When there are no rules at all, it tries again each time you call it, for
  /// example from a Retry button. With rules in memory it asks the API only when
  /// a flag read would. See [FlagManager.prefetch].
  Future<void> initialize({List<Context>? contexts}) async {
    await _flagManager.prefetch(contexts: contexts);
  }

  /// Clears all cached rules, in memory and saved
  ///
  /// The next flag read asks the API for them, also right after a failed load.
  /// See [FlagManager.clearCache].
  Future<void> clearCache() async {
    await _flagManager.clearCache();
  }

  /// Static factory for creating from configuration
  static FlagManager _createFlagManager(Config config) {
    final apiClient = ApiClient(
      environmentToken: config.environmentToken,
      apiEndpoint: config.apiEndpoint,
      enableUsageReporting: config.enableUsageReporting,
      sdkVersion: config.sdkVersion,
      clientAgent: config.clientAgent,
      requestTimeout: config.requestTimeout,
      logger: config.logger,
    );

    final ruleEngine = RuleEngine();

    return FlagManager(
      apiClient: apiClient,
      cache: config.cache,
      ruleEngine: ruleEngine,
      cacheTtl: config.cacheTtl,
      logger: config.logger,
    );
  }
}
