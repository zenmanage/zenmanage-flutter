/// Holds the rules of a client, and loads them when they are due
library;

import 'dart:async';
import 'dart:math' as math;

import '../api_client.dart';
import '../cache/cache.dart';
import '../context/context.dart';
import '../exceptions/exceptions.dart';
import '../logging/logger.dart';
import '../logging/safe_logger.dart';
import '../rules_body.dart';
import 'rules_clock.dart';

/// The store of a flag manager or a client, for the widgets of this package.
///
/// It isn't a member of those classes, because that would add it to the public
/// API and break every class that implements them, such as a mock.
final Expando<RuleStore> ruleStores = Expando<RuleStore>('zenmanage rules');

/// The zone value with the [_Load] that the running code is a part of.
final Object _ownLoad = Object();

/// The rules of a flag manager and all its forks.
///
/// - One load runs at a time. Without rules, reads wait for it. With rules, only
///   the read that starts a reload waits for it. The others use the old rules.
/// - After a failed load, reads use the old rules, or the defaults, and don't
///   ask again until a wait is over.
/// - Rules that were asked for later replace older ones, never the other way
///   around, whether they come from the API or the cache.
///
/// A load runs in the zone of the caller that starts it, as every request of
/// this SDK did before loads were shared. An app or a test can replace the HTTP
/// client or the timers with a zone, and that has to keep working. The other
/// callers must not depend on that zone, though: it can have an error handler
/// of its own, or be the fake-async one of a widget test that is over, in which
/// nothing runs any more. So each caller waits for a future of its own zone (see
/// [_Signal]) that never fails, and a load whose zone doesn't answer is given up
/// (see [_giveUpIfDead]).
class RuleStore {
  /// Creates a store with no rules. They are loaded when they are needed.
  RuleStore({
    required ApiClient apiClient,
    required Cache cache,
    required int cacheTtl,
    required ZenmanageLogger logger,
  })  : _apiClient = apiClient,
        _cache = cache,
        _logger = SafeLogger(logger),
        _lifetime = cacheTtl.clamp(0, _longestTtl) * 1000 {
    _state = _RulesState(null, goodFor: 0, clock: _clock);
  }

  /// How long no read asks for the rules after a load failed, or the cache TTL
  /// if that is shorter.
  static const Duration longestWait = Duration(seconds: 30);

  /// How long one call to the cache may take. A plugin can fail to answer, and
  /// without a limit the rules would never be loaded again.
  static const Duration cacheTimeout = Duration(seconds: 10);

  /// How soon a zone must run a timer that is due at once. One that works does
  /// so before a later timer of any other zone, however busy the app is.
  static const Duration _zoneTimeout = Duration(seconds: 1);

  /// A hundred years in seconds. More doesn't fit in the integers of the web.
  static const int _longestTtl = 100 * 365 * 24 * 60 * 60;

  final ApiClient _apiClient;
  final Cache _cache;
  final ZenmanageLogger _logger;
  final RulesClock _clock = rulesClock;

  /// How long loaded rules are good for, in milliseconds.
  final int _lifetime;

  late _RulesState _state;
  _Load? _load;

  /// The call to [Cache.setRules] in progress.
  _Signal? _saving;

  /// The calls to [clear] in progress, and the end of the last one.
  int _clearing = 0;
  _Signal? _cleared;

  /// The times of rules that this store replaced with ones that seem older,
  /// because the clock was set back. The cache can still have them, when it
  /// failed to save what replaced them.
  final Set<int> _replacedTimes = {};

  /// The writes to the cache that took too long and haven't been put right yet.
  /// See [_putRight].
  int _lateWrites = 0;

  /// How often [clear] was called.
  int _clears = 0;

  final Set<void Function()> _listeners = {};

  /// How many loads have failed. A caller can tell from it that another one did.
  int get failedLoads => _failedLoads;
  int _failedLoads = 0;

  /// What is left of the wait after a failed load.
  Duration get waitLeft => Duration(
        milliseconds: math.max(0, _state.goodFor - _state.age(_clock)),
      );

  int get _failedLoadWait => _lifetime > 0
      ? math.min(_lifetime, longestWait.inMilliseconds)
      : longestWait.inMilliseconds;

  /// Calls [listener] each time a load puts rules in memory. It must not throw.
  void addListener(void Function() listener) => _listeners.add(listener);

  /// Stops calling [listener].
  void removeListener(void Function() listener) => _listeners.remove(listener);

  /// The rules to evaluate a flag with, loaded first when they are due. Null if
  /// there are none to serve. Never throws.
  FutureOr<String?> rulesForRead(List<Context> contexts) {
    final now = _state;
    if (!now.isDue(_clock)) return now.rules?.json;
    return _loadIfDue(contexts).then((result) => result.rules?.json);
  }

  /// Loads the rules if they are due, or if there are none.
  ///
  /// This is the app's explicit request, so without rules it doesn't wait after
  /// a failed load. Throws the error of the load if there is nothing to serve.
  Future<void> prefetch(List<Context> contexts) async {
    final result = await _loadIfDue(contexts, isExplicit: true);
    final error = result.error;
    if (result.rules == null && error != null) {
      Error.throwWithStackTrace(error, result.stackTrace ?? StackTrace.current);
    }
  }

  Future<_Result> _loadIfDue(
    List<Context> contexts, {
    bool isExplicit = false,
  }) async {
    while (true) {
      final now = _state;
      if (!now.isDue(_clock) && (now.rules != null || !isExplicit)) {
        return _Result(now.rules);
      }

      final running = _load;
      if (running == null) {
        final load = _start(contexts);
        // Until the rules are saved, not just loaded: an app that reads one flag
        // and exits would never save them otherwise.
        await load.ended.wait();
        final result = _resultOf(load);
        if (result != null) return result;
      } else if (now.rules != null) {
        // Not even a load that hangs may keep later ones from starting.
        if (_clock.elapsed >= running.checkZoneAt) {
          running.checkZoneAt = _clock.elapsed + _longestLoad;
          _giveUpIfDead(running, once: true);
        }
        return _Result(now.rules);
      } else if (_isInside(running)) {
        // The cache or the logger reads a flag during a load. It gets what there
        // is, since the load may not go on until it has returned.
        return _Result(
          null,
          ApiException(
            'The cache or the logger can\'t load the rules while they are '
            'being loaded',
          ),
        );
      } else if (!running.settled.isFired) {
        await _waitFor(running, running.settled);
        final result = _resultOf(running);
        if (result != null) return result;
      } else {
        // Its rules were cleared while it was saving them.
        await _waitFor(running, running.ended);
      }
    }
  }

  /// What the callers of [load] get, or null if it was given up. Rules that were
  /// cleared since still go to the callers that were waiting for them.
  _Result? _resultOf(_Load load) {
    final rules = _state.rules ?? load.rules;
    return rules == null && load.error == null
        ? null
        : _Result(rules, load.error, load.stackTrace);
  }

  _Load _start(List<Context> contexts) {
    final load = _Load(Zone.current, _clock.elapsed + _longestLoad);
    final zone = Zone.current.fork(zoneValues: {_ownLoad: load});
    _load = load;
    zone.run(() => unawaited(_run(load, contexts)));
    return load;
  }

  /// How long a load can take at most, in milliseconds: two requests for each
  /// attempt, and what the cache may add. The delays between them fit in too.
  int get _longestLoad =>
      (_apiClient.requestTimeout * 2 * ApiClient.maxAttempts + cacheTimeout * 4)
          .inMilliseconds;

  /// Waits for a signal of a load that another caller started.
  Future<void> _waitFor(_Load load, _Signal signal) async {
    final check = _giveUpIfDead(load, once: false);
    try {
      await signal.wait();
    } finally {
      check?.cancel();
    }
  }

  /// Gives [load] up if the zone it runs in has stopped running anything.
  ///
  /// Its result is ignored then, and whoever waits for it starts another one.
  /// Checks [once], or until the timer that it returns is cancelled.
  Timer? _giveUpIfDead(_Load load, {required bool once}) {
    if (identical(Zone.current, load.zone)) return null;

    var hasAnswered = false;
    void ask() => load.zone.run(() => Timer.run(() => hasAnswered = true));

    ask();
    return Timer.periodic(_zoneTimeout, (timer) {
      if (!hasAnswered) _end(load);
      if (once || !hasAnswered) {
        timer.cancel();
      } else {
        hasAnswered = false;
        ask();
      }
    });
  }

  /// Runs a load to its end. Never throws, so nobody has to look at its future.
  Future<void> _run(_Load load, List<Context> contexts) async {
    try {
      final askedAt = _clock.wallTime;
      final _Rules rules;
      try {
        final response = await _apiClient.fetchRules(
          contexts: contexts.isNotEmpty ? contexts : null,
        );
        final json = response['rules'] as String? ?? '';
        // Check the body before it replaces anything: an unreadable file is a
        // failed load, and the rules already in memory and saved stay.
        if (!isRulesBody(json)) {
          throw ApiException('Rules response is not a valid rules file');
        }
        rules = _Rules(withAskedAt(json, askedAt), askedAt);
      } catch (error, stackTrace) {
        await _fail(load, error, stackTrace);
        return;
      }

      if (!_isCurrent(load)) return;
      final replaced = _state.rules;
      final replacedTime = replaced?.askedAt;
      if (replacedTime != null && replaced!.isNewerThan(rules)) {
        _replacedTimes.add(replacedTime);
      }
      final clears = _clears;
      _settle(load, rules, goodFor: _lifetime);
      await _save(load, rules, clears: clears);
    } catch (error, stackTrace) {
      // What can go wrong is handled further down. This is for the rest.
      load.error ??= error;
      load.stackTrace ??= stackTrace;
    } finally {
      if (_isCurrent(load) && !load.settled.isFired) {
        _settle(load, _state.rules, goodFor: _failedLoadWait);
      }
      _end(load);
    }
  }

  /// Whether [load] may still change anything. Not when it was given up.
  bool _isCurrent(_Load load) => identical(_load, load);

  /// Whether the running code is a part of [load].
  static bool _isInside(_Load? load) =>
      load != null && identical(Zone.current[_ownLoad], load);

  void _end(_Load load) {
    if (_isCurrent(load)) _load = null;
    load.settled.fire();
    load.ended.fire();
  }

  /// Starts the wait after a load that failed, and logs it.
  ///
  /// The old rules can be the saved ones, however old they are: when the app
  /// starts in an outage, or when they were asked for later than those in memory.
  Future<void> _fail(_Load load, Object error, StackTrace stackTrace) async {
    final saved = await _readCache(load);
    if (!_isCurrent(load)) return;

    load.error = error;
    load.stackTrace = stackTrace;
    final inMemory = _state.rules;
    final rules = saved != null && _isNewer(saved, inMemory) ? saved : inMemory;
    _failedLoads++;
    _settle(load, rules, goodFor: _failedLoadWait);

    _logger.warn(
      rules == null
          ? 'Failed to load rules, falling back to defaults'
          : 'Failed to load rules, keeping the old rules',
      {
        'error': _messageOf(error),
        if (error is ApiException && error.statusCode != null)
          'statusCode': error.statusCode,
      },
    );
  }

  /// Replaces the state, and releases the callers that wait for it.
  void _settle(_Load load, _Rules? rules, {required int goodFor}) {
    _state = _RulesState(rules, goodFor: goodFor, clock: _clock);
    load.rules = rules;
    load.settled.fire();
    if (rules != null) {
      for (final listener in _listeners.toList()) {
        listener();
      }
    }
  }

  /// Whether something else that uses this cache asked for the [saved] rules
  /// later. Rules that this store has replaced are not such rules, even if the
  /// clock was set back since.
  bool _isNewer(_Rules saved, _Rules? inMemory) =>
      saved.isNewerThan(inMemory) && !_replacedTimes.contains(saved.askedAt);

  /// Saves rules that were just loaded. If that fails, they stay in memory.
  Future<void> _save(_Load load, _Rules rules, {required int clears}) async {
    bool isUnwanted() => !_isCurrent(load) || clears != _clears;

    // Something else that uses this cache can have asked later, and saved its
    // rules already. Those stay, and are used here too.
    final saved = await _readCache(load);
    if (isUnwanted()) return;
    if (saved != null && _isNewer(saved, rules)) {
      final age = math.max(0, _clock.wallTime - (saved.askedAt ?? 0));
      _settle(load, saved, goodFor: math.max(0, _lifetime - age));
      return;
    }

    // It has kept the caller waiting once. Don't let it do that again.
    if (load.cacheTimedOut) return;

    final saving = _Signal();
    try {
      // These rules arrived after the call to clear(), so they are to stay.
      final cleared = _cleared;
      if (_clearing > 0 && cleared != null) await _withinLimit(cleared.wait);
      if (isUnwanted()) return;

      _saving = saving;
      if (!await _write(() => _cache.setRules(rules.json), rules)) {
        _reportCacheFailure(load, 'Failed to save the rules', 'not accepted');
      }
    } catch (error) {
      _reportCacheFailure(load, 'Failed to save the rules', _messageOf(error));
    } finally {
      if (identical(_saving, saving)) _saving = null;
      saving.fire();
    }
  }

  /// The saved rules, or null if there are none that can be used.
  ///
  /// A cache that can't be read counts as an empty one. So does one that is
  /// being cleared, or was while it was read. And when there are no rules in
  /// memory, so does one with a late write: its rules can be cleared ones.
  Future<_Rules?> _readCache(_Load load) async {
    final clears = _clears;
    final hadLateWrite = _lateWrites > 0;
    try {
      final saved = await _savedRules();
      final hasLateWrite = hadLateWrite || _lateWrites > 0;
      return clears != _clears ||
              _clearing > 0 ||
              (hasLateWrite && _state.rules == null)
          ? null
          : saved;
    } catch (error) {
      load.cacheTimedOut = error is TimeoutException;
      _reportCacheFailure(
        load,
        'Failed to read the saved rules',
        _messageOf(error),
      );
      return null;
    }
  }

  Future<_Rules?> _savedRules() async {
    final saved = await _withinLimit(_cache.getRules);
    final body = saved == null ? null : decodeRulesBody(saved);
    return body == null
        ? null
        : _Rules(saved!, _readTime(body[askedAtField], _clock.wallTime));
  }

  /// Makes a [call] that leaves [rules] in the cache, or none if that is null.
  ///
  /// A call that takes too long is given up, but it can't be cancelled, and can
  /// still change the cache when newer rules are saved or the rules are cleared.
  Future<T> _write<T>(Future<T> Function() call, _Rules? rules) {
    late final Future<T> write;
    return _withinLimit(
      () => write = call(),
      onTimeout: () => unawaited(_putRight(write, rules)),
    );
  }

  /// Waits for a [write] that was given up, however long it takes. If it left
  /// something else in the cache than what this store has by then, that is
  /// written again. Never throws.
  ///
  /// These writes have no time limit, and each is checked in the same way when
  /// it ends. So whatever overlaps, the last word is what the store has.
  Future<void> _putRight(Future<Object?> write, _Rules? written) async {
    _lateWrites++;
    try {
      await write;
    } catch (_) {
      // It was reported when it was given up.
    }
    while (!identical(written, _state.rules)) {
      final replacedTime = written?.askedAt;
      if (replacedTime != null) _replacedTimes.add(replacedTime);
      written = _state.rules;
      await _writeAgain(written);
    }
    _lateWrites--;
  }

  Future<void> _writeAgain(_Rules? rules) async {
    try {
      if (rules == null) {
        await _cache.clear();
        return;
      }
      _Rules? saved;
      try {
        saved = await _savedRules();
      } catch (_) {
        // Like an empty one.
      }
      // As in _save(), rules that something else asked for later stay.
      if (saved != null && _isNewer(saved, rules)) return;
      if (!identical(rules, _state.rules)) return;
      if (!await _cache.setRules(rules.json)) {
        _logger.warn('Failed to save the rules', {'error': 'not accepted'});
      }
    } catch (error) {
      _logger.warn(
        rules == null
            ? 'Failed to clear the rules'
            : 'Failed to save the rules',
        {'error': _messageOf(error)},
      );
    }
  }

  /// When saved rules say the API was asked, or null when they don't say.
  ///
  /// A time that makes no sense counts as long ago. Two devices or processes can
  /// differ by a little, but a time further ahead means that a clock was set
  /// back, and the rules could seem new for years.
  static int? _readTime(Object? seconds, int now) {
    if (seconds == null) return null;
    if (seconds is! num || !seconds.isFinite) return 0;
    final askedAt = seconds * 1000;
    return askedAt < 0 || askedAt > now + longestWait.inMilliseconds
        ? 0
        : askedAt.round();
  }

  /// Logs trouble with the cache, once for each load.
  void _reportCacheFailure(_Load load, String message, String error) {
    if (load.hasReportedCache) return;
    load.hasReportedCache = true;
    _logger.warn(message, {'error': error});
  }

  /// Removes the rules from memory and from the cache, and ends the wait after a
  /// failed load.
  ///
  /// A load in progress goes on. Rules that it gets from the API from now on are
  /// used and saved. Those it already had are not.
  Future<void> clear() async {
    _clears++;
    _replacedTimes.clear();
    _state = _RulesState(null, goodFor: 0, clock: _clock);

    if (_clearing++ == 0) _cleared = _Signal();
    try {
      // What is being saved would otherwise come after the call to clear().
      final saving = _saving;
      if (saving != null && !_isInside(_load)) {
        try {
          await _withinLimit(saving.wait);
        } on TimeoutException {
          // The cache doesn't answer. Clearing it may still work.
        }
      }
      await _write(_cache.clear, null);
    } on TimeoutException catch (error) {
      throw CacheException('Failed to clear the rules: ${_messageOf(error)}');
    } finally {
      if (--_clearing == 0) {
        _cleared?.fire();
        _cleared = null;
      }
    }
  }

  static Future<T> _withinLimit<T>(
    Future<T> Function() call, {
    void Function()? onTimeout,
  }) =>
      call().timeout(
        cacheTimeout,
        onTimeout: () {
          onTimeout?.call();
          throw TimeoutException(
            'The cache took longer than ${cacheTimeout.inSeconds} seconds',
          );
        },
      );

  static String _messageOf(Object error) => switch (error) {
        ZenmanageException(:final message) => message,
        TimeoutException(:final message?) => message,
        _ => error.toString(),
      };
}

/// Rules, and when the API was asked for them, in milliseconds since the Unix
/// epoch. That is null for saved ones that don't say.
class _Rules {
  const _Rules(this.json, this.askedAt);

  /// The file as it is saved, with the time in it.
  final String json;
  final int? askedAt;

  bool isNewerThan(_Rules? other) {
    if (other == null) return true;
    final asked = askedAt;
    final otherAsked = other.askedAt;
    return asked != null && (otherAsked == null || asked > otherAsked);
  }
}

/// What reads go by. It is replaced as a whole.
class _RulesState {
  _RulesState(this.rules, {required this.goodFor, required RulesClock clock})
      : _sinceElapsed = clock.elapsed,
        _sinceWallTime = clock.wallTime;

  /// Null when there are none.
  final _Rules? rules;

  /// For how many milliseconds reads don't load the rules.
  final int goodFor;

  final int _sinceElapsed;
  final int _sinceWallTime;

  /// The age by the clock that says it is older. See [RulesClock].
  int age(RulesClock clock) => math.max(
        clock.elapsed - _sinceElapsed,
        clock.wallTime - _sinceWallTime,
      );

  /// Whether reads should load the rules, because their time or the wait after a
  /// failed load is over.
  ///
  /// That is so when either clock says it, and when the wall clock was set back.
  /// Both times are taken anew with each load, so that costs one load at most.
  bool isDue(RulesClock clock) =>
      age(clock) >= goodFor ||
      clock.wallTime < _sinceWallTime - RuleStore.longestWait.inMilliseconds;
}

/// What a caller gets: the rules, or why there are none.
class _Result {
  const _Result(this.rules, [this.error, this.stackTrace]);

  final _Rules? rules;
  final Object? error;
  final StackTrace? stackTrace;
}

/// One load of the rules.
class _Load {
  _Load(this.zone, this.checkZoneAt);

  /// The zone of the caller that started it.
  final Zone zone;

  /// When to check if that zone still runs, by [RulesClock.elapsed].
  int checkZoneAt;

  /// Fired when the load has replaced the state. Only the caller that started it
  /// waits until the rules are saved.
  final _Signal settled = _Signal();
  final _Signal ended = _Signal();

  _Rules? rules;
  Object? error;
  StackTrace? stackTrace;
  bool cacheTimedOut = false;
  bool hasReportedCache = false;
}

/// Something that callers in any zone can wait for.
///
/// Each of them gets a future that belongs to its own zone. One that they shared
/// would only complete while the zone it was made in runs, even for a caller
/// that comes after it was completed. If it failed, it would never complete for
/// a caller with another error handler. So there are no errors here either.
class _Signal {
  final List<Completer<void>> _waiting = [];

  bool get isFired => _isFired;
  bool _isFired = false;

  Future<void> wait() {
    if (_isFired) return Future<void>.value();
    final completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  void fire() {
    _isFired = true;
    for (final completer in _waiting) {
      completer.complete();
    }
    _waiting.clear();
  }
}
