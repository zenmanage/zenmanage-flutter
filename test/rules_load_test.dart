// How a manager and its forks load the rules: one load at a time, and a wait
// after a failed one. Time only passes when a test says so.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/zenmanage.dart';

import 'support/rules_fixtures.dart';

void main() {
  late TestClock clock;
  late FakeApi api;
  late TestLogger logger;

  setUp(() {
    clock = useTestClock();
    api = FakeApi();
    logger = TestLogger();
  });

  /// Twelve reads that start together, on a manager and forks of it.
  Future<List<String>> readTwelve(FlagManager manager) {
    final forks = [
      manager,
      manager.fork(),
      manager.fork().fork(),
      manager.fork().withContext(Context.user(id: 'u1')),
    ];
    return Future.wait([...forks, ...forks, ...forks].map(versionOf));
  }

  group('one load at a time:', () {
    test('reads at once share the first load, and later ones its rules',
        () async {
      final manager = managerOf(api);
      final early = manager.fork();

      expect(await readTwelve(manager), List.filled(12, 'v1'));
      expect(await versionOf(early), 'v1');
      expect(await versionOf(manager.fork()), 'v1');
      expect(api.loads, 1);
    });

    test('a load by a fork made before it serves the manager', () async {
      final manager = managerOf(api);

      expect(await versionOf(manager.fork()), 'v1');
      api.succeed('v2');
      expect(await versionOf(manager), 'v1');
      expect(api.loads, 1);
    });

    test('reads, all() and initialize() share a failed first load', () async {
      api.fail();
      final manager = managerOf(api, logger: logger);

      final reads = readTwelve(manager);
      final all = manager.fork().all();
      final prefetches = [
        for (final flags in [manager, manager.fork()])
          expectLater(flags.prefetch(), throwsA(isA<ApiException>())),
      ];

      expect(await reads, List.filled(12, 'default'));
      expect(await all, isEmpty);
      await Future.wait(prefetches);
      expect(api.loads, 1);
      expect(logger.warnings, [failedWithDefaults]);
    });

    test('during a reload the others get the old rules at once', () async {
      final manager = managerOf(api, ttl: 60);
      await manager.prefetch();
      clock.advance(const Duration(seconds: 61));
      final reload = api.hold();

      final starter = versionOf(manager);
      expect(await readTwelve(manager.fork()), List.filled(12, 'v1'));
      await manager.fork().prefetch();
      expect(api.loads, 2);

      reload.complete(rulesFile('v2'));
      expect(await starter, 'v2');
      expect(await readTwelve(manager), List.filled(12, 'v2'));
      expect(api.loads, 2);
    });

    test('those who wait for the first load do not wait for the save',
        () async {
      final cache = TestCache();
      final save = Completer<bool>();
      cache.onSet = (_) => save.future;
      final manager = managerOf(api, cache: cache);

      var starterIsDone = false;
      final starter =
          versionOf(manager).whenComplete(() => starterIsDone = true);
      expect(await versionOf(manager.fork()), 'v1');
      await pumpEventQueue();
      expect(starterIsDone, isFalse, reason: 'it waits until they are saved');

      save.complete(true);
      expect(await starter, 'v1');
    });

    test('a TTL of 0 or less loads on every read, still one at a time',
        () async {
      for (final ttl in [0, -5]) {
        final api = FakeApi();
        final manager = managerOf(api, ttl: ttl);

        for (var i = 1; i <= 3; i++) {
          api.succeed('v$i');
          expect(await versionOf(manager.fork()), 'v$i');
          expect(api.loads, i);
        }
        await readTwelve(manager);
        expect(api.mostAtOnce, 1);
      }
    });

    test('a very long TTL does not overflow', () async {
      final manager = managerOf(api, ttl: 0x7FFFFFFFFFFFF);
      await manager.prefetch();
      clock.advance(const Duration(days: 10000));

      await versionOf(manager);

      expect(api.loads, 1);
    });
  });

  group('the wait after a failed load:', () {
    for (final (ttl, before, after) in [
      (3600, 29, 31),
      (10, 9, 11),
      (0, 29, 31),
      (-1, 29, 31),
    ]) {
      for (final hasRules in [false, true]) {
        test(
            'TTL $ttl, ${hasRules ? 'a reload' : 'the first load'}: none at '
            '$before s and one at $after s', () async {
          final manager = managerOf(api, ttl: ttl);
          final early = manager.fork();
          if (hasRules) {
            await versionOf(manager);
            clock.advance(Duration(seconds: ttl > 0 ? ttl + 1 : 0));
          }
          final served = hasRules ? 'v1' : 'default';
          api.fail();
          expect(await versionOf(early), served);
          final failed = api.loads;
          api.succeed('v2');

          expect(await readTwelve(manager), List.filled(12, served));
          clock.advance(Duration(seconds: before));
          expect(await readTwelve(manager), List.filled(12, served));
          expect(await early.all(), hasLength(hasRules ? 1 : 0));
          expect(api.loads, failed);

          clock.advance(Duration(seconds: after - before));
          expect(await versionOf(early), 'v2');
          expect(api.loads, failed + 1);
        });
      }
    }

    test('starts again after each failure', () async {
      api.fail();
      final manager = managerOf(api);
      for (var i = 1; i <= 3; i++) {
        await versionOf(manager);
        clock.advance(const Duration(seconds: 29));
        await versionOf(manager);
        expect(api.loads, i);
        clock.advance(const Duration(seconds: 2));
      }
    });
  });

  group('initialize() and prefetch():', () {
    test('try again during the wait when there are no rules', () async {
      api.fail();
      final manager = managerOf(api, logger: logger);
      await versionOf(manager);

      await expectLater(manager.prefetch(), throwsA(isA<ApiException>()));
      expect(api.loads, 2);

      // The wait started again.
      clock.advance(const Duration(seconds: 29));
      await versionOf(manager);
      expect(api.loads, 2);

      api.succeed('v1');
      await manager.fork().prefetch();
      expect(api.loads, 3);
      expect(await versionOf(manager), 'v1');
      expect(logger.warnings, [failedWithDefaults, failedWithDefaults]);
    });

    test('make no request during the wait when there are rules', () async {
      final manager = managerOf(api, ttl: 60);
      await manager.prefetch();
      clock.advance(const Duration(seconds: 61));
      api.fail();

      await manager.prefetch();
      await manager.prefetch();
      expect(api.loads, 2);
    });

    test('throw the error of the load, with its stack trace', () async {
      final error = ApiException('no', statusCode: 401);
      api.fail(error);
      final manager = managerOf(api);

      final traces = <String>[];
      Future<void> prefetch() async {
        try {
          await manager.prefetch();
          fail('it did not throw');
        } on ApiException catch (caught, stackTrace) {
          expect(caught, same(error));
          traces.add('$stackTrace');
        }
      }

      await Future.wait([prefetch(), prefetch()]);
      expect(traces, everyElement(contains('FakeApi')));
      expect(api.loads, 1);
    });
  });

  group('the warning:', () {
    for (final hasRules in [false, true]) {
      test('one for a failed load ${hasRules ? 'with' : 'without'} old rules',
          () async {
        final manager = managerOf(api, ttl: 60, logger: logger);
        if (hasRules) {
          await manager.prefetch();
          clock.advance(const Duration(seconds: 61));
        }
        api.fail();
        final expected = hasRules ? failedWithOldRules : failedWithDefaults;

        for (var i = 0; i < 3; i++) {
          await versionOf(manager.fork());
        }
        expect(logger.warnings, [expected]);
        expect(
          logger.metadata.single,
          {'error': 'The API is down', 'statusCode': 503},
        );

        clock.advance(const Duration(seconds: 31));
        await readTwelve(manager);
        expect(logger.warnings, [expected, expected]);
      });
    }
  });

  group('clocks:', () {
    late FlagManager manager;

    setUp(() async {
      manager = managerOf(api, ttl: 3600);
      await manager.prefetch();
      api.succeed('v2');
    });

    test('the rules are due when only the wall clock says so', () async {
      // The phone slept, and the other clock stood still.
      clock.wallTime += 3601 * 1000;
      expect(await versionOf(manager), 'v2');
    });

    test('the rules are due when only the other clock says so', () async {
      // The wall clock was set back by a little less than the time that passed.
      clock.elapsed += 3601 * 1000;
      expect(await versionOf(manager), 'v2');
    });

    test('a wall clock that was set back costs one load', () async {
      clock.wallTime -= const Duration(days: 365).inMilliseconds;
      expect(await versionOf(manager), 'v2');
      await versionOf(manager);
      expect(api.loads, 2);
    });

    test('a small correction of the wall clock costs none', () async {
      clock.wallTime -= 5000;
      expect(await versionOf(manager), 'v1');
    });
  });

  group('zones:', () {
    /// A zone in which nothing runs any more, like the fake-async one of a
    /// widget test that is over.
    Zone deadZone() => Zone.current.fork(
          specification: ZoneSpecification(
            scheduleMicrotask: (_, __, ___, ____) {},
            createTimer: (_, __, ___, ____, _____) => _NoTimer(),
          ),
        );

    testWidgets('a first load whose zone is over is given up', (tester) async {
      final manager = managerOf(api);
      deadZone().run(() => unawaited(versionOf(manager)));
      expect(api.loads, 1);

      String? served;
      final others = [
        versionOf(manager).then((value) => served = value),
        versionOf(manager.fork()),
      ];
      await tester.pump(const Duration(milliseconds: 900));
      expect(served, isNull);
      await tester.pump(const Duration(milliseconds: 200));

      expect(served, 'v1');
      expect(await Future.wait(others), ['v1', 'v1']);
      expect(api.loads, 2);
    });

    testWidgets('a first load whose zone ends while others wait is given up',
        (tester) async {
      var isOver = false;
      final zone = Zone.current.fork(
        specification: ZoneSpecification(
          scheduleMicrotask: (_, parent, zone, run) =>
              isOver ? null : parent.scheduleMicrotask(zone, run),
          createTimer: (_, parent, zone, duration, run) =>
              isOver ? _NoTimer() : parent.createTimer(zone, duration, run),
        ),
      );
      api.hold();
      final manager = managerOf(api);
      zone.run(() => unawaited(versionOf(manager)));

      final read = versionOf(manager);
      await tester.pump(const Duration(seconds: 5));
      expect(api.loads, 1);
      isOver = true;
      api.succeed('v1');
      await tester.pump(const Duration(seconds: 3));

      expect(await read, 'v1');
      expect(api.loads, 2);
    });

    testWidgets('a reload whose zone is over does not stop later ones',
        (tester) async {
      final manager = managerOf(api, ttl: 60);
      await versionOf(manager);
      clock.advance(const Duration(seconds: 61));
      deadZone().run(() => unawaited(versionOf(manager)));
      api.succeed('v2');

      expect(await versionOf(manager), 'v1');
      await tester.pump(const Duration(seconds: 2));
      expect(await versionOf(manager), 'v1');
      expect(api.loads, 2);

      // Longer than any load can take.
      clock.advance(const Duration(minutes: 5));
      expect(await versionOf(manager), 'v1');
      await tester.pump(const Duration(seconds: 2));
      expect(await versionOf(manager), 'v2');
      expect(api.loads, 3);
    });

    testWidgets('a slow load in another zone is not given up', (tester) async {
      final load = api.hold();
      final manager = managerOf(api);
      runZoned(() => unawaited(versionOf(manager)), zoneValues: {#other: 1});

      final read = versionOf(manager);
      await tester.pump(const Duration(seconds: 20));
      load.complete(rulesFile('v1'));

      expect(await read, 'v1');
      expect(api.loads, 1);
    });

    test('a failed load reaches callers in other error zones', () async {
      final uncaught = <Object>[];
      final gate = Completer<void>();
      api.answer(() async {
        await gate.future;
        throw ApiException('down');
      });
      final manager = managerOf(api);

      Future<Object?> inZone(Future<Object?> Function() call) {
        final result = Completer<Object?>();
        runZonedGuarded(
          () => call().then<void>(
            result.complete,
            onError: (Object error) => result.complete(error),
          ),
          (error, _) => uncaught.add(error),
        );
        return result.future;
      }

      final results = Future.wait([
        inZone(() => manager.single('version')),
        inZone(() => manager.single('version')),
        inZone(() async {
          await manager.prefetch();
          return null;
        }),
        inZone(() => versionOf(manager)),
      ]);
      gate.complete();

      expect(await results, [
        isA<FlagNotFoundException>(),
        isA<FlagNotFoundException>(),
        isA<ApiException>(),
        'default',
      ]);
      expect(uncaught, isEmpty);
      expect(api.loads, 1);
    });

    test('a failed load that nobody waits for is not an unhandled error',
        () async {
      final uncaught = <Object>[];
      api.fail(StateError('boom'));
      final manager = managerOf(api);

      runZonedGuarded(
        () => manager.all().ignore(),
        (error, _) => uncaught.add(error),
      );
      await pumpEventQueue();

      expect(api.loads, 1);
      expect(uncaught, isEmpty);
    });
  });

  group('whatever is thrown:', () {
    for (final error in <Object>[
      StateError('state'),
      TypeError(),
      'a string',
      const FormatException('format'),
    ]) {
      test('${error.runtimeType} from a load releases everyone', () async {
        api.fail(error);
        final manager = managerOf(api, logger: logger);

        final prefetch = expectLater(manager.prefetch(), throwsA(same(error)));
        expect(await readTwelve(manager), List.filled(12, 'default'));
        await prefetch;
        expect(logger.warnings, [failedWithDefaults]);

        clock.advance(const Duration(seconds: 31));
        api.succeed('v1');
        expect(await versionOf(manager), 'v1');
      });
    }

    test('a logger that throws costs no rules and leaves no load behind',
        () async {
      logger.onMessage = (_) => throw StateError('the logger is broken');
      final manager = managerOf(api, ttl: 60, logger: logger);

      expect(await versionOf(manager), 'v1');
      clock.advance(const Duration(seconds: 61));
      api.fail();
      expect(await versionOf(manager), 'v1');
      clock.advance(const Duration(seconds: 31));
      api.succeed('v2');
      expect(await versionOf(manager), 'v2');
    });
  });

  group('a cache that', () {
    late TestCache cache;

    setUp(() => cache = TestCache());

    for (final (name, set) in <(String, Future<bool> Function(String))>[
      ('throws', (_) => throw UnimplementedError('sync')),
      ('fails', (_) => Future.error(StateError('no binding'))),
      ('returns false', (_) async => false),
    ]) {
      test('$name when it saves does not undo the load', () async {
        await cache.store(savedFile('old'));
        cache.onSet = set;
        final manager = managerOf(api, cache: cache, logger: logger);

        expect(await versionOf(manager), 'v1');
        expect(await versionOf(manager), 'v1');
        expect(api.loads, 1);
        expect(logger.warnings, ['Failed to save the rules']);
        expect(logger.metadata.single?['error'], isNotEmpty);
      });
    }

    test('fails altogether logs one warning for each load', () async {
      cache
        ..onGet = (() => throw StateError('get'))
        ..onSet = ((_) => throw StateError('set'));
      final manager = managerOf(api, cache: cache, logger: logger);

      expect(await versionOf(manager), 'v1');
      expect(logger.warnings, ['Failed to read the saved rules']);
    });

    test('fails to be read, with a logger that throws, still gets the rules',
        () async {
      cache.onGet = () => throw StateError('get');
      logger.onMessage = (_) => throw StateError('the logger is broken');
      final manager = managerOf(api, cache: cache, logger: logger);

      expect(await versionOf(manager), 'v1');
      expect(cache.content.$1, 'v1');
    });

    testWidgets('never answers a save holds up neither reads nor loads',
        (tester) async {
      cache.onSet = (_) => Completer<bool>().future;
      final manager = managerOf(api, cache: cache, ttl: 60, logger: logger);

      String? starter;
      unawaited(versionOf(manager).then((value) => starter = value));
      expect(await versionOf(manager), 'v1');
      await tester.pump(const Duration(seconds: 9));
      expect(starter, isNull);
      await tester.pump(const Duration(seconds: 2));
      expect(starter, 'v1');
      expect(logger.warnings, ['Failed to save the rules']);

      clock.advance(const Duration(seconds: 61));
      api.succeed('v2');
      cache.onSet = null;
      expect(await versionOf(manager), 'v2');
      expect(cache.content.$1, 'v2');
    });

    testWidgets('never answers a read does not hold up a failed load',
        (tester) async {
      cache.onGet = () => Completer<String?>().future;
      api.fail();
      final manager = managerOf(api, cache: cache, logger: logger);

      final reads = readTwelve(manager);
      await tester.pump(const Duration(seconds: 11));

      expect(await reads, List.filled(12, 'default'));
      expect(logger.warnings, [
        'Failed to read the saved rules',
        failedWithDefaults,
      ]);
    });

    testWidgets('never answers at all costs the starter one time limit',
        (tester) async {
      cache
        ..onGet = (() => Completer<String?>().future)
        ..onSet = ((_) => Completer<bool>().future);
      final manager = managerOf(api, cache: cache, logger: logger);

      String? starter;
      unawaited(versionOf(manager).then((value) => starter = value));
      expect(await versionOf(manager), 'v1', reason: 'the others get it now');
      expect(starter, isNull);
      await tester.pump(const Duration(seconds: 11));

      expect(starter, 'v1');
      expect(logger.warnings, ['Failed to read the saved rules']);
    });

    test('reads a flag during a load gets what there is', () async {
      late FlagManager manager;
      final served = <String>[];
      final errors = <Object>[];
      Future<void> read() async {
        served.add(await versionOf(manager.fork()));
        try {
          await manager.prefetch();
        } catch (error) {
          errors.add(error);
        }
      }

      cache
        ..onGet = (() async {
          await read();
          return cache.saved;
        })
        ..onSet = ((rules) async {
          await read();
          return cache.store(rules);
        });
      logger.onMessage =
          (_) => unawaited(versionOf(manager.fork()).then(served.add));
      manager = managerOf(api, cache: cache, ttl: 60, logger: logger);

      api.fail();
      expect(await versionOf(manager), 'default');
      await pumpEventQueue();
      expect(served, everyElement('default'));
      expect(served, hasLength(2), reason: 'the cache and the warning');
      expect(errors, [isA<ApiException>()]);
      expect(api.loads, 1);

      clock.advance(const Duration(seconds: 31));
      api.succeed('v1');
      served.clear();
      expect(await versionOf(manager), 'v1');
      expect(served, everyElement('v1'));
      expect(served, hasLength(2));
      expect(cache.content.$1, 'v1');
    });
  });

  test('a shared load evaluates each read with its own contexts', () async {
    final load = api.hold();
    final manager = managerOf(api);
    final reads = [
      for (final id in ['a', 'b', 'c'])
        manager
            .fork()
            .withContext(Context.user(id: id))
            .single('mine', defaultValue: 'none'),
    ];
    load.complete('''
      {"flags":[{"key":"mine","type":"string",
        "target":{"value":{"string":"other"}},
        "rules":[{"criteria":{"selector":"context","comparer":"equal",
          "values":[{"type":"user","identifier":"b"}]},
          "value":{"value":{"string":"for b"}}}]}]}''');

    expect(
      [for (final flag in await Future.wait(reads)) flag.asString()],
      ['other', 'for b', 'other'],
    );
    expect(api.loads, 1);
  });
}

class _NoTimer implements Timer {
  @override
  void cancel() {}

  @override
  bool get isActive => false;

  @override
  int get tick => 0;
}
