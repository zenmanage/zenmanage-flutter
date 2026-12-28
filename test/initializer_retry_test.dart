// How ZenmanageInitializer gets from its error screen to the app. The real
// client is used, with an HTTP client of the test's own.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zenmanage/zenmanage.dart';

import 'support/rules_fixtures.dart';

void main() {
  late TestClock clock;
  late int loads;
  late int status;

  /// Holds back the answers while it isn't null.
  Completer<void>? gate;
  late List<Object> errors;
  late int loadingBuilds;

  setUp(() {
    clock = useTestClock();
    loads = 0;
    status = 401;
    gate = null;
    errors = [];
    loadingBuilds = 0;
  });

  Future<http.Response> answer(http.Request request) async {
    if (request.url.path == '/rules.json') {
      return http.Response(rulesFile('v1'), 200);
    }
    loads++;
    final answered = status;
    await gate?.future;
    return http.Response(
      jsonEncode({
        'data': {'cdn': 'http://cdn.test', 'path': '/rules.json'},
      }),
      answered,
    );
  }

  /// Runs [body] with the SDK's requests going to [answer].
  Future<void> withApi(Future<void> Function() body) =>
      http.runWithClient(body, () => MockClient(answer));

  Zenmanage client({int ttl = 3600}) => Zenmanage(
        ConfigBuilder.create()
            .withEnvironmentToken('mob_test')
            .withCacheTtl(ttl)
            .withUsageReporting(false)
            .build(),
      );

  Widget app(Zenmanage zenmanage, {bool hasErrorScreen = true}) =>
      Directionality(
        textDirection: TextDirection.ltr,
        child: ZenmanageInitializer(
          zenmanage: zenmanage,
          onError: (error, _) => errors.add(error),
          loadingBuilder: (_) {
            loadingBuilds++;
            return const Text('loading');
          },
          errorBuilder:
              hasErrorScreen ? (_, error, __) => Text('error: $error') : null,
          child: const Text('app'),
        ),
      );

  Future<void> pass(WidgetTester tester, Duration time) async {
    clock.advance(time);
    await tester.pump(time);
    await tester.pump();
    await tester.pump();
  }

  /// Shows a new client whose first load has just failed.
  Future<Zenmanage> showFailed(
    WidgetTester tester, {
    int ttl = 3600,
    bool hasErrorScreen = true,
  }) async {
    final zenmanage = client(ttl: ttl);
    await tester.pumpWidget(app(zenmanage, hasErrorScreen: hasErrorScreen));
    await pass(tester, Duration.zero);
    expect(loads, 1);
    return zenmanage;
  }

  /// Takes the widget off the screen, and lets its timer run if there is one.
  Future<void> remove(WidgetTester tester, {required int loadsMade}) async {
    await tester.pumpWidget(const SizedBox());
    gate?.complete();
    await pass(tester, const Duration(minutes: 5));
    expect(tester.takeException(), isNull);
    expect(loads, loadsMade);
    expect(errors, hasLength(1));
  }

  final errorScreen = find.textContaining('error:');

  for (final (ttl, before) in [(3600, 29), (10, 9), (0, 29)]) {
    testWidgets('tries again when the wait is over, with a TTL of $ttl s',
        (tester) async {
      await withApi(() async {
        await showFailed(tester, ttl: ttl);
        expect(errorScreen, findsOneWidget);

        await pass(tester, Duration(seconds: before));
        expect(loads, 1);
        await pass(tester, const Duration(seconds: 2));
        expect(loads, 2);
        expect(errorScreen, findsOneWidget);

        status = 200;
        await pass(tester, Duration(seconds: before + 1));
        expect(loads, 3);
        expect(find.text('app'), findsOneWidget);
        expect(errorScreen, findsNothing);

        expect(errors, hasLength(1));
        await pass(tester, const Duration(minutes: 5));
        expect(loads, 3, reason: 'it stops once the app is shown');
      });
    });
  }

  testWidgets('keeps the error screen while it tries, and shows the new error',
      (tester) async {
    await withApi(() async {
      await showFailed(tester);
      final loadingBefore = loadingBuilds;
      expect(find.textContaining('401'), findsOneWidget);

      gate = Completer<void>();
      status = 403;
      await pass(tester, const Duration(seconds: 31));
      expect(loads, 2);
      expect(find.textContaining('401'), findsOneWidget);

      gate!.complete();
      await pass(tester, Duration.zero);
      expect(find.textContaining('403'), findsOneWidget);
      expect(loadingBuilds, loadingBefore);
      expect(errors, hasLength(1));
    });
  });

  testWidgets('without an errorBuilder there is no timer', (tester) async {
    await withApi(() async {
      final zenmanage = await showFailed(tester, hasErrorScreen: false);
      expect(find.text('app'), findsOneWidget);

      status = 200;
      await pass(tester, const Duration(minutes: 5));
      expect(loads, 1);
      expect(await versionOf(zenmanage.flags()), 'v1');
      expect(loads, 2);
    });
  });

  testWidgets('leaves no timer behind when it is disposed during the wait',
      (tester) async {
    await withApi(() async {
      await showFailed(tester);
      expect(errorScreen, findsOneWidget);

      await remove(tester, loadsMade: 1);
    });
  });

  for (final (outcome, late) in [('works', 200), ('fails', 401)]) {
    testWidgets('can be disposed during a try that $outcome', (tester) async {
      await withApi(() async {
        await showFailed(tester);
        gate = Completer<void>();
        status = late;
        await pass(tester, const Duration(seconds: 31));
        expect(loads, 2);

        await remove(tester, loadsMade: 2);
      });
    });
  }

  testWidgets('can be disposed during the first load', (tester) async {
    await withApi(() async {
      gate = Completer<void>();
      await tester.pumpWidget(app(client()));
      await remove(tester, loadsMade: 1);
    });
  });

  testWidgets('shows the app at once when another call loads the rules',
      (tester) async {
    await withApi(() async {
      final zenmanage = await showFailed(tester);

      // A Retry button.
      status = 200;
      await zenmanage.initialize();
      await pass(tester, Duration.zero);

      expect(find.text('app'), findsOneWidget);
      expect(loads, 2);
    });
  });

  testWidgets('waits again when another call failed meanwhile', (tester) async {
    await withApi(() async {
      final zenmanage = await showFailed(tester);
      await pass(tester, const Duration(seconds: 20));
      await expectLater(zenmanage.initialize(), throwsA(isA<ApiException>()));
      expect(loads, 2);

      await pass(tester, const Duration(seconds: 11));
      expect(loads, 2, reason: 'the wait of the second failure goes on');
      await pass(tester, const Duration(seconds: 20));
      expect(loads, 3);
    });
  });

  testWidgets('starts and stops trying when the error screen comes and goes',
      (tester) async {
    await withApi(() async {
      final zenmanage = await showFailed(tester);
      await tester.pumpWidget(app(zenmanage, hasErrorScreen: false));
      await pass(tester, const Duration(minutes: 1));
      expect(loads, 1);

      await tester.pumpWidget(app(zenmanage));
      await pass(tester, const Duration(seconds: 31));
      expect(loads, 2);
    });
  });

  testWidgets('tries a client that replaces the failed one at once',
      (tester) async {
    await withApi(() async {
      await showFailed(tester);
      // A try of the old client is in progress, and is going to work.
      final old = gate = Completer<void>();
      status = 200;
      await pass(tester, const Duration(seconds: 31));
      expect(loads, 2);

      final other = gate = Completer<void>();
      await tester.pumpWidget(app(client()));
      expect(loads, 3);
      old.complete();
      await pass(tester, Duration.zero);
      expect(errorScreen, findsOneWidget);

      other.complete();
      await pass(tester, Duration.zero);
      expect(find.text('app'), findsOneWidget);
      expect(errors, hasLength(1));
    });
  });

  for (final (outcome, late) in [('works', 200), ('fails', 401)]) {
    for (final isDown in [false, true]) {
      testWidgets(
          'a client replaced during the first load, which $outcome late, does '
          'not count when the new one ${isDown ? 'fails' : 'works'}',
          (tester) async {
        await withApi(() async {
          final old = gate = Completer<void>();
          status = late;
          await tester.pumpWidget(app(client()));
          await pass(tester, Duration.zero);
          expect(loads, 1);

          final other = gate = Completer<void>();
          status = isDown ? 403 : 200;
          await tester.pumpWidget(app(client()));
          await pass(tester, Duration.zero);
          expect(loads, 2, reason: 'the new client starts at once');

          old.complete();
          await pass(tester, Duration.zero);
          expect(find.text('loading'), findsOneWidget);
          expect(errors, isEmpty);

          other.complete();
          await pass(tester, Duration.zero);
          if (isDown) {
            expect(find.textContaining('403'), findsOneWidget);
            expect(errors.single.toString(), contains('403'));
          } else {
            expect(find.text('app'), findsOneWidget);
            expect(errors, isEmpty);
          }
        });
      });

      testWidgets(
          'the old load, which $outcome, can end after the new one '
          '${isDown ? 'failed' : 'worked'}', (tester) async {
        await withApi(() async {
          final old = gate = Completer<void>();
          status = late;
          await tester.pumpWidget(app(client()));
          await pass(tester, Duration.zero);

          gate = null;
          status = isDown ? 403 : 200;
          await tester.pumpWidget(app(client()));
          await pass(tester, Duration.zero);
          final shown = isDown ? find.textContaining('403') : find.text('app');
          expect(shown, findsOneWidget);

          old.complete();
          await pass(tester, Duration.zero);
          expect(shown, findsOneWidget);
          expect(errors, hasLength(isDown ? 1 : 0));
        });
      });
    }
  }

  testWidgets('an onError that throws does not stop it', (tester) async {
    await withApi(() async {
      final uncaught = <Object>[];
      await runZonedGuarded(
        () async {
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: ZenmanageInitializer(
                zenmanage: client(),
                onError: (_, __) => throw StateError('reporting failed'),
                errorBuilder: (_, error, __) => Text('error: $error'),
                child: const Text('app'),
              ),
            ),
          );
        },
        (error, _) => uncaught.add(error),
      );
      await pass(tester, Duration.zero);
      expect(uncaught, [isA<StateError>()]);
      expect(errorScreen, findsOneWidget);

      status = 200;
      await pass(tester, const Duration(seconds: 31));
      expect(find.text('app'), findsOneWidget);
    });
  });

  testWidgets('works with a client that overrides initialize()',
      (tester) async {
    final zenmanage = _OwnZenmanage();
    await tester.pumpWidget(app(zenmanage));
    await pass(tester, Duration.zero);
    expect(errorScreen, findsOneWidget);

    zenmanage.isDown = false;
    await pass(tester, const Duration(seconds: 31));
    expect(find.text('app'), findsOneWidget);
  });
}

class _OwnZenmanage extends Zenmanage {
  _OwnZenmanage()
      : super(
          ConfigBuilder.create().withEnvironmentToken('mob_test').build(),
        );

  bool isDown = true;

  @override
  Future<void> initialize({List<Context>? contexts}) async {
    if (isDown) throw ApiException('down');
  }
}
