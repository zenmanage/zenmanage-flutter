// Many callers at once, while the API and the cache fail at random, the time
// passes and another process saves its own rules. All of it goes by turns of the
// event loop and a seeded random, so a slow machine runs the same steps.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/zenmanage.dart';

import 'support/rules_fixtures.dart';

const _rounds = 24;
const _callers = 25;
const _readsPerCaller = 40;
const _ttl = 60;

/// What must really have happened, or the test proves nothing.
enum _Event {
  firstLoad,
  reload,
  failedFirstLoad,
  failedReload,
  sharedFirstLoad,
  oldRulesDuringReload,
  defaultServed,
  noRequestInWait,
  initializeThrew,
  newerRulesOfAnother,
  failedSave,
}

void main() {
  // It takes a second or two. The limit is for a machine that is very busy.
  const limit = Timeout(Duration(minutes: 2));

  test('one load at a time, and never older rules', timeout: limit, () async {
    final random = Random(2334);
    final seen = {for (final event in _Event.values) event: 0};
    void count(_Event event) => seen[event] = seen[event]! + 1;

    Future<void> turns(int most) async {
      for (var i = random.nextInt(most + 1); i > 0; i--) {
        await Future<void>(() {});
      }
    }

    for (var round = 0; round < _rounds; round++) {
      final clock = useTestClock();
      final cache = TestCache();
      final logger = TestLogger();
      final api = FakeApi();
      final manager = managerOf(api, cache: cache, ttl: _ttl, logger: logger);

      // A higher version was always asked for later. 0 means the defaults.
      var asked = 0;
      var newestServed = 0;
      final ofAnother = <int>{};
      var isDone = false;

      // Some rounds start in an outage.
      var outage = round.isEven ? 6 : 0;
      api.answer(() async {
        final version = ++asked;
        final isFirst = newestServed == 0;
        await turns(6);
        if (outage > 0 || random.nextInt(4) == 0) {
          outage--;
          count(isFirst ? _Event.failedFirstLoad : _Event.failedReload);
          throw ApiException('down');
        }
        count(isFirst ? _Event.firstLoad : _Event.reload);
        return rulesFile(version);
      });

      cache.onSet = (rules) async {
        await turns(3);
        if (random.nextInt(4) == 0) {
          count(_Event.failedSave);
          throw StateError('storage');
        }
        return cache.store(rules);
      };

      Future<void> passTime() async {
        while (!isDone) {
          await turns(4);
          clock.advance(Duration(seconds: random.nextInt(12)));
          // Not before this process has rules: it would hide failed first loads.
          if (newestServed > 0 && random.nextInt(10) == 0) {
            final version = ++asked;
            ofAnother.add(version);
            cache.saved = savedFile(version, askedAt: clock.unixSeconds);
          }
        }
      }

      Future<void> call(FlagManager flags) async {
        for (var i = 0; i < _readsPerCaller; i++) {
          final newestBefore = newestServed;
          final loadsBefore = api.loads;
          final wasLoading = api.running > 0;

          if (random.nextInt(20) == 0) {
            try {
              await flags.prefetch();
            } on ApiException {
              expect(newestBefore, 0, reason: 'there were rules to serve');
              count(_Event.initializeThrew);
            }
          }

          final served = await versionOf(flags);
          final version = served == 'default' ? 0 : int.parse(served);
          expect(version, greaterThanOrEqualTo(newestBefore));
          newestServed = max(newestServed, version);

          if (version == 0) count(_Event.defaultServed);
          if (ofAnother.contains(version)) count(_Event.newerRulesOfAnother);
          if (api.loads == loadsBefore) {
            if (!wasLoading && version == 0) count(_Event.noRequestInWait);
            if (wasLoading && newestBefore == 0 && version > 0) {
              count(_Event.sharedFirstLoad);
            }
            if (wasLoading && api.running > 0 && version > 0) {
              count(_Event.oldRulesDuringReload);
            }
          }
          await turns(3);
        }
      }

      final time = passTime();
      await Future.wait([
        for (var i = 0; i < _callers; i++)
          call(i.isEven ? manager : manager.fork()),
      ]);
      isDone = true;
      await time;

      expect(api.mostAtOnce, 1);
      expect(api.running, 0);
      expect(
        logger.warnings.where((entry) => !entry.contains('rules')),
        isEmpty,
      );

      // Nothing is left in progress: the next due read loads again.
      final loads = api.loads;
      clock.advance(const Duration(seconds: _ttl + 1));
      await versionOf(manager);
      expect(api.loads, loads + 1);
    }

    printOnFailure('$seen');
    expect(
      seen.entries.where((entry) => entry.value < 10).map((entry) => entry.key),
      isEmpty,
    );
  });
}
