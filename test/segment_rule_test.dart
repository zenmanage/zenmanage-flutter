import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/src/context/context.dart';
import 'package:zenmanage/src/rule_engine.dart';

/// Segment rules test whether the context is one of the segment's members.
void main() {
  final engine = RuleEngine();

  // The flag JSON lists every segment member as a value.
  const members = <Map<String, dynamic>>[
    {'identifier': 'a', 'type': 'user'},
    {'identifier': 'b', 'type': 'user'},
    {'identifier': 'c', 'type': null},
  ];

  // Each comparer, with whether it matches the segment's members.
  const comparers = {'equal': true, 'in': true, 'notequal': false, 'notin': false};

  bool matchesCondition(Map<String, dynamic> condition, List<Context> contexts) {
    final rulesJson = jsonEncode({
      'flags': [
        {
          'key': 'flag',
          'type': 'boolean',
          'target': {
            'value': {
              'value': {'boolean': false},
            },
          },
          'rules': [
            {
              'criteria': condition,
              'value': {
                'value': {'boolean': true},
              },
            },
          ],
        },
      ],
    });

    return engine.evaluateFlag(flagKey: 'flag', rulesJson: rulesJson, contexts: contexts)!.value as bool;
  }

  bool matches(String comparer, List<Map<String, dynamic>> values, List<Context> contexts) =>
      matchesCondition({'selector': 'segment', 'comparer': comparer, 'values': values}, contexts);

  group('segment rules', () {
    for (final entry in comparers.entries) {
      final comparer = entry.key;
      final matchesMembers = entry.value;

      test('$comparer counts every member', () {
        for (final member in ['a', 'b', 'c']) {
          expect(matches(comparer, members, [Context.user(id: member)]), matchesMembers, reason: member);
        }
        expect(matches(comparer, members, [Context.user(id: 'z')]), !matchesMembers);
      });

      test('$comparer treats an empty segment as containing nobody', () {
        expect(matches(comparer, const [], [Context.user(id: 'a')]), !matchesMembers);
      });

      test('$comparer ignores a member of another context type', () {
        const userOnly = <Map<String, dynamic>>[
          {'identifier': 'a', 'type': 'user'},
        ];

        expect(matches(comparer, userOnly, [Context(type: 'organization', identifier: 'a')]), !matchesMembers);
      });

      test('$comparer matches an untyped member when no context has a listed type', () {
        expect(matches(comparer, members, [Context(type: 'organization', identifier: 'c')]), matchesMembers);
      });

      test('$comparer compares an identifier containing a comma as a whole', () {
        const commaMember = <Map<String, dynamic>>[
          {'identifier': 'x,y', 'type': 'user'},
        ];

        expect(matches(comparer, commaMember, [Context.user(id: 'x,y')]), matchesMembers);
        expect(matches(comparer, commaMember, [Context.user(id: 'x')]), !matchesMembers);
      });

      test('$comparer checks every context', () {
        const mixed = <Map<String, dynamic>>[
          {'identifier': 'b', 'type': 'user'},
          {'identifier': 'acme', 'type': 'organization'},
        ];
        final organization = Context(type: 'organization', identifier: 'acme');

        for (final contexts in [
          [Context.user(id: 'z'), organization],
          [organization, Context.user(id: 'z')],
        ]) {
          expect(matches(comparer, mixed, contexts), matchesMembers);
        }
        expect(
          matches(comparer, mixed, [Context.user(id: 'z'), Context(type: 'organization', identifier: 'other')]),
          !matchesMembers,
        );
      });

      test('$comparer ignores a context without an identifier beside an identified one', () {
        final contexts = [Context(type: 'user', identifier: ''), Context.user(id: 'a')];

        expect(matches(comparer, members, contexts), matchesMembers);
      });

      test('$comparer never matches without a readable member list', () {
        for (final condition in <Map<String, dynamic>>[
          {},
          {'values': null},
          {'values': 7, 'value': null},
          {
            'values': [null],
          },
          {
            'values': [
              {'id': 'a'},
            ],
          },
          {
            'values': [
              {'identifier': 'z', 'type': 'user'},
              <String, dynamic>{},
            ],
          },
        ]) {
          final segment = {'selector': 'segment', 'comparer': comparer, ...condition};

          expect(matchesCondition(segment, [Context.user(id: 'a')]), isFalse, reason: '$condition');
        }
      });

      test('$comparer leaves a context rule with an empty value list unmatched', () {
        final condition = {'selector': 'context', 'comparer': comparer, 'values': <dynamic>[]};

        expect(matchesCondition(condition, [Context.user(id: 'a')]), isFalse);
      });

      test('$comparer never matches without a context', () {
        expect(matches(comparer, members, const []), isFalse);
        expect(matches(comparer, members, [Context(type: 'user', identifier: '')]), isFalse);
      });
    }
  });
}
