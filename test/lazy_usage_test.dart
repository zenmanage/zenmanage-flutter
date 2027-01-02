import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/src/api_client.dart';
import 'package:zenmanage/src/rule_engine.dart';
import 'package:zenmanage/zenmanage.dart';

typedef _Report = ({String key, dynamic value, Map<String, dynamic>? context});

/// Serves one flag of each type and keeps the usage reports, as they are when
/// they are made.
class _ReportingApiClient extends ApiClient {
  _ReportingApiClient()
      : super(environmentToken: 'mob_test', enableUsageReporting: false);

  final List<_Report> reports = [];

  @override
  Future<Map<String, dynamic>> fetchRules({List<Context>? contexts}) async => {
        'rules': '{"flags":{"on":{"value":true,"type":"boolean"},'
            '"text":{"value":"hello","type":"string"}}}',
      };

  @override
  Future<void> reportUsage({
    required String flagKey,
    required dynamic flagValue,
    Context? context,
    dynamic defaultValue,
  }) async {
    reports.add((key: flagKey, value: flagValue, context: context?.toJson()));
  }
}

/// When a flag from `all()` reports its usage: once, when its value is first
/// read.
void main() {
  late _ReportingApiClient api;
  late FlagManager manager;

  setUp(() {
    api = _ReportingApiClient();
    manager = FlagManager(
      apiClient: api,
      cache: InMemoryCache(),
      ruleEngine: RuleEngine(),
    );
  });

  Future<Flag> text() async =>
      (await manager.all()).singleWhere((flag) => flag.key == 'text');

  final reads = <String, void Function(Flag)>{
    'value': (flag) => flag.value,
    'getValue': (flag) => flag.getValue(),
    'isEnabled': (flag) => flag.isEnabled(),
    'asBool': (flag) => flag.asBool(),
    'asString': (flag) => flag.asString(),
    'asNumber': (flag) => flag.asNumber(),
    'asInt': (flag) => flag.asInt(),
    'asDouble': (flag) => flag.asDouble(),
    'asJson': (flag) => flag.asJson(),
    'asList': (flag) => flag.asList<String>(),
  };

  for (final MapEntry(key: name, value: read) in reads.entries) {
    test('$name reports the flag once', () async {
      final flag = await text();

      read(flag);
      read(flag);

      expect(api.reports, [(key: 'text', value: 'hello', context: null)]);
    });
  }

  test('nothing else reports', () async {
    final flag = await text();

    expect([flag.key, flag.type], ['text', 'string']);
    expect(flag, await text());
    expect({flag, await text()}, hasLength(1));
    expect('$flag', 'Flag(key: text, value: hello, type: string)');

    expect(api.reports, isEmpty);
  });

  test('a flag is equal to itself read, and to one the app makes', () async {
    final flag = await text();
    flag.asString();

    expect(flag, await text());
    expect(flag, Flag(key: 'text', value: 'hello', type: 'string'));
  });

  test('each flag, and each call of all(), reports on its own', () async {
    for (var call = 0; call < 2; call++) {
      for (final flag in await manager.all()) {
        flag.value;
      }
    }

    expect(
        api.reports.map((report) => report.key), ['on', 'text', 'on', 'text']);
  });

  test('the report is the one single() sends, as it was when all() was called',
      () async {
    final plans = ['pro'];
    final attributes = <String, dynamic>{
      'plan': plans,
      'country': 'CA',
      'nested': {'plans': plans},
    };
    manager.withContext(Context.user(id: 'u-1', attributes: attributes));
    final flag = await text();
    final before = {
      'type': 'user',
      'identifier': 'u-1',
      'attributes': {
        'plan': ['pro'],
        'country': 'CA',
        'nested': {
          'plans': ['pro'],
        },
      },
    };

    plans.add('beta');
    attributes['country'] = 'US';
    manager.withContext(Context.user(id: 'u-2'));
    flag.asString();

    expect(api.reports, hasLength(1));
    expect(api.reports.single.value, 'hello');
    expect(api.reports.single.context, before);
  });

  test('a flag from single() does not report again', () async {
    (await manager.single('text')).asString();

    expect(api.reports, hasLength(1));
  });
}
