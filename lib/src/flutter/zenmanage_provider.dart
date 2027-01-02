library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../context/context.dart';
import '../exceptions/exceptions.dart';
import '../flag/flag.dart';
import '../flag/rule_store.dart';
import '../zenmanage.dart';

/// Provides a [Zenmanage] instance to the widget subtree.
class ZenmanageProvider extends InheritedWidget {
  /// Creates a Zenmanage provider.
  const ZenmanageProvider({
    super.key,
    required this.zenmanage,
    required super.child,
  });

  /// The SDK instance available to descendants.
  final Zenmanage zenmanage;

  /// Returns the nearest [Zenmanage] instance from context.
  static Zenmanage of(BuildContext context) {
    final provider =
        context.dependOnInheritedWidgetOfExactType<ZenmanageProvider>();
    assert(provider != null, 'No ZenmanageProvider found in widget tree.');
    return provider!.zenmanage;
  }

  @override
  bool updateShouldNotify(ZenmanageProvider oldWidget) =>
      zenmanage != oldWidget.zenmanage;
}

/// Initializes the SDK asynchronously and exposes it via [ZenmanageProvider].
///
/// While [Zenmanage.initialize] runs, it shows [loadingBuilder] (or an empty
/// box). Then it shows [child] inside a [ZenmanageProvider].
///
/// If initialization fails, the rules could not be loaded. The app still
/// starts: unless you pass an [errorBuilder], it shows [child] anyway, and
/// every flag read falls back to the default you gave it (or to the saved or
/// in-memory rules, when there are any). Use [onError] to find out about the
/// failure without changing what is on screen.
///
/// With an [errorBuilder], the error screen replaces [child]. While it is shown,
/// this widget tries again when the wait after the failed load is over: after 30
/// seconds, or the cache TTL if that is shorter. It shows [child] once the rules
/// are loaded, also when another call loaded them, such as
/// [Zenmanage.initialize] from a Retry button on your error screen.
class ZenmanageInitializer extends StatefulWidget {
  /// Creates a startup wrapper that initializes Zenmanage before rendering [child].
  const ZenmanageInitializer({
    super.key,
    required this.zenmanage,
    required this.child,
    this.contexts = const <Context>[],
    this.loadingBuilder,
    this.errorBuilder,
    this.onError,
  });

  /// SDK instance to initialize and provide.
  final Zenmanage zenmanage;

  /// Child subtree that can consume [ZenmanageProvider].
  final Widget child;

  /// Optional contexts used during initial prefetch.
  final List<Context> contexts;

  /// Optional loading UI while initialization is in progress.
  final WidgetBuilder? loadingBuilder;

  /// Optional error UI when initialization fails.
  ///
  /// It replaces [child] until the rules are loaded. It stays while the widget
  /// tries again, and is built again with the new error if that fails too. Leave
  /// it out to show [child] after a failed load, so the app runs on its flag
  /// defaults.
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;

  /// Called once with the error when initialization fails. If a later try fails
  /// too, it isn't called again. If [zenmanage] is replaced during the first
  /// load, only the new client's failure counts.
  ///
  /// It runs whether or not you pass an [errorBuilder], and it doesn't change
  /// what is shown. Use it to log the failure or send it to your error
  /// reporting. An exception thrown from it is not caught.
  final void Function(Object error, StackTrace? stackTrace)? onError;

  @override
  State<ZenmanageInitializer> createState() => _ZenmanageInitializerState();
}

class _ZenmanageInitializerState extends State<ZenmanageInitializer> {
  bool _isLoading = true;

  /// Why the last try failed, or null once the rules are loaded.
  Object? _error;
  StackTrace? _stackTrace;

  /// Runs while the error screen is shown, except during a try.
  Timer? _retryTimer;

  /// Stands for the try in progress, if any. The result of an older one, for a
  /// client that was replaced since, is ignored.
  Object? _currentTry;

  bool _hasReported = false;

  /// The last [ZenmanageInitializer.onError]. A load can fail after this widget
  /// has left the tree. That is still worth reporting, but `widget` must not be
  /// read any more then.
  void Function(Object error, StackTrace? stackTrace)? _onError;

  /// The store that [_onRules] listens to while the error screen is shown.
  RuleStore? _store;
  late final void Function() _onRules = Zone.current.bindCallbackGuarded(_try);

  @override
  void initState() {
    super.initState();
    _onError = widget.onError;
    unawaited(_try());
  }

  @override
  void didUpdateWidget(covariant ZenmanageInitializer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _onError = widget.onError;
    final isWaiting =
        _isLoading || (_error != null && widget.errorBuilder != null);
    if (isWaiting && oldWidget.zenmanage != widget.zenmanage) {
      // The load, or the wait and the error, were those of the other client.
      unawaited(_try());
    } else if ((oldWidget.errorBuilder == null) !=
        (widget.errorBuilder == null)) {
      _scheduleRetry();
    }
  }

  @override
  void dispose() {
    _stopWaiting();
    super.dispose();
  }

  /// Shows the outcome of a try, unless the widget is gone.
  void _finish([Object? error, StackTrace? stackTrace]) {
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _error = error;
      _stackTrace = stackTrace;
    });
    _scheduleRetry();
  }

  /// Tries again when the wait is over, if the error screen is shown.
  void _scheduleRetry() {
    _stopWaiting();
    if (_error == null || widget.errorBuilder == null) return;
    if (_currentTry != null) return;

    // A subclass or a mock may have none.
    final store = _store = ruleStores[widget.zenmanage];
    store?.addListener(_onRules);

    final failedLoads = store?.failedLoads;
    final waitLeft = store?.waitLeft ?? Duration.zero;
    _retryTimer = Timer(
      waitLeft > Duration.zero ? waitLeft : RuleStore.longestWait,
      () {
        // A flag read somewhere else can have tried and failed since. Then there
        // is a new wait.
        store != null &&
                store.failedLoads != failedLoads &&
                store.waitLeft > Duration.zero
            ? _scheduleRetry()
            : _try();
      },
    );
  }

  void _stopWaiting() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _store?.removeListener(_onRules);
    _store = null;
  }

  Future<void> _try() async {
    _stopWaiting();
    final thisTry = _currentTry = Object();
    Object? failure;
    StackTrace? trace;
    try {
      await widget.zenmanage.initialize(contexts: widget.contexts);
    } catch (error, stackTrace) {
      failure = error;
      trace = stackTrace;
    }

    if (!identical(_currentTry, thisTry)) return;
    _currentTry = null;
    // First, because the callback may throw.
    _finish(failure, trace);
    if (failure != null && !_hasReported) {
      _hasReported = true;
      _onError?.call(failure, trace);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return widget.loadingBuilder?.call(context) ?? const SizedBox.shrink();
    }

    final error = _error;
    final errorBuilder = widget.errorBuilder;
    if (error != null && errorBuilder != null) {
      return errorBuilder(context, error, _stackTrace);
    }

    // Without an error screen, the app is shown after a failed load too. Flag
    // reads use their defaults then, and load the rules again by themselves.
    return ZenmanageProvider(
      zenmanage: widget.zenmanage,
      child: widget.child,
    );
  }
}

/// Widget-level helper for reading and rendering one feature flag.
class ZenmanageFlagBuilder extends StatefulWidget {
  /// Creates a flag-aware widget.
  const ZenmanageFlagBuilder({
    super.key,
    required this.flagKey,
    required this.builder,
    this.defaultValue,
    this.context,
  });

  /// Flag key to evaluate.
  final String flagKey;

  /// Optional default value used when the flag does not exist, or when the
  /// rules can't be loaded.
  ///
  /// Without it, [builder] gets a snapshot whose error is a
  /// [FlagNotFoundException] in both cases. Use [ZenmanageInitializer.onError]
  /// to find out why the rules couldn't be loaded.
  final dynamic defaultValue;

  /// Optional evaluation context for this widget.
  final Context? context;

  /// Builder that receives loading/error/data states.
  final Widget Function(BuildContext, AsyncSnapshot<Flag>) builder;

  @override
  State<ZenmanageFlagBuilder> createState() => _ZenmanageFlagBuilderState();
}

class _ZenmanageFlagBuilderState extends State<ZenmanageFlagBuilder> {
  late Future<Flag> _flagFuture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _flagFuture = _loadFlag(context);
  }

  @override
  void didUpdateWidget(covariant ZenmanageFlagBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.flagKey != widget.flagKey ||
        oldWidget.defaultValue != widget.defaultValue ||
        oldWidget.context != widget.context) {
      _flagFuture = _loadFlag(context);
    }
  }

  Future<Flag> _loadFlag(BuildContext context) async {
    final zenmanage = ZenmanageProvider.of(context);
    // flags() returns a manager of its own, so this widget's context can't
    // leak into (or be replaced by) another widget's read.
    final manager = zenmanage.flags();

    if (widget.context != null) {
      manager.withContext(widget.context!);
    }

    if (widget.defaultValue != null) {
      return manager.singleOrDefault(
        widget.flagKey,
        Flag(
          key: widget.flagKey,
          value: widget.defaultValue,
          type: _inferFlagType(widget.defaultValue),
        ),
      );
    }

    return manager.single(widget.flagKey);
  }

  static String _inferFlagType(dynamic value) {
    if (value is bool) return 'boolean';
    if (value is num) return 'number';
    if (value is String) return 'string';
    if (value is List || value is Map) return 'json';
    return 'boolean';
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Flag>(
      future: _flagFuture,
      builder: widget.builder,
    );
  }
}
