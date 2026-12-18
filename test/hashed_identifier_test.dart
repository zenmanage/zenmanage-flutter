import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zenmanage/src/api_client.dart';
import 'package:zenmanage/src/cache/in_memory_cache.dart';
import 'package:zenmanage/src/cache/shared_preferences_cache.dart';
import 'package:zenmanage/src/context/context.dart';
import 'package:zenmanage/src/exceptions/exceptions.dart';
import 'package:zenmanage/src/flag/flag_manager.dart';
import 'package:zenmanage/src/identifier_matching.dart';
import 'package:zenmanage/src/rule_engine.dart';

/// A rules file with an `identifier_hash` marker lists the identifiers of
/// context and segment rules as the lowercase hex of
/// `SHA-256(UTF-8(salt + ":" + identifier))`. The SDK hashes the evaluating
/// context's identifier the same way before it compares.
const salt = '0123456789abcdef0123456789abcdef';

// Digests from the format spec (Linear: "Hashed identifier format for flag JSON").
const userDigest = '713c00343f48e46d8df004d15f113adefc282f0ee4f911978ac1e5eee565dd63';
const aliceDigest = 'b1e9eb041fcabf4b96691134e65f11b0d6b22a2783af6f57bb588e921671fe2a';
const upperAliceDigest = '8604eedc393f685684a24591a7db2341900a115bf77872b0a38d2c4553c359de';
const unicodeDigest = 'bc8f579e2970c047f464d0be6675fda9c079e6ecb9393065b8502fec30ecaa2b';
const spaceUserDigest = '72e6d1fd45e32ea0a198ddcdf216ffaeddc9c6071e202c4fe746752ecc1f9da4';

const sha256Marker = {'algorithm': 'sha256', 'salt': salt};

/// A one-flag rules file with a single rule. The flag is `false` unless the
/// rule matches.
String rulesFile({
  required Map<String, dynamic> criteria,
  Object? marker,
  bool withMarker = true,
}) {
  return jsonEncode({
    'version': '2026-02-24',
    if (withMarker && marker != null) 'identifier_hash': marker,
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
            'criteria': criteria,
            'value': {
              'value': {'boolean': true},
            },
          },
        ],
      },
    ],
  });
}

Map<String, dynamic> contextRule(String comparer, List<Map<String, dynamic>> values) =>
    {'selector': 'context', 'selector_subtype': null, 'comparer': comparer, 'values': values};

Map<String, dynamic> segmentRule(String comparer, List<Map<String, dynamic>> values) =>
    {'selector': 'segment', 'selector_subtype': null, 'comparer': comparer, 'values': values};

Map<String, dynamic> member(String identifier, [String? type = 'user']) =>
    {'identifier': identifier, 'type': type};

void main() {
  final engine = RuleEngine();

  bool matches(String rulesJson, List<Context>? contexts) =>
      engine.evaluateFlag(flagKey: 'flag', rulesJson: rulesJson, contexts: contexts)!.value as bool;

  bool matchesRule(
    Map<String, dynamic> criteria,
    List<Context>? contexts, {
    Object? marker = sha256Marker,
  }) =>
      matches(rulesFile(criteria: criteria, marker: marker), contexts);

  group('IdentifierMatching', () {
    String? digestOf(String identifier) =>
        const IdentifierMatching.sha256(salt: salt).listedForm(identifier);

    test('hashes the salt, a colon, then the identifier, as lowercase hex', () {
      expect(digestOf('user-123'), userDigest);
      expect(digestOf('alice@example.com'), aliceDigest);
    });

    test('does not normalize the identifier', () {
      expect(digestOf('Alice@example.com'), upperAliceDigest);
      expect(digestOf(' user-123'), spaceUserDigest);
      expect(digestOf(' user-123'), isNot(digestOf('user-123')));
    });

    test('hashes UTF-8 bytes, so a multi-byte identifier and an emoji match the API', () {
      expect(digestOf('jürgen-😀'), unicodeDigest);
    });

    test('encodes a lone surrogate as U+FFFD', () {
      final lone = String.fromCharCodes([0x75, 0xD800, 0x76]);
      expect(digestOf(lone), digestOf('u�v'));
    });

    test('uses the salt as text and never decodes it', () {
      // The same characters as hex or base64 would decode to different bytes.
      final a = const IdentifierMatching.sha256(salt: 'deadbeef').listedForm('x');
      final b = const IdentifierMatching.sha256(salt: 'DEADBEEF').listedForm('x');
      expect(a, isNot(b));
    });

    test('a raw file lists identifiers as they are', () {
      expect(IdentifierMatching.raw.listedForm('user-123'), 'user-123');
    });

    test('an unmatchable file lists nothing', () {
      expect(IdentifierMatching.unmatchable.listedForm('user-123'), isNull);
    });

    group('fromPayload', () {
      test('no marker is raw', () {
        expect(IdentifierMatching.fromPayload({'flags': []}).isRaw, isTrue);
      });

      test('a null marker is raw', () {
        expect(IdentifierMatching.fromPayload({'identifier_hash': null, 'flags': []}).isRaw, isTrue);
      });

      test('sha256 with a salt is read', () {
        final matching = IdentifierMatching.fromPayload({'identifier_hash': sha256Marker});
        expect(matching.isRaw, isFalse);
        expect(matching.isUnmatchable, isFalse);
        expect(matching.listedForm('user-123'), userDigest);
      });

      test('ignores unknown fields on the marker', () {
        final matching = IdentifierMatching.fromPayload({
          'identifier_hash': {...sha256Marker, 'iterations': 3},
        });
        expect(matching.listedForm('user-123'), userDigest);
      });

      for (final entry in <String, Object?>{
        'unknown algorithm': {'algorithm': 'sha512', 'salt': salt},
        'algorithm in another case': {'algorithm': 'SHA256', 'salt': salt},
        'no algorithm': {'salt': salt},
        'no salt': {'algorithm': 'sha256'},
        'empty salt': {'algorithm': 'sha256', 'salt': ''},
        'numeric salt': {'algorithm': 'sha256', 'salt': 12345},
        'null salt': {'algorithm': 'sha256', 'salt': null},
        'marker that is not an object': 'sha256',
        'marker that is a list': [1, 2],
        'empty marker': <String, dynamic>{},
      }.entries) {
        test('${entry.key} is unmatchable', () {
          expect(IdentifierMatching.fromPayload({'identifier_hash': entry.value}).isUnmatchable, isTrue);
        });
      }

      test('toString never includes the salt', () {
        expect(const IdentifierMatching.sha256(salt: salt).toString(), isNot(contains(salt)));
      });
    });
  });

  group('context rules against a hashed file', () {
    test('equal matches the context whose digest is listed', () {
      final rule = contextRule('equal', [member(userDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'user-124')]), isFalse);
    });

    test('the raw identifier no longer matches a hashed list', () {
      final rule = contextRule('equal', [member('user-123')]);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isFalse);
    });

    test('notequal matches everyone but the listed context', () {
      final rule = contextRule('notequal', [member(userDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isFalse);
      expect(matchesRule(rule, [Context.user(id: 'someone-else')]), isTrue);
    });

    test('in reads a list of digests', () {
      final rule = contextRule('in', [member(userDigest), member(aliceDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'alice@example.com')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'bob@example.com')]), isFalse);
    });

    test('a digest is never read as a comma-separated list: the digests are separate entries', () {
      // The API hashes each identifier it lists as a whole, so no entry holds two digests.
      final joined = contextRule('in', [member('$userDigest,$aliceDigest')]);
      expect(matchesRule(joined, [Context.user(id: 'user-123')]), isFalse);
      expect(matchesRule(joined, [Context.user(id: 'alice@example.com')]), isFalse);

      final negated = contextRule('notin', [member('$userDigest,$aliceDigest')]);
      expect(matchesRule(negated, [Context.user(id: 'user-123')]), isTrue);
    });

    test('an identifier with a comma is hashed whole, as the API lists it', () {
      final wholeDigest = const IdentifierMatching.sha256(salt: salt).listedForm('a,b')!;
      final rule = contextRule('in', [member(wholeDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'a,b')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'a')]), isFalse);
    });

    test('notin matches everyone outside the list', () {
      final rule = contextRule('notin', [member(userDigest), member(aliceDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'alice@example.com')]), isFalse);
      expect(matchesRule(rule, [Context.user(id: 'bob@example.com')]), isTrue);
    });

    test('is case sensitive, as the raw comparison is', () {
      final rule = contextRule('equal', [member(aliceDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'Alice@example.com')]), isFalse);
      expect(matchesRule(contextRule('equal', [member(upperAliceDigest)]), [Context.user(id: 'Alice@example.com')]), isTrue);
    });

    test('matches a multi-byte identifier', () {
      final rule = contextRule('equal', [member(unicodeDigest)]);
      expect(matchesRule(rule, [Context.user(id: 'jürgen-😀')]), isTrue);
    });

    test('does not trim the identifier', () {
      final rule = contextRule('equal', [member(spaceUserDigest)]);
      expect(matchesRule(rule, [Context.user(id: ' user-123')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isFalse);
    });

    test('keeps the type filter: the type stays readable', () {
      final rule = contextRule('equal', [member(userDigest, 'organization')]);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isFalse);
      expect(matchesRule(rule, [Context.organization(id: 'user-123')]), isTrue);
    });

    test('an entry with no type applies to every context type', () {
      final rule = contextRule('equal', [member(userDigest, null)]);
      expect(matchesRule(rule, [Context.account(id: 'user-123')]), isTrue);
    });

    test('with several contexts, any listed one matches equal and none matches notequal', () {
      final contexts = [Context.user(id: 'someone-else'), Context.organization(id: 'user-123')];
      expect(matchesRule(contextRule('equal', [member(userDigest, null)]), contexts), isTrue);
      expect(matchesRule(contextRule('notequal', [member(userDigest, null)]), contexts), isFalse);
    });

    test('a rule with a digest from another salt matches nobody', () {
      final rule = contextRule('equal', [member(userDigest)]);
      final other = {'algorithm': 'sha256', 'salt': 'ffffffffffffffffffffffffffffffff'};
      expect(matchesRule(rule, [Context.user(id: 'user-123')], marker: other), isFalse);
    });

    for (final comparer in ['contains', 'startswith', 'endswith', 'regex', 'notcontains', 'notstartswith', 'notregex', 'gt', 'isnull', 'notnull']) {
      test('$comparer needs the text of an identifier, so it matches nothing', () {
        final rule = contextRule(comparer, [member(aliceDigest)]);
        expect(matchesRule(rule, [Context.user(id: 'alice@example.com')]), isFalse);
        expect(matchesRule(rule, [Context.user(id: 'bob@example.com')]), isFalse);
      });
    }
  });

  group('segment rules against a hashed file', () {
    final members = [member(userDigest), member(aliceDigest), member(spaceUserDigest, null)];

    test('in counts every member, whatever its order', () {
      final rule = segmentRule('in', members.reversed.toList());
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'alice@example.com')]), isTrue);
      expect(matchesRule(rule, [Context.user(id: 'bob@example.com')]), isFalse);
    });

    test('a lookup value with no type matches any context type', () {
      final rule = segmentRule('equal', members);
      expect(matchesRule(rule, [Context.organization(id: ' user-123')]), isTrue);
    });

    test('a typed member only matches a context of that type', () {
      final rule = segmentRule('in', members);
      expect(matchesRule(rule, [Context.organization(id: 'user-123')]), isFalse);
    });

    test('notin matches everyone outside the segment', () {
      final rule = segmentRule('notin', members);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isFalse);
      expect(matchesRule(rule, [Context.user(id: 'bob@example.com')]), isTrue);
    });

    test('an empty segment leaves everyone outside it, as it does for raw identifiers', () {
      expect(matchesRule(segmentRule('notin', []), [Context.user(id: 'user-123')]), isTrue);
      expect(matchesRule(segmentRule('in', []), [Context.user(id: 'user-123')]), isFalse);
    });

    test('a non-membership comparer matches nothing', () {
      final rule = segmentRule('contains', members);
      expect(matchesRule(rule, [Context.user(id: 'user-123')]), isFalse);
    });
  });

  group('a context with no identifier', () {
    for (final comparer in ['equal', 'in', 'notequal', 'notin']) {
      test('matches no context rule: $comparer', () {
        final rule = contextRule(comparer, [member(userDigest)]);
        expect(matchesRule(rule, [Context.user(id: '')]), isFalse);
        expect(matchesRule(rule, null), isFalse);
        expect(matchesRule(rule, const <Context>[]), isFalse);
      });

      test('matches no segment rule: $comparer', () {
        final rule = segmentRule(comparer, [member(userDigest)]);
        expect(matchesRule(rule, [Context.user(id: '')]), isFalse);
        expect(matchesRule(rule, null), isFalse);
      });
    }

    test('is never hashed: the digest of "" is not a match', () {
      final emptyDigest = const IdentifierMatching.sha256(salt: salt).listedForm('')!;
      final rule = contextRule('equal', [member(emptyDigest, null)]);
      expect(matchesRule(rule, [Context.user(id: '')]), isFalse);
    });

    test('still lets attribute rules and the flag target work', () {
      final rule = {
        'selector': 'attribute',
        'selector_subtype': 'plan',
        'comparer': 'equal',
        'values': [member('pro', null)],
      };
      expect(matchesRule(rule, [Context(type: 'user', identifier: '', attributes: {'plan': 'pro'})]), isTrue);
      expect(matchesRule(rule, null), isFalse);
    });

    test('skips an identified context only when it has no identifier of its own', () {
      final rule = contextRule('equal', [member(userDigest, null)]);
      expect(matchesRule(rule, [Context.user(id: ''), Context.organization(id: 'user-123')]), isTrue);
    });
  });

  group('a marker this release cannot use', () {
    final unusable = <String, Object?>{
      'an unknown algorithm': {'algorithm': 'sha3-256', 'salt': salt},
      'no salt': {'algorithm': 'sha256'},
      'an empty salt': {'algorithm': 'sha256', 'salt': ''},
      'a salt that is not text': {'algorithm': 'sha256', 'salt': 42},
      'a marker that is not an object': 'sha256',
    };

    for (final entry in unusable.entries) {
      for (final comparer in ['equal', 'in', 'notequal', 'notin']) {
        test('${entry.key}: no context rule matches, $comparer included', () {
          final rule = contextRule(comparer, [member(userDigest)]);
          expect(matchesRule(rule, [Context.user(id: 'user-123')], marker: entry.value), isFalse);
          expect(matchesRule(rule, [Context.user(id: 'someone-else')], marker: entry.value), isFalse);
        });

        test('${entry.key}: no segment rule matches, $comparer included', () {
          final rule = segmentRule(comparer, [member(userDigest)]);
          expect(matchesRule(rule, [Context.user(id: 'user-123')], marker: entry.value), isFalse);
          expect(matchesRule(rule, [Context.user(id: 'someone-else')], marker: entry.value), isFalse);
        });
      }

      test('${entry.key}: an empty segment does not match everyone outside it', () {
        expect(matchesRule(segmentRule('notin', []), [Context.user(id: 'x')], marker: entry.value), isFalse);
      });

      test('${entry.key}: attribute rules and the flag target still work', () {
        final rule = {
          'selector': 'attribute',
          'selector_subtype': 'plan',
          'comparer': 'equal',
          'values': [member('pro', null)],
        };
        final context = Context.user(id: 'user-123', attributes: {'plan': 'pro'});
        expect(matchesRule(rule, [context], marker: entry.value), isTrue);
      });
    }

    test('the flag value is still served: the target and the default stand', () {
      final json = rulesFile(
        criteria: contextRule('equal', [member(userDigest)]),
        marker: {'algorithm': 'sha3-256', 'salt': salt},
      );
      final flag = engine.evaluateFlag(
        flagKey: 'flag',
        rulesJson: json,
        contexts: [Context.user(id: 'user-123')],
      );
      expect(flag, isNotNull);
      expect(flag!.value, false);
    });
  });

  group('the warning for a marker this release cannot use', () {
    String file(Object? marker) => rulesFile(criteria: contextRule('equal', [member(userDigest)]), marker: marker);

    late List<String> warnings;
    late RuleEngine watching;

    setUp(() {
      warnings = <String>[];
      watching = RuleEngine(onWarning: warnings.add);
    });

    void read(String json) => watching.evaluateFlag(
          flagKey: 'flag',
          rulesJson: json,
          contexts: [Context.user(id: 'user-123')],
        );

    test('is logged once for a file, however many flags are read', () {
      final json = file({'algorithm': 'sha3-256', 'salt': salt});
      for (var i = 0; i < 5; i++) {
        read(json);
      }
      watching.evaluateAllFlags(rulesJson: json, contexts: [Context.user(id: 'user-123')]);

      expect(warnings, hasLength(1));
      expect(warnings.single, contains('sha3-256'));
    });

    test('never includes the salt', () {
      read(file({'algorithm': 'sha3-256', 'salt': salt}));
      expect(warnings.single, isNot(contains(salt)));
    });

    test('is logged again for a marker that is unusable in another way', () {
      // The same algorithm, a different problem: each file is reported.
      read(file({'algorithm': 'sha256'}));
      read(file({'algorithm': 'sha256', 'salt': ''}));
      read(file({'algorithm': 'sha256', 'salt': 42}));

      expect(warnings, hasLength(3));
    });

    test('is logged again when the marker is back after a usable file', () {
      final unusable = file({'algorithm': 'sha512', 'salt': salt});
      read(unusable);
      read(file(sha256Marker));
      read(unusable);

      expect(warnings, hasLength(2));
    });

    test('is not logged for a usable marker or a file with no marker', () {
      read(file(sha256Marker));
      read(file(null));

      expect(warnings, isEmpty);
    });
  });

  group('a file with no marker', () {
    test('compares raw identifiers, exactly as before', () {
      final rule = contextRule('equal', [member('user-123')]);
      final json = rulesFile(criteria: rule, withMarker: false);
      expect(matches(json, [Context.user(id: 'user-123')]), isTrue);
      expect(matches(json, [Context.user(id: 'user-124')]), isFalse);
    });

    test('a null marker is no marker', () {
      final json = jsonEncode({
        'identifier_hash': null,
        'flags': jsonDecode(rulesFile(criteria: contextRule('equal', [member('user-123')]), withMarker: false))['flags'],
      });
      expect(matches(json, [Context.user(id: 'user-123')]), isTrue);
    });

    test('other comparers still read the identifier text', () {
      final rule = contextRule('startswith', [member('user-', null)]);
      final json = rulesFile(criteria: rule, withMarker: false);
      expect(matches(json, [Context.user(id: 'user-123')]), isTrue);
    });
  });

  group('rollouts against a hashed file', () {
    // `crc32b("abc123:user-123") % 100` is 38, so 40% includes this identifier
    // and 30% does not. The digest is never what is bucketed.
    String rolloutFile(int percentage, {Object? marker = sha256Marker}) => jsonEncode({
          if (marker != null) 'identifier_hash': marker,
          'flags': [
            {
              'key': 'flag',
              'type': 'boolean',
              'target': {
                'value': {
                  'value': {'boolean': false},
                },
              },
              'rules': <dynamic>[],
              'rollout': {
                'percentage': percentage,
                'salt': 'abc123',
                'target': {
                  'value': {
                    'value': {'boolean': true},
                  },
                },
                'rules': <dynamic>[],
              },
            },
          ],
        });

    test('bucket on the raw identifier of the evaluating context', () {
      expect(matches(rolloutFile(40), [Context.user(id: 'user-123')]), isTrue);
      expect(matches(rolloutFile(30), [Context.user(id: 'user-123')]), isFalse);
    });

    test('bucket the same with and without the marker', () {
      for (final id in ['user-123', 'ctx-alpha', 'ctx-beta', 'jürgen-😀']) {
        for (final percentage in [10, 40, 60, 90]) {
          expect(
            matches(rolloutFile(percentage), [Context.user(id: id)]),
            matches(rolloutFile(percentage, marker: null), [Context.user(id: id)]),
            reason: '$id at $percentage%',
          );
        }
      }
    });

    test('still bucket when the marker cannot be used', () {
      final unusable = {'algorithm': 'sha3-256', 'salt': salt};
      expect(matches(rolloutFile(40, marker: unusable), [Context.user(id: 'user-123')]), isTrue);
      expect(matches(rolloutFile(30, marker: unusable), [Context.user(id: 'user-123')]), isFalse);
    });
  });

  group('evaluateAllFlags against a hashed file', () {
    test('uses the marker of the file for every flag', () {
      final json = jsonEncode({
        'identifier_hash': sha256Marker,
        'flags': [
          for (final key in ['first', 'second'])
            {
              'key': key,
              'type': 'boolean',
              'target': {
                'value': {
                  'value': {'boolean': false},
                },
              },
              'rules': [
                {
                  'criteria': contextRule('equal', [member(userDigest)]),
                  'value': {
                    'value': {'boolean': true},
                  },
                },
              ],
            },
        ],
      });

      final flags = engine.evaluateAllFlags(rulesJson: json, contexts: [Context.user(id: 'user-123')]);
      expect(flags.map((f) => f.key), ['first', 'second']);
      expect(flags.every((f) => f.value == true), isTrue);

      final others = engine.evaluateAllFlags(rulesJson: json, contexts: [Context.user(id: 'someone-else')]);
      expect(others.every((f) => f.value == false), isTrue);
    });
  });

  group('FlagManager with a hashed file', () {
    final hashedFile = rulesFile(
      criteria: contextRule('in', [member(userDigest), member(aliceDigest)]),
      marker: sha256Marker,
    );
    final rawFile = rulesFile(
      criteria: contextRule('in', [member('user-123'), member('alice@example.com')]),
      withMarker: false,
    );

    setUp(() {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    FlagManager managerWith(_ScriptedApiClient api, cache, {int cacheTtl = 3600}) => FlagManager(
          apiClient: api,
          cache: cache,
          ruleEngine: RuleEngine(),
          cacheTtl: cacheTtl,
        );

    test('evaluates the hashed file it fetched', () async {
      final manager = managerWith(_ScriptedApiClient([hashedFile]), InMemoryCache());

      final flag = await manager.fork().withContext(Context.user(id: 'alice@example.com')).single('flag');
      expect(flag.value, true);

      final other = await manager.fork().withContext(Context.user(id: 'bob@example.com')).single('flag');
      expect(other.value, false);
    });

    test('reads a hashed file back from the saved rules, marker and flags together', () async {
      final cache = SharedPreferencesCache();

      // First start: the file is fetched and saved.
      final first = managerWith(_ScriptedApiClient([hashedFile]), cache);
      expect((await first.fork().withContext(Context.user(id: 'user-123')).single('flag')).value, true);

      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('zenmanage.v2.rules');
      expect(saved, isNotNull);
      expect(jsonDecode(saved!)['identifier_hash'], sha256Marker);

      // Next start with no network: only the saved file is available.
      final offline = managerWith(_ScriptedApiClient.failing(), SharedPreferencesCache());
      final match = await offline.fork().withContext(Context.user(id: 'alice@example.com')).single('flag');
      final miss = await offline.fork().withContext(Context.user(id: 'bob@example.com')).single('flag');
      final raw = await offline.fork().withContext(Context.user(id: 'user-123-unhashed')).single('flag');
      expect(match.value, true);
      expect(miss.value, false);
      expect(raw.value, false);
    });

    test('a saved file in the old key is not read', () async {
      SharedPreferences.setMockInitialValues({'zenmanage_rules': rawFile});

      final manager = managerWith(_ScriptedApiClient.failing(), SharedPreferencesCache());
      await expectLater(
        manager.fork().withContext(Context.user(id: 'user-123')).single('flag'),
        throwsA(isA<ZenmanageException>()),
      );
    });

    test('a fetch with no marker replaces the one that was kept, so raw comparison is back', () async {
      final api = _ScriptedApiClient([hashedFile, rawFile]);
      final manager = managerWith(api, InMemoryCache(), cacheTtl: 0);

      final hashed = await manager.fork().withContext(Context.user(id: 'user-123')).single('flag');
      expect(hashed.value, true);

      final raw = await manager.fork().withContext(Context.user(id: 'user-123')).single('flag');
      expect(raw.value, true);

      // The digest is not an identifier a raw file would list.
      final digestAsId = await manager.fork().withContext(Context.user(id: userDigest)).single('flag');
      expect(digestAsId.value, false);
      expect(api.fetches, 3);
    });

    test('a salt change takes effect with the new file', () async {
      const newSalt = 'ffffffffffffffffffffffffffffffff';
      final newDigest = const IdentifierMatching.sha256(salt: newSalt).listedForm('user-123')!;
      final rotated = rulesFile(
        criteria: contextRule('in', [member(newDigest)]),
        marker: {'algorithm': 'sha256', 'salt': newSalt},
      );

      final manager = managerWith(_ScriptedApiClient([hashedFile, rotated]), InMemoryCache(), cacheTtl: 0);
      expect((await manager.fork().withContext(Context.user(id: 'user-123')).single('flag')).value, true);
      expect((await manager.fork().withContext(Context.user(id: 'user-123')).single('flag')).value, true);
    });

    test('all() evaluates a hashed file', () async {
      final manager = managerWith(_ScriptedApiClient([hashedFile]), InMemoryCache());
      final flags = await manager.fork().withContext(Context.user(id: 'user-123')).all();
      expect(flags.single.value, true);
    });
  });
}

/// An [ApiClient] that serves the given rules files in turn (the last one
/// repeats), or fails every request.
class _ScriptedApiClient extends ApiClient {
  _ScriptedApiClient(this._bodies)
      : _fail = false,
        super(environmentToken: 'mob_test', enableUsageReporting: false);

  _ScriptedApiClient.failing()
      : _bodies = const [],
        _fail = true,
        super(environmentToken: 'mob_test', enableUsageReporting: false);

  final List<String> _bodies;
  final bool _fail;
  int fetches = 0;

  @override
  Future<Map<String, dynamic>> fetchRules({List<Context>? contexts}) async {
    if (_fail) {
      throw ApiException('offline');
    }
    final index = fetches < _bodies.length ? fetches : _bodies.length - 1;
    fetches++;
    return {'rules': _bodies[index]};
  }
}
