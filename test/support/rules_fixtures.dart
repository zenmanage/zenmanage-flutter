/// What the tests of the rules loads share: a clock, an API, a cache and a
/// logger that do what the test says.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/src/api_client.dart';
import 'package:zenmanage/src/flag/rules_clock.dart';
import 'package:zenmanage/src/rule_engine.dart';
import 'package:zenmanage/zenmanage.dart';

/// A clock that stands still until the test moves it.
class TestClock implements RulesClock {
  @override
  int elapsed = 5000;

  @override
  int wallTime = DateTime.utc(2027).millisecondsSinceEpoch;

  /// Unix seconds, as they are saved.
  double get unixSeconds => wallTime / 1000;

  void advance(Duration time) {
    elapsed += time.inMilliseconds;
    wallTime += time.inMilliseconds;
  }
}

/// Gives every client that the test creates a clock of the test's own.
TestClock useTestClock() {
  final clock = TestClock();
  final original = rulesClock;
  rulesClock = clock;
  addTearDown(() => rulesClock = original);
  return clock;
}

/// A rules file with one flag, `version`.
String rulesFile(Object version) => jsonEncode({
      'flags': {
        'version': {'value': '$version', 'type': 'string'},
      },
    });

/// A rules file as the SDK saves it.
String savedFile(Object version, {Object? askedAt}) => jsonEncode({
      ...jsonDecode(rulesFile(version)) as Map<String, dynamic>,
      if (askedAt != null) 'zenmanage_asked_at': askedAt,
    });

/// Which rules a read is served from, or `default` when there are none.
Future<String> versionOf(FlagManager flags) async =>
    (await flags.single('version', defaultValue: 'default')).asString();

/// An API that answers as the test says. One call to [fetchRules] is one load.
class FakeApi extends ApiClient {
  FakeApi([String version = 'v1'])
      : super(environmentToken: 'mob_test', enableUsageReporting: false) {
    succeed(version);
  }

  late Future<String> Function() _answer;

  int loads = 0;
  int running = 0;
  int mostAtOnce = 0;

  void answer(Future<String> Function() answer) => _answer = answer;

  void succeed(String version) => answer(() async => rulesFile(version));

  void fail([Object? error]) => answer(
        () async =>
            throw error ?? ApiException('The API is down', statusCode: 503),
      );

  /// Makes the loads from now on wait for the test.
  Completer<String> hold() {
    final completer = Completer<String>();
    answer(() => completer.future);
    return completer;
  }

  @override
  Future<Map<String, dynamic>> fetchRules({List<Context>? contexts}) async {
    loads++;
    running++;
    if (running > mostAtOnce) mostAtOnce = running;
    try {
      return {'rules': await _answer()};
    } finally {
      running--;
    }
  }
}

/// A cache whose calls the test can replace.
class TestCache implements Cache {
  String? saved;

  Future<String?> Function()? onGet;
  Future<bool> Function(String rules)? onSet;
  Future<void> Function()? onClear;

  @override
  Future<String?> getRules() => onGet != null ? onGet!() : _get();

  @override
  Future<bool> setRules(String rules) =>
      onSet != null ? onSet!(rules) : store(rules);

  @override
  Future<void> clear() => onClear != null ? onClear!() : _clear();

  @override
  String get backendName => 'test';

  Future<String?> _get() async => saved;

  Future<bool> store(String rules) async {
    saved = rules;
    return true;
  }

  Future<void> _clear() async => saved = null;

  /// The version of the saved rules, and when the API was asked for them.
  (String, Object?) get content {
    final json = jsonDecode(saved!) as Map<String, dynamic>;
    final flags = json['flags'] as Map<String, dynamic>;
    final flag = flags['version'] as Map<String, dynamic>;
    return (flag['value'] as String, json['zenmanage_asked_at']);
  }
}

/// Keeps the warnings and errors.
class TestLogger extends NullLogger {
  final List<String> warnings = [];
  final List<Map<String, Object?>?> metadata = [];

  /// Called for each message of any level.
  void Function(String message)? onMessage;

  void _keep(String message, Map<String, Object?>? data) {
    warnings.add(message);
    metadata.add(data);
    onMessage?.call(message);
  }

  @override
  void info(String message, [Map<String, Object?>? metadata]) =>
      onMessage?.call(message);

  @override
  void debug(String message, [Map<String, Object?>? metadata]) =>
      onMessage?.call(message);

  @override
  void warn(String message, [Map<String, Object?>? metadata]) =>
      _keep(message, metadata);

  @override
  void error(String message, [Map<String, Object?>? metadata]) =>
      _keep(message, metadata);
}

const failedWithDefaults = 'Failed to load rules, falling back to defaults';
const failedWithOldRules = 'Failed to load rules, keeping the old rules';

FlagManager managerOf(
  ApiClient api, {
  Cache? cache,
  int ttl = 3600,
  ZenmanageLogger? logger,
}) =>
    FlagManager(
      apiClient: api,
      cache: cache ?? NullCache(),
      ruleEngine: RuleEngine(),
      cacheTtl: ttl,
      logger: logger,
    );
