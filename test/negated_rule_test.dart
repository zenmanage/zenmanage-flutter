import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/src/context/context.dart';
import 'package:zenmanage/src/rule_engine.dart';

/// A negated comparer is the opposite of its positive form whenever there is
/// something to compare.
void main() {
  final engine = RuleEngine();

  const positive = ['equal', 'equals', 'in', 'IN'];
  const negated = ['notequal', 'not_equals', 'notin', 'not_in', 'NOT-IN'];
  const otherContextComparers = [
    'contains',
    'notcontains',
    'startswith',
    'notstartswith',
    'endswith',
    'notendswith',
    'regex',
    'notregex',
  ];

  bool matchesCondition(
    Map<String, dynamic> condition,
    List<Context> contexts,
  ) {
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

    return engine
        .evaluateFlag(
          flagKey: 'flag',
          rulesJson: rulesJson,
          contexts: contexts,
        )!
        .value as bool;
  }

  bool matchesContextRule(
    String comparer,
    List<dynamic> values,
    List<Context> contexts,
  ) =>
      matchesCondition(
        {'selector': 'context', 'comparer': comparer, 'values': values},
        contexts,
      );

  Map<String, dynamic> user(String identifier) =>
      {'identifier': identifier, 'type': 'user'};

  Map<String, dynamic> organization(String identifier) =>
      {'identifier': identifier, 'type': 'organization'};

  Context acme() => Context.organization(id: 'acme');

  /// Asserts that every positive comparer returns [isListed] and every negated
  /// one the opposite.
  void expectListed(
    List<dynamic> values,
    List<Context> contexts,
    bool isListed,
  ) {
    for (final comparer in positive) {
      expect(
        matchesContextRule(comparer, values, contexts),
        isListed,
        reason: '$comparer $values $contexts',
      );
    }
    for (final comparer in negated) {
      expect(
        matchesContextRule(comparer, values, contexts),
        !isListed,
        reason: '$comparer $values $contexts',
      );
    }
  }

  group('attribute rules', () {
    // Both the current shape and the legacy one, where the selector is the key.
    final shapes = <String, Map<String, dynamic>>{
      'attribute selector': {
        'selector': 'attribute',
        'selector_subtype': 'groups',
      },
      'legacy selector': {'selector': 'groups'},
    };

    for (final shape in shapes.entries) {
      bool matches(
        String comparer,
        List<String> values,
        Map<String, dynamic> attributes,
      ) =>
          matchesCondition(
            {...shape.value, 'comparer': comparer, 'values': values},
            [Context.user(id: 'alice', attributes: attributes)],
          );

      test('${shape.key}: any of several attribute values counts', () {
        const attributes = <String, dynamic>{
          'groups': ['staff', 'beta'],
        };
        const expectations = <(String, List<String>, bool)>[
          ('in', ['staff'], true),
          ('notin', ['staff'], false),
          ('notin', ['ops'], true),
          ('notin', ['ops', 'beta'], false),
          ('equal', ['staff'], true),
          ('equal', ['beta'], true),
          ('notequal', ['beta'], false),
          ('notequal', ['ops'], true),
          ('contains', ['bet'], true),
          ('notcontains', ['bet'], false),
          ('startswith', ['bet'], true),
          ('notstartswith', ['bet'], false),
          ('endswith', ['eta'], true),
          ('notendswith', ['eta'], false),
          ('regex', ['^bet'], true),
          ('notregex', ['^bet'], false),
          ('NOT_IN', ['beta'], false),
        ];

        for (final (comparer, values, expected) in expectations) {
          expect(
            matches(comparer, values, attributes),
            expected,
            reason: '$comparer $values',
          );
        }
      });

      test('${shape.key}: a missing or empty attribute matches only negations',
          () {
        const expectations = <String, bool>{
          'equal': false,
          'in': false,
          'contains': false,
          'startswith': false,
          'endswith': false,
          'regex': false,
          'notequal': true,
          'notin': true,
          'notcontains': true,
          'notstartswith': true,
          'notendswith': true,
          'notregex': true,
          'not_equals': true,
          'notEqual': true,
          'NotIn': true,
          'NOT_CONTAINS': true,
          'not-starts-with': true,
          'NOTENDSWITH': true,
        };

        for (final attributes in <Map<String, dynamic>>[
          {},
          {'groups': null},
          {'groups': <String>[]},
        ]) {
          for (final entry in expectations.entries) {
            expect(
              matches(entry.key, const ['staff'], attributes),
              entry.value,
              reason: '${entry.key} $attributes',
            );
          }
        }
      });

      test('${shape.key}: isnull matches a missing attribute', () {
        expect(matches('isnull', const ['staff'], const {}), isTrue);
        expect(matches('notnull', const ['staff'], const {}), isFalse);
      });
    }

    test('isnull matches an attribute with an empty value list', () {
      bool matches(String comparer) => matchesCondition(
            {
              'selector': 'attribute',
              'selector_subtype': 'groups',
              'comparer': comparer,
              'values': <String>[],
            },
            [
              Context.user(id: 'alice', attributes: {'groups': <String>[]}),
            ],
          );

      expect(matches('isnull'), isTrue);
      expect(matches('notnull'), isFalse);
    });
  });

  group('context rules', () {
    test('compare the targets of the context type', () {
      final targets = [user('alice')];

      expectListed(targets, [Context.user(id: 'alice')], true);
      expectListed(targets, [Context.user(id: 'bob')], false);
      expectListed(targets, [acme()], false);
      expectListed(targets, [Context.organization(id: 'alice')], false);
    });

    test('apply an untyped target to every context type', () {
      expectListed(
        [
          {'identifier': 'alice'},
        ],
        [Context.organization(id: 'alice')],
        true,
      );
      expectListed(const ['alice'], [Context.organization(id: 'alice')], true);
      expectListed(
        [
          {'identifier': 'acme', 'type': null},
          user('alice'),
        ],
        [acme()],
        true,
      );
    });

    test('never match a listed context with a negated comparer', () {
      final targets = [user('alice'), user('bob')];

      for (final identifier in ['alice', 'bob']) {
        expectListed(targets, [Context.user(id: identifier)], true);
      }
      expectListed(targets, [Context.user(id: 'carol')], false);
    });

    test('check every context, in either order', () {
      final targets = [user('alice')];

      for (final other in [Context.user(id: 'bob'), acme()]) {
        final listed = Context.user(id: 'alice');

        expectListed(targets, [other, listed], true);
        expectListed(targets, [listed, other], true);
      }
      expectListed(targets, [Context.user(id: 'bob'), acme()], false);
    });

    test('match across context types', () {
      final targets = [user('alice'), organization('acme')];

      expectListed(targets, [Context.user(id: 'bob'), acme()], true);
      expectListed(
        targets,
        [Context.user(id: 'bob'), Context.organization(id: 'other')],
        false,
      );
    });

    test('ignore a context without an identifier beside an identified one', () {
      final targets = [user('alice')];
      final anonymous = Context(type: 'user', identifier: '');

      expectListed(targets, [anonymous, Context.user(id: 'alice')], true);
      expectListed(targets, [anonymous, acme()], false);
    });

    test('match nothing without an identified context', () {
      for (final contexts in <List<Context>>[
        [],
        [Context(type: 'user', identifier: '')],
        [
          Context(type: 'user', identifier: ''),
          Context(type: 'organization', identifier: ''),
        ],
      ]) {
        for (final comparer in [
          ...positive,
          ...negated,
          ...otherContextComparers,
        ]) {
          for (final targets in [
            [user('alice')],
            [organization('acme')],
          ]) {
            expect(
              matchesContextRule(comparer, targets, contexts),
              isFalse,
              reason: '$comparer $targets $contexts',
            );
          }
        }
      }
    });

    test('match nothing without targets', () {
      for (final condition in <Map<String, dynamic>>[
        {},
        {'values': null},
        {'values': <dynamic>[]},
        {
          'values': [<String, dynamic>{}],
        },
        {
          'values': [user('')],
        },
        {'value': <dynamic>[]},
      ]) {
        for (final comparer in [
          ...positive,
          ...negated,
          ...otherContextComparers,
        ]) {
          for (final context in [Context.user(id: 'alice'), acme()]) {
            expect(
              matchesCondition(
                {'selector': 'context', 'comparer': comparer, ...condition},
                [context],
              ),
              isFalse,
              reason: '$comparer $condition $context',
            );
          }
        }
      }
    });

    test('keep other comparers unmatched without a target of a listed type',
        () {
      for (final comparer in otherContextComparers) {
        expect(
          matchesContextRule(comparer, [user('alice')], [acme()]),
          isFalse,
          reason: comparer,
        );
      }
    });

    test('negate other comparers over every applicable target', () {
      final targets = [user('alice'), user('bob')];

      for (final comparer in ['contains', 'startswith', 'endswith', 'regex']) {
        for (final (id, listed) in [('alice', true), ('bob', true), ('carol', false)]) {
          final contexts = [Context.user(id: id)];

          expect(
            matchesContextRule(comparer, targets, contexts),
            listed,
            reason: '$comparer $id',
          );
          expect(
            matchesContextRule('not$comparer', targets, contexts),
            !listed,
            reason: 'not$comparer $id',
          );
        }
      }
    });

    test('split the targets of in and notin at commas', () {
      final targets = [user('alice, bob')];
      final bob = [Context.user(id: 'bob')];

      expect(matchesContextRule('in', targets, bob), isTrue);
      expect(matchesContextRule('notin', targets, bob), isFalse);
      expect(matchesContextRule('equal', targets, bob), isFalse);
      expect(matchesContextRule('notequal', targets, bob), isTrue);
    });

    test('are matched through the legacy attribute shape', () {
      bool matches(String operator) => matchesCondition(
            {
              'attribute': 'context',
              'operator': operator,
              'value': {'identifier': 'alice', 'type': 'user'},
            },
            [acme()],
          );

      expect(matches('equal'), isFalse);
      expect(matches('notequal'), isTrue);
    });
  });
}
