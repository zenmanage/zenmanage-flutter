// What the SDK does when its rules can't be loaded: what a read serves, who
// is still told why, and what happens once the API is back. Everything goes
// through the public API and real HTTP to a server on the loopback address.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/zenmanage.dart';

import 'support/rules_fixtures.dart';

/// Keeps the warnings and errors the SDK logs.
class _RecordingLogger implements ZenmanageLogger {
  final List<(String, Map<String, Object?>?)> entries = [];

  /// The entries about a load as a whole. Each attempt logs "Failed to fetch
  /// rules" as well.
  List<Map<String, Object?>?> get failedLoads => [
        for (final (message, metadata) in entries)
          if (message.startsWith('Failed to load rules')) metadata,
      ];

  @override
  void debug(String message, [Map<String, Object?>? metadata]) {}

  @override
  void info(String message, [Map<String, Object?>? metadata]) {}

  @override
  void warn(String message, [Map<String, Object?>? metadata]) =>
      entries.add((message, metadata));

  @override
  void error(String message, [Map<String, Object?>? metadata]) =>
      entries.add((message, metadata));
}

/// A logger that fails, like one whose crash reporter isn't set up yet.
class _BrokenLogger extends NullLogger {
  const _BrokenLogger();

  @override
  void debug(String message, [Map<String, Object?>? metadata]) =>
      throw StateError('the logger is not ready');

  @override
  void info(String message, [Map<String, Object?>? metadata]) =>
      throw StateError('the logger is not ready');

  @override
  void warn(String message, [Map<String, Object?>? metadata]) =>
      throw StateError('the logger is not ready');
}

/// A cache whose storage is broken.
class _BrokenCache implements Cache {
  _BrokenCache(this._error);

  final Object _error;

  @override
  Future<bool> setRules(String rules) async => throw _error;

  @override
  Future<String?> getRules() async => throw _error;

  @override
  Future<void> clear() async => throw _error;

  @override
  String get backendName => 'broken';
}

/// Stands in for the API, the CDN and the usage endpoint.
class _Server {
  _Server._(this._http) {
    _http.listen(_handle);
  }

  static Future<_Server> start() async =>
      _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _http;

  /// Set to make the rules request fail; null answers with [rules].
  _Failure? failure;

  Map<String, Object?> rules = {
    'flags': {
      'new-dashboard': {'value': true, 'type': 'boolean'},
      'theme': {'value': 'dark', 'type': 'string'},
    },
  };

  int rulesRequests = 0;
  final List<HttpRequest> usageReports = [];

  String get endpoint => 'http://${_http.address.address}:${_http.port}';

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;

    if (request.uri.path == '/v1/flag-json') {
      rulesRequests++;
      if (failure == _Failure.timeout) return;
      if (failure == _Failure.dropped) {
        (await response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      if (failure?.status case final status?) {
        response.statusCode = status;
        response.write('no rules today');
      } else {
        response.write(jsonEncode({
          'data': {'cdn': endpoint, 'path': '/rules.json'},
        }));
      }
    } else if (request.uri.path == '/rules.json') {
      response.write(
        failure == _Failure.notRules ? '<html>oops</html>' : jsonEncode(rules),
      );
    } else {
      usageReports.add(request);
    }

    await response.close();
  }

  Future<void> stop() => _http.close(force: true);
}

/// The ways a load fails. [attempts] is how often the SDK asks before it gives
/// up, and [status] is the HTTP status the API answers with.
enum _Failure {
  refused('a refused connection', attempts: 3),
  dropped('a dropped connection', attempts: 3),
  timeout('a timeout', attempts: 3),
  serverError('a 500', attempts: 3, status: 500),
  unauthorized('a 401', attempts: 1, status: 401),
  forbidden('a 403', attempts: 1, status: 403),
  notFound('a 404', attempts: 1, status: 404),
  notRules('a body that is not a rules file', attempts: 3);

  const _Failure(this.label, {required this.attempts, this.status});

  final String label;
  final int attempts;
  final int? status;

  /// The status on the exception. The CDN answered 200 for [notRules].
  int? get reportedStatus => this == notRules ? 200 : status;
}

/// Matches the "not found" error for [key].
Matcher _notFound(String key) => throwsA(
      isA<FlagNotFoundException>().having(
        (e) => e.message,
        'message',
        'Flag "$key" not found',
      ),
    );

void main() {
  late _Server server;
  late _RecordingLogger logger;

  setUp(() async {
    server = await _Server.start();
    logger = _RecordingLogger();
  });

  tearDown(() => server.stop());

  Zenmanage build({
    Cache? cache,
    int cacheTtl = 3600,
    bool usageReporting = false,
  }) =>
      Zenmanage(
        ConfigBuilder.create()
            .withEnvironmentToken('mob_test')
            .withApiEndpoint(
              // Nothing listens on port 1.
              server.failure == _Failure.refused
                  ? 'http://127.0.0.1:1'
                  : server.endpoint,
            )
            .withRequestTimeout(
              server.failure == _Failure.timeout
                  ? const Duration(milliseconds: 100)
                  : const Duration(seconds: 10),
            )
            .withCache(cache ?? NullCache())
            .withCacheTtl(cacheTtl)
            .withUsageReporting(usageReporting)
            .withLogger(logger)
            .build(),
      );

  for (final failure in _Failure.values) {
    group('the first load fails with ${failure.label}:', () {
      setUp(() => server.failure = failure);

      Matcher transportError() => throwsA(
            isA<ApiException>().having(
              (e) => e.statusCode,
              'statusCode',
              failure.reportedStatus,
            ),
          );

      // Every build() is a new client, so each read of one is a first load.

      test('all() returns an empty list', () async {
        expect(await build().flags().all(), isEmpty);
      });

      test('single() without a default throws FlagNotFoundException', () async {
        await expectLater(
          build().flags().single('new-dashboard'),
          _notFound('new-dashboard'),
        );
      });

      test('single() with a default returns it, falsy ones included', () async {
        const defaults = <(Object, String)>[
          (true, 'boolean'),
          (false, 'boolean'),
          (0, 'number'),
          (7, 'number'),
          ('', 'string'),
          ('fallback', 'string'),
          (<String, Object>{}, 'json'),
        ];

        final served = await Future.wait([
          for (final (value, _) in defaults)
            build().flags().single('new-dashboard', defaultValue: value),
        ]);

        expect(
          [for (final flag in served) (flag.value, flag.type)],
          defaults,
        );
      });

      test('singleOrDefault() returns the default flag', () async {
        final fallback = Flag(key: 'theme', value: 'light', type: 'string');

        expect(
          await build().flags().singleOrDefault('theme', fallback),
          same(fallback),
        );
      });

      test('managers with a context behave the same', () async {
        final user = Context.user(id: 'user-1');
        final org = Context.organization(id: 'org-1');
        FlagManager scoped() => build().flags().withContext(user);

        await Future.wait([
          expectLater(scoped().all(), completion(isEmpty)),
          expectLater(scoped().fork().all(), completion(isEmpty)),
          expectLater(
            build().flags().withContexts([user, org]).all(),
            completion(isEmpty),
          ),
          expectLater(scoped().single('theme'), _notFound('theme')),
          expectLater(scoped().fork().single('theme'), _notFound('theme')),
          expectLater(
            scoped().single('theme', defaultValue: 'light'),
            completion(
              isA<Flag>().having((flag) => flag.value, 'value', 'light'),
            ),
          ),
        ]);
      });

      test('initialize() and prefetch() still throw the transport error',
          () async {
        await Future.wait([
          expectLater(build().initialize(), transportError()),
          expectLater(build().flags().prefetch(), transportError()),
        ]);
      });

      final loads = <String, Future<Object?> Function(Zenmanage)>{
        'all()': (sdk) => sdk.flags().all(),
        'single()': (sdk) => sdk.flags().single('theme'),
        'single() with a default': (sdk) =>
            sdk.flags().single('theme', defaultValue: 'light'),
        'initialize()': (sdk) => sdk.initialize(),
      };

      for (final MapEntry(key: name, value: load) in loads.entries) {
        test('$name logs the failed load once', () async {
          try {
            await load(build());
          } on ZenmanageException {
            // Only the log matters here.
          }

          expect(logger.failedLoads, hasLength(1));
          expect(logger.failedLoads.single?['error'], isNotEmpty);
          expect(
            logger.failedLoads.single?['statusCode'],
            failure.reportedStatus,
          );
          // The rest is one entry for each attempt.
          expect(logger.entries, hasLength(failure.attempts + 1));
        });
      }

      // A client can't be moved off the port that refuses it.
      if (failure == _Failure.refused) return;

      test('live values are served once the API is back', () async {
        final clock = useTestClock();
        final sdk = build();
        expect(await sdk.flags().all(), isEmpty);
        await expectLater(sdk.flags().single('theme'), _notFound('theme'));

        server.failure = null;
        clock.advance(const Duration(seconds: 31));

        expect(
          [for (final flag in await sdk.flags().all()) flag.key],
          ['new-dashboard', 'theme'],
        );
        expect((await sdk.flags().single('theme')).value, 'dark');
        expect(
          (await sdk.flags().single('new-dashboard', defaultValue: false))
              .value,
          isTrue,
        );
        await expectLater(sdk.initialize(), completes);
      });
    });
  }

  group('rules from an earlier load are still served when a reload fails:', () {
    test('the ones in memory', () async {
      final sdk = build(cacheTtl: 0);
      await sdk.initialize();
      final before = server.rulesRequests;
      server.failure = _Failure.unauthorized;

      expect(
        [for (final flag in await sdk.flags().all()) flag.key],
        ['new-dashboard', 'theme'],
      );
      expect((await sdk.flags().single('theme')).value, 'dark');
      await expectLater(sdk.initialize(), completes);
      expect(server.rulesRequests, before + 1, reason: 'then they wait');
      expect(logger.failedLoads, hasLength(1));
    });

    test('the saved ones', () async {
      final cache = InMemoryCache();
      await cache.setRules(jsonEncode(server.rules));
      server.failure = _Failure.unauthorized;
      final sdk = build(cache: cache);

      expect(
        [for (final flag in await sdk.flags().all()) flag.key],
        ['new-dashboard', 'theme'],
      );
      expect((await sdk.flags().single('theme')).value, 'dark');
      await expectLater(sdk.initialize(), completes);
      expect(logger.failedLoads, hasLength(1));
    });

    test('a flag they do not have is still not found', () async {
      final sdk = build(cacheTtl: 0);
      await sdk.initialize();
      server.failure = _Failure.unauthorized;

      await expectLater(sdk.flags().single('missing'), _notFound('missing'));
    });
  });

  group('rules that load:', () {
    test('a flag they do not have is not found', () async {
      final sdk = build();

      await expectLater(sdk.flags().single('missing'), _notFound('missing'));
      expect(logger.entries, isEmpty);
    });

    test('a file with no flags gives an empty list and logs nothing', () async {
      server.rules = {'flags': <Object?>[]};

      expect(await build().flags().all(), isEmpty);
      expect(logger.entries, isEmpty);
    });
  });

  test('a key the SDK refuses is reported by initialize() only', () async {
    // ConfigBuilder refuses it earlier. A Config made by hand doesn't.
    final sdk = Zenmanage(Config(
      environmentToken: 'srv_not_for_apps',
      cache: NullCache(),
      apiEndpoint: server.endpoint,
      logger: logger,
    ));

    expect(await sdk.flags().all(), isEmpty);
    await expectLater(sdk.flags().single('theme'), _notFound('theme'));
    expect(logger.failedLoads, hasLength(1));
    await expectLater(
      sdk.initialize(),
      throwsA(isA<ConfigurationException>()),
    );
    expect(server.rulesRequests, 0);
  });

  test('a logger that throws does not cost rules that load', () async {
    final sdk = Zenmanage(Config(
      environmentToken: 'mob_test',
      cache: NullCache(),
      apiEndpoint: server.endpoint,
      logger: const _BrokenLogger(),
    ));

    expect((await sdk.flags().single('theme')).value, 'dark');
    expect(server.rulesRequests, 1);
  });

  test('a logger that throws does not make a flag read throw', () async {
    server.failure = _Failure.unauthorized;
    final sdk = Zenmanage(Config(
      environmentToken: 'mob_test',
      cache: NullCache(),
      apiEndpoint: server.endpoint,
      logger: const _BrokenLogger(),
    ));

    expect(await sdk.flags().all(), isEmpty);
    await expectLater(sdk.flags().single('theme'), _notFound('theme'));
    expect(
      (await sdk.flags().single('theme', defaultValue: 'light')).value,
      'light',
    );
    // The call that is there to report failures says why the load failed.
    await expectLater(sdk.initialize(), throwsA(isA<ApiException>()));
  });

  // The saved rules are only read when a load fails, so an unreadable cache
  // must not hide that failure, or the rules there are.
  for (final (name, error) in [
    ('a CacheException', CacheException('storage is broken')),
    ('any other error', StateError('storage is broken')),
  ]) {
    group('a cache that throws $name:', () {
      late Cache cache;

      setUp(() => cache = _BrokenCache(error));

      test('a failed first load reads as no rules', () async {
        server.failure = _Failure.unauthorized;
        final sdk = build(cache: cache);

        expect(await sdk.flags().all(), isEmpty);
        await expectLater(sdk.flags().single('theme'), _notFound('theme'));
        expect(
          (await sdk.flags().single('theme', defaultValue: 'light')).value,
          'light',
        );
        expect(logger.failedLoads, hasLength(1));
      });

      test('initialize() throws the transport error, not the cache error',
          () async {
        server.failure = _Failure.unauthorized;

        await expectLater(
          build(cache: cache).initialize(),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
          ),
        );
      });

      test('rules in memory are still served when a reload fails', () async {
        final sdk = build(cache: cache, cacheTtl: 0);
        await sdk.initialize();
        server.failure = _Failure.unauthorized;

        expect(await sdk.flags().all(), hasLength(2));
        expect((await sdk.flags().single('theme')).value, 'dark');
      });
    });
  }

  group('usage reports after a failed load:', () {
    setUp(() => server.failure = _Failure.unauthorized);

    /// Checks which defaults [read] reports.
    Future<void> expectReported(
      List<String> defaults,
      Future<Object?> Function(FlagManager) read,
    ) async {
      const last = '{"last":true}';
      final sdk = build(usageReporting: true);
      try {
        await read(sdk.flags());
      } on ZenmanageException {
        // Only the reports matter here.
      }
      // Reports are sent in the background. This read always sends one, after
      // those of the read above, so wait for it instead of for some time.
      await sdk.flags().single('last', defaultValue: true);

      List<String?> reported() => [
            for (final request in server.usageReports)
              request.headers.value('X-ZEN-DEFAULT-VALUE'),
          ];
      final waited = Stopwatch()..start();
      while (waited.elapsed < const Duration(seconds: 10) &&
          !(reported().contains(last) && reported().length > defaults.length)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(reported(), unorderedEquals([...defaults, last]));
    }

    test('single() with a default reports the default', () async {
      await expectReported(
        ['{"theme":""}'],
        (flags) => flags.single('theme', defaultValue: ''),
      );
    });

    test('single() without a default reports nothing', () async {
      await expectReported([], (flags) => flags.single('theme'));
    });

    test('singleOrDefault() reports nothing', () async {
      final fallback = Flag(key: 'theme', value: 'light', type: 'string');

      await expectReported(
        [],
        (flags) => flags.singleOrDefault('theme', fallback),
      );
    });

    test('all() reports nothing', () async {
      await expectReported([], (flags) => flags.all());
    });
  });
}
