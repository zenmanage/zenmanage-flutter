// Tests for Flag model
import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/zenmanage.dart';

void main() {
  group('Flag', () {
    // The cross-SDK coercion table: an accessor returns the flag's value only
    // when it matches the flag's type. Every other combination returns a fixed
    // fallback and never throws.
    Flag boolFlag(bool v) => Flag(key: 'test', value: v, type: 'boolean');
    Flag stringFlag(String v) => Flag(key: 'test', value: v, type: 'string');
    Flag numberFlag(num v) => Flag(key: 'test', value: v, type: 'number');
    Flag jsonMap() => Flag(key: 'test', value: {'a': 1}, type: 'json');
    Flag jsonList() => Flag(key: 'test', value: <int>[1], type: 'json');
    Flag emptyJsonMap() => Flag(key: 'test', value: {}, type: 'json');
    Flag emptyJsonList() => Flag(key: 'test', value: <int>[], type: 'json');

    group('isEnabled', () {
      test('returns true for boolean true', () {
        expect(boolFlag(true).isEnabled(), isTrue);
      });

      test('returns false for boolean false', () {
        expect(boolFlag(false).isEnabled(), isFalse);
      });

      test('returns false for every string flag, even a truthy one', () {
        for (final v in ['enabled', 'true', 'yes', '1', '']) {
          expect(stringFlag(v).isEnabled(), isFalse, reason: '"$v"');
        }
      });

      test('returns false for every number flag, even a non-zero one', () {
        for (final v in [42, 1, -1, 0, 3.5]) {
          expect(numberFlag(v).isEnabled(), isFalse, reason: '$v');
        }
      });

      test('returns false for every json flag, even a non-empty one', () {
        expect(jsonMap().isEnabled(), isFalse);
        expect(jsonList().isEnabled(), isFalse);
        expect(emptyJsonMap().isEnabled(), isFalse);
        expect(emptyJsonList().isEnabled(), isFalse);
      });

      test('returns false for null', () {
        expect(
            Flag(key: 'test', value: null, type: 'null').isEnabled(), isFalse);
      });
    });

    group('asBool', () {
      test('returns a boolean flag\'s value', () {
        expect(boolFlag(true).asBool(), isTrue);
        expect(boolFlag(false).asBool(), isFalse);
      });

      test('returns true for every string flag, including falsy-looking ones',
          () {
        for (final v in ['hello', 'true', 'false', '0', '1', 'no', '']) {
          expect(stringFlag(v).asBool(), isTrue, reason: '"$v"');
        }
      });

      test('returns true for every number flag, including zero', () {
        for (final v in [0, 0.0, 1, 42, -3, 3.5]) {
          expect(numberFlag(v).asBool(), isTrue, reason: '$v');
        }
      });

      test('returns true for every json flag, including empty ones', () {
        expect(jsonMap().asBool(), isTrue);
        expect(jsonList().asBool(), isTrue);
        expect(emptyJsonMap().asBool(), isTrue);
        expect(emptyJsonList().asBool(), isTrue);
      });
    });

    group('asString', () {
      test('returns a string flag\'s value', () {
        expect(stringFlag('hello').asString(), 'hello');
        expect(stringFlag('').asString(), '');
      });

      test('returns "" for boolean flags', () {
        expect(boolFlag(true).asString(), '');
        expect(boolFlag(false).asString(), '');
      });

      test('returns "" for number flags', () {
        expect(numberFlag(42).asString(), '');
        expect(numberFlag(3.5).asString(), '');
        expect(numberFlag(0).asString(), '');
      });

      test('returns "" for json flags', () {
        expect(jsonMap().asString(), '');
        expect(jsonList().asString(), '');
      });

      test('returns "" for null', () {
        expect(Flag(key: 'test', value: null, type: 'null').asString(), '');
      });
    });

    group('asNumber', () {
      test('returns a number flag\'s value', () {
        expect(numberFlag(42).asNumber(), 42);
        expect(numberFlag(3.5).asNumber(), 3.5);
        expect(numberFlag(-7).asNumber(), -7);
        expect(numberFlag(0).asNumber(), 0);
      });

      test('returns 0 for boolean flags', () {
        expect(boolFlag(true).asNumber(), 0);
        expect(boolFlag(false).asNumber(), 0);
      });

      test(
          'returns 0 for string flags, including numeric ones, and never '
          'throws', () {
        for (final v in ['42', '3.5', 'hello', '']) {
          expect(stringFlag(v).asNumber(), 0, reason: '"$v"');
        }
      });

      test('returns 0 for json flags', () {
        expect(jsonMap().asNumber(), 0);
        expect(jsonList().asNumber(), 0);
      });

      test('returns 0 for null', () {
        expect(Flag(key: 'test', value: null, type: 'null').asNumber(), 0);
      });
    });

    group('asInt and asDouble', () {
      test('asInt truncates a number flag', () {
        expect(numberFlag(3.7).asInt(), equals(3));
        expect(numberFlag(42).asInt(), equals(42));
      });

      test('asDouble returns a number flag as a double', () {
        final result = numberFlag(42).asDouble();
        expect(result, equals(42.0));
        expect(result, isA<double>());
      });

      test('asInt and asDouble return 0 for every other flag type', () {
        for (final flag in [
          boolFlag(true),
          stringFlag('42'),
          stringFlag('hello'),
          jsonMap(),
          jsonList(),
        ]) {
          expect(flag.asInt(), 0, reason: flag.toString());
          expect(flag.asDouble(), 0.0, reason: flag.toString());
        }
      });

      test('asInt returns 0 instead of throwing for NaN and infinity', () {
        expect(numberFlag(double.nan).asInt(), 0);
        expect(numberFlag(double.infinity).asInt(), 0);
        expect(numberFlag(double.negativeInfinity).asInt(), 0);
      });
    });

    group('asJson', () {
      test('returns map value directly', () {
        final map = {'key': 'value'};
        final flag = Flag(key: 'test', value: map, type: 'json');
        expect(flag.asJson(), equals(map));
      });

      test('converts generic map to typed map', () {
        final map = {'key': 'value'} as Map;
        final flag = Flag(key: 'test', value: map, type: 'json');
        expect(flag.asJson(), isA<Map<String, dynamic>>());
      });

      test('returns {} for a non-map value (safe zero value, not a throw)', () {
        expect(
          Flag(key: 'test', value: 'not a map', type: 'string').asJson(),
          equals(<String, dynamic>{}),
        );
      });

      test(
          'returns {} for a list-shaped json value (use asList for that '
          'shape instead)', () {
        expect(
          Flag(key: 'test', value: [1, 2, 3], type: 'json').asJson(),
          equals(<String, dynamic>{}),
        );
      });

      test('returns {} for a non-json flag entirely', () {
        expect(
          Flag(key: 'test', value: true, type: 'boolean').asJson(),
          equals(<String, dynamic>{}),
        );
      });
    });

    group('asList', () {
      test('returns list value directly', () {
        final list = [1, 2, 3];
        final flag = Flag(key: 'test', value: list, type: 'json');
        expect(flag.asList<int>(), equals(list));
      });

      test('returns [] for a non-list value (safe zero value, not a throw)',
          () {
        expect(
          Flag(key: 'test', value: 'not a list', type: 'string')
              .asList<String>(),
          equals(<String>[]),
        );
      });

      test(
          'returns [] for a map-shaped json value (use asJson for that '
          'shape instead)', () {
        expect(
          Flag(key: 'test', value: {'key': 'value'}, type: 'json')
              .asList<String>(),
          equals(<String>[]),
        );
      });
    });

    group('getValue', () {
      test('returns the raw value', () {
        const value = 'raw value';
        final flag = Flag(key: 'test', value: value, type: 'string');
        expect(flag.getValue(), equals(value));
      });
    });

    group('Equality and Hashing', () {
      test('two flags with same properties are equal', () {
        final flag1 = Flag(key: 'test', value: true, type: 'boolean');
        final flag2 = Flag(key: 'test', value: true, type: 'boolean');
        expect(flag1, equals(flag2));
      });

      test('flags with different values are not equal', () {
        final flag1 = Flag(key: 'test', value: true, type: 'boolean');
        final flag2 = Flag(key: 'test', value: false, type: 'boolean');
        expect(flag1, isNot(equals(flag2)));
      });

      test('hash code is consistent', () {
        final flag1 = Flag(key: 'test', value: true, type: 'boolean');
        final flag2 = Flag(key: 'test', value: true, type: 'boolean');
        expect(flag1.hashCode, equals(flag2.hashCode));
      });
    });

    group('toString', () {
      test('returns readable string representation', () {
        final flag = Flag(key: 'test', value: true, type: 'boolean');
        expect(
          flag.toString(),
          contains('Flag'),
        );
        expect(flag.toString(), contains('test'));
      });
    });
  });
}
