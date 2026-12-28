library;

import 'package:flutter/widgets.dart';

import '../context/context.dart';
import '../exceptions/exceptions.dart';
import '../flag/flag.dart';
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
/// failure without changing what is on screen. With an [errorBuilder], the
/// error screen replaces [child], as before.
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
  /// It replaces [child]. Leave it out to show [child] after a failed load, so
  /// the app runs on its flag defaults.
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;

  /// Called once with the error when initialization fails.
  ///
  /// It runs whether or not you pass an [errorBuilder], and it doesn't change
  /// what is shown. Use it to log the failure or send it to your error
  /// reporting. An exception thrown from it is not caught.
  final void Function(Object error, StackTrace? stackTrace)? onError;

  @override
  State<ZenmanageInitializer> createState() => _ZenmanageInitializerState();
}

class _ZenmanageInitializerState extends State<ZenmanageInitializer> {
  late Future<void> _initializationFuture;

  @override
  void initState() {
    super.initState();
    _initializationFuture = widget.zenmanage.initialize(
      contexts: widget.contexts,
    );
    // The load can fail after this widget has left the tree. The failure is
    // still worth reporting then, but `widget` must not be read once the state
    // is disposed, so keep the callback from now to fall back on.
    final startedWith = widget.onError;
    _initializationFuture.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        (mounted ? widget.onError : startedWith)?.call(error, stackTrace);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initializationFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          if (widget.errorBuilder != null) {
            return widget.errorBuilder!(
              context,
              snapshot.error!,
              snapshot.stackTrace,
            );
          }
          // No error screen was asked for, so fall through to the app. Flag
          // reads use their defaults while the rules can't be loaded.
        } else if (snapshot.connectionState != ConnectionState.done) {
          if (widget.loadingBuilder != null) {
            return widget.loadingBuilder!(context);
          }
          return const SizedBox.shrink();
        }

        return ZenmanageProvider(
          zenmanage: widget.zenmanage,
          child: widget.child,
        );
      },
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
