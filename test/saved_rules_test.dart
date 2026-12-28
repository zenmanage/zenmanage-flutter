// What the SDK saves, when it uses it, and what clearCache() does to it.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zenmanage/zenmanage.dart';

import 'support/rules_fixtures.dart';

const _year = Duration(days: 365);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestClock clock;
  late FakeApi api;
  late TestLogger logger;

  setUp(() {
    clock = useTestClock();
    api = FakeApi();
    logger = TestLogger();
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
  });

  group('a restart', () {
    final memory = InMemoryCache();

    // Each gives the cache of a new process. What the null cache saves is lost.
    final caches = <String, Cache Function()>{
      'SharedPreferencesCache': () {
        // ignore: invalid_use_of_visible_for_testing_member
        SharedPreferences.resetStatic();
        return SharedPreferencesCache();
      },
      'InMemoryCache that is kept': () => memory,
      'NullCache': NullCache.new,
    };

    setUp(memory.clear);

    for (final MapEntry(key: name, value: cacheOfNewProcess)
        in caches.entries) {
      final isKept = name != 'NullCache';

      for (final (moment, time) in [
        ('just past the TTL', const Duration(seconds: 3601)),
        ('within the TTL', const Duration(seconds: 60)),
        ('years later', _year * 3),
      ]) {
        test('$moment, $name, with the API down', () async {
          await managerOf(api, cache: cacheOfNewProcess()).prefetch();
          clock.advance(time);
          clock.elapsed = 0;
          api.fail();
          final manager =
              managerOf(api, cache: cacheOfNewProcess(), logger: logger);

          expect(await versionOf(manager), isKept ? 'v1' : 'default');
          expect(api.loads, 2, reason: 'the API is asked first');
          expect(
            logger.warnings,
            [isKept ? failedWithOldRules : failedWithDefaults],
          );

          // The saved rules count as loaded: no read asks again in the wait.
          clock.advance(const Duration(seconds: 29));
          expect(await versionOf(manager), isKept ? 'v1' : 'default');
          if (isKept) await manager.prefetch();
          expect(api.loads, 2);

          clock.advance(const Duration(seconds: 2));
          api.succeed('v2');
          expect(await versionOf(manager), 'v2');
        });

        test('$moment, $name, with the API up', () async {
          await managerOf(api, cache: cacheOfNewProcess()).prefetch();
          clock.advance(time);
          api.succeed('v2');
          final manager =
              managerOf(api, cache: cacheOfNewProcess(), logger: logger);

          expect(await versionOf(manager), 'v2');
          expect(api.loads, 2);
          expect(logger.warnings, isEmpty);
        });
      }
    }
  });

  group('what is saved:', () {
    test('the file as the API sent it, with the time it was asked for',
        () async {
      // Large numbers and the order of the fields would change if it was
      // decoded and encoded again.
      const file = '{ "z": 12345678901234567890, "flags": {}, "a": 1.50 }\n';
      final load = api.hold();
      final askedAt = clock.unixSeconds;
      final cache = SharedPreferencesCache();
      final prefetch = managerOf(api, cache: cache).prefetch();
      clock.advance(const Duration(seconds: 4));
      load.complete(file);
      await prefetch;

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), {'zenmanage.v2.rules'});
      final saved = prefs.getString('zenmanage.v2.rules')!;
      expect(
        saved,
        startsWith('{ "z": 12345678901234567890, "flags": {}, "a": 1.50 '),
      );
      final json = jsonDecode(saved) as Map<String, dynamic>;
      expect(json['zenmanage_asked_at'], askedAt);
    });

    test('a file with nothing but an empty list of flags', () async {
      final cache = TestCache();
      api.answer(() async => '{"flags":[]}');
      await managerOf(api, cache: cache).prefetch();

      expect(jsonDecode(cache.saved!), {
        'flags': <Object?>[],
        'zenmanage_asked_at': clock.unixSeconds,
      });
    });

    for (final askedAt in <Object?>[null, 'yesterday', -5, 1e300, true]) {
      test('an entry whose time is $askedAt is used in an outage', () async {
        final cache = TestCache()..saved = savedFile('v0', askedAt: askedAt);
        api.fail();

        expect(await versionOf(managerOf(api, cache: cache)), 'v0');
      });
    }
  });

  group('rules that something else saved', () {
    late TestCache cache;
    late FlagManager manager;

    setUp(() async {
      cache = TestCache();
      manager = managerOf(api, cache: cache, ttl: 60, logger: logger);
      await manager.prefetch();
      clock.advance(const Duration(seconds: 61));
    });

    test('later than a slow load are used and stay', () async {
      final load = api.hold();
      final read = versionOf(manager);
      clock.advance(const Duration(seconds: 20));
      final newer = savedFile('newer', askedAt: clock.unixSeconds);
      cache.saved = newer;
      clock.advance(const Duration(seconds: 5));
      load.complete(rulesFile('slow'));

      expect(await read, 'newer');
      expect(await versionOf(manager.fork()), 'newer');
      expect(cache.saved, newer);

      // They are 5 seconds old already.
      api.succeed('v3');
      clock.advance(const Duration(seconds: 54));
      expect(await versionOf(manager), 'newer');
      clock.advance(const Duration(seconds: 2));
      expect(await versionOf(manager), 'v3');
    });

    test('earlier than a slow load are replaced', () async {
      final load = api.hold();
      cache.saved = savedFile('older', askedAt: clock.unixSeconds - 1);
      final read = versionOf(manager);
      load.complete(rulesFile('slow'));

      expect(await read, 'slow');
      expect(cache.content.$1, 'slow');
    });

    test('at a time that is too far ahead are replaced', () async {
      cache.saved = savedFile('ahead', askedAt: clock.unixSeconds + 31);
      api.succeed('v2');

      expect(await versionOf(manager), 'v2');
      expect(cache.content.$1, 'v2');
    });

    test('without a time are replaced', () async {
      cache.saved = savedFile('no time');
      api.succeed('v2');

      expect(await versionOf(manager), 'v2');
      expect(cache.content.$1, 'v2');
    });

    test('later than those in memory are used when a load fails', () async {
      cache.saved = savedFile('newer', askedAt: clock.unixSeconds - 10);
      api.fail();

      expect(await versionOf(manager), 'newer');
      expect(logger.warnings, [failedWithOldRules]);
    });

    for (final (name, askedAt) in [
      ('earlier than those in memory', -120),
      ('without a time', null),
      ('at a time that is too far ahead', 31),
    ]) {
      test('$name are not used when a load fails', () async {
        cache.saved = savedFile(
          'other',
          askedAt: askedAt == null ? null : clock.unixSeconds + askedAt,
        );
        api.fail();

        expect(await versionOf(manager), 'v1');
      });
    }

    test('are its own when the clock was set back, and are replaced', () async {
      // To 10 seconds before the first load, so its time isn't too far ahead.
      clock.wallTime -= 71 * 1000;
      api.succeed('v2');

      expect(await versionOf(manager), 'v2');
      expect(cache.content, ('v2', clock.unixSeconds));
    });
  });

  test(
      'rules that were replaced stay so when the clock was set back and '
      'saving fails', () async {
    final cache = TestCache();
    final manager = managerOf(api, cache: cache, ttl: 60, logger: logger);
    await manager.prefetch();

    clock.wallTime -= const Duration(hours: 1).inMilliseconds;
    cache.onSet = (_) async => false;
    for (final version in ['v2', 'v3']) {
      api.succeed(version);
      expect(await versionOf(manager), version);
      clock.advance(const Duration(seconds: 61));
    }

    // The saved v1 is no longer from the future, and its time is the latest.
    clock.advance(const Duration(minutes: 59));
    expect(cache.content.$1, 'v1');
    api.fail();
    expect(await versionOf(manager), 'v3');
  });

  group('clearCache()', () {
    late TestCache cache;
    late FlagManager manager;

    setUp(() {
      cache = TestCache();
      manager = managerOf(api, cache: cache, logger: logger);
    });

    /// Clears the rules while the reload of them waits for the API.
    Future<(Completer<String>, Future<String>)> clearDuringReload() async {
      await manager.prefetch();
      clock.advance(const Duration(hours: 2));
      final load = api.hold();
      final read = versionOf(manager);
      await manager.clearCache();
      expect(cache.saved, isNull);
      return (load, read);
    }

    test('ends the wait', () async {
      api.fail();
      await versionOf(manager);
      await manager.fork().clearCache();
      api.succeed('v1');

      expect(await versionOf(manager), 'v1');
      expect(api.loads, 2);
    });

    test('during a load keeps only what the API sends after it', () async {
      final (load, read) = await clearDuringReload();
      load.complete(rulesFile('v2'));

      expect(await read, 'v2');
      expect(await versionOf(manager), 'v2');
      expect(cache.content.$1, 'v2');
      expect(api.loads, 2);
    });

    test('during a load that fails brings nothing back', () async {
      final (load, read) = await clearDuringReload();
      load.completeError(ApiException('down'));

      expect(await read, 'default');
      expect(await versionOf(manager), 'default');
      expect(logger.warnings, [failedWithDefaults]);
    });

    test('while a failed load reads the saved rules brings nothing back',
        () async {
      cache.saved = savedFile('v0');
      final read = Completer<String?>();
      cache.onGet = () => read.future;
      api.fail();
      final flag = versionOf(manager);
      await pumpEventQueue();

      await manager.clearCache();
      read.complete(savedFile('v0'));

      expect(await flag, 'default');
    });

    test('while the new rules are being saved removes them', () async {
      final save = Completer<void>();
      cache.onSet = (rules) async {
        await save.future;
        return cache.store(rules);
      };
      final first = versionOf(manager);
      await pumpEventQueue();
      api.succeed('v2');

      final clear = manager.clearCache();
      final next = versionOf(manager);
      await pumpEventQueue();
      expect(api.loads, 1, reason: 'the first load has not ended');
      save.complete();
      await clear;

      expect(await first, 'v1', reason: 'it had waited for these');
      expect(await next, 'v2');
      expect(api.loads, 2);
      expect(cache.content.$1, 'v2');
    });

    test('waits for a save in progress, so nothing stays saved', () async {
      final save = Completer<void>();
      cache.onSet = (rules) async {
        await save.future;
        return cache.store(rules);
      };
      final read = versionOf(manager);
      await pumpEventQueue();

      final clear = manager.clearCache();
      await pumpEventQueue();
      save.complete();
      await clear;
      await read;

      expect(cache.saved, isNull);
    });

    test('before the new rules are being saved keeps them out', () async {
      final check = Completer<String?>();
      cache.onGet = () => check.future;
      final first = versionOf(manager);
      await pumpEventQueue();

      await manager.clearCache();
      check.complete(null);

      expect(await first, 'v1');
      expect(cache.saved, isNull);
    });

    test('that is slow does not remove rules that came after it', () async {
      final clear = Completer<void>();
      cache.onClear = () async {
        await clear.future;
        cache.saved = null;
      };
      final cleared = manager.clearCache();
      final read = versionOf(manager);
      await pumpEventQueue();
      expect(cache.saved, isNull, reason: 'the save waits');
      clear.complete();
      await cleared;

      expect(await read, 'v1');
      expect(cache.content.$1, 'v1');
    });

    test('that fails still clears the memory and ends the wait', () async {
      await manager.prefetch();
      cache.onClear = () => throw CacheException('storage is broken');

      await expectLater(manager.clearCache(), throwsA(isA<CacheException>()));
      api.succeed('v2');
      expect(await versionOf(manager), 'v2');
      expect(cache.content.$1, 'v2');
    });

    test('from the cache or the logger during a load does not hang', () async {
      cache.onSet = (rules) async {
        await manager.clearCache();
        return cache.store(rules);
      };

      await expectLater(versionOf(manager), completion('v1'));
    });

    testWidgets('gives up on a cache that never answers', (tester) async {
      cache.onClear = () => Completer<void>().future;
      final outcome = expectLater(
        manager.clearCache(),
        throwsA(isA<CacheException>()),
      );
      await tester.pump(const Duration(seconds: 11));
      await outcome;

      expect(await versionOf(manager), 'v1');
      expect(cache.content.$1, 'v1');
    });

    testWidgets('waits for a save no longer than the time limit',
        (tester) async {
      cache.onSet = (_) => Completer<bool>().future;
      unawaited(versionOf(manager));
      await tester.pump();

      var isCleared = false;
      unawaited(manager.clearCache().then((_) => isCleared = true));
      await tester.pump(const Duration(seconds: 11));
      expect(isCleared, isTrue);
    });
  });

  group('a call to the cache that ends after its time limit:', () {
    late TestCache cache;
    late FlagManager manager;

    setUp(() {
      cache = TestCache();
      manager = managerOf(api, cache: cache, ttl: 60, logger: logger);
    });

    /// Loads v1 with a save that is given up. It takes effect when the returned
    /// completer completes. Later saves work.
    Future<Completer<void>> giveUpSave(WidgetTester tester) async {
      final end = Completer<void>();
      cache.onSet = (rules) async {
        cache.onSet = null;
        await end.future;
        return cache.store(rules);
      };
      final read = versionOf(manager);
      await tester.pump(const Duration(seconds: 11));
      expect(await read, 'v1');
      return end;
    }

    /// The same for clearing the cache.
    Future<Completer<void>> giveUpClear(WidgetTester tester) async {
      final end = Completer<void>();
      cache.onClear = () async {
        cache.onClear = null;
        await end.future;
        cache.saved = null;
      };
      final outcome = expectLater(
        manager.clearCache(),
        throwsA(isA<CacheException>()),
      );
      await tester.pump(const Duration(seconds: 11));
      await outcome;
      return end;
    }

    Future<void> load(String version) async {
      clock.advance(const Duration(seconds: 61));
      api.succeed(version);
      expect(await versionOf(manager), version);
    }

    testWidgets('a save after clearCache() leaves nothing saved',
        (tester) async {
      final end = await giveUpSave(tester);
      await manager.clearCache();

      end.complete();
      await tester.pump();
      expect(cache.saved, isNull);
    });

    testWidgets('a save after a newer one leaves the newer rules',
        (tester) async {
      final end = await giveUpSave(tester);
      await load('v2');
      expect(cache.content.$1, 'v2');

      end.complete();
      await tester.pump();
      expect(cache.content, ('v2', clock.unixSeconds));
    });

    testWidgets('a save after a newer one, with the clock set back between',
        (tester) async {
      final end = await giveUpSave(tester);
      clock.wallTime -= const Duration(seconds: 10).inMilliseconds;
      await manager.clearCache();
      api.succeed('v2');
      expect(await versionOf(manager), 'v2');

      end.complete();
      await tester.pump();
      expect(cache.content.$1, 'v2');
    });

    testWidgets('clearing it after a newer save leaves the newer rules',
        (tester) async {
      final end = await giveUpClear(tester);
      await load('v2');
      expect(cache.content.$1, 'v2');

      end.complete();
      await tester.pump();
      expect(cache.content.$1, 'v2');
    });

    testWidgets('what puts it right is checked too', (tester) async {
      final end = await giveUpSave(tester);
      await load('v2');
      // Saving v2 again is just as slow, and v3 is loaded meanwhile.
      final secondEnd = Completer<void>();
      cache.onSet = (rules) async {
        cache.onSet = null;
        await secondEnd.future;
        return cache.store(rules);
      };
      end.complete();
      await tester.pump(const Duration(seconds: 20));
      await load('v3');

      secondEnd.complete();
      await tester.pump();
      expect(cache.content.$1, 'v3');
    });

    testWidgets('rules that something else saved later stay', (tester) async {
      final end = await giveUpSave(tester);
      await load('v2');
      final newer = savedFile('other', askedAt: clock.unixSeconds + 1);
      cache.onGet = () async => newer;
      final saves = <String>[];
      cache.onSet = (rules) async {
        saves.add(rules);
        return true;
      };

      end.complete();
      await tester.pump();
      expect(saves, isEmpty);
    });

    testWidgets('one that left the right rules changes nothing',
        (tester) async {
      final end = await giveUpSave(tester);
      cache.onSet = (_) => fail('no need to save them again');

      end.complete();
      await tester.pump();
      expect(cache.content.$1, 'v1');
      expect(logger.warnings, ['Failed to save the rules']);
    });

    testWidgets('cleared rules are not read back from it', (tester) async {
      cache.saved = savedFile('v0', askedAt: clock.unixSeconds - 1);
      await giveUpClear(tester);
      api.fail();

      expect(await versionOf(manager), 'default');
    });

    for (final (name, isClear) in [('a save', false), ('clearing', true)]) {
      testWidgets('$name that fails late is not an unhandled error',
          (tester) async {
        final end = Completer<Never>();
        Future<Never> call() {
          cache
            ..onSet = null
            ..onClear = null;
          return end.future;
        }

        if (isClear) {
          cache.onClear = call;
          unawaited(manager.clearCache().then((_) {}, onError: (_) {}));
        } else {
          cache.onSet = (_) => call();
          unawaited(versionOf(manager));
        }
        await tester.pump(const Duration(seconds: 11));
        await load('v2');

        // An unhandled error fails this test.
        end.completeError(StateError('late'));
        await tester.pump();
        expect(cache.content.$1, 'v2');
      });
    }

    testWidgets('a cache that also fails to be put right logs a warning',
        (tester) async {
      final end = await giveUpSave(tester);
      await manager.clearCache();
      logger.warnings.clear();
      cache.onClear = () => throw StateError('broken');

      end.complete();
      await tester.pump();
      expect(logger.warnings, ['Failed to clear the rules']);
    });
  });
}
