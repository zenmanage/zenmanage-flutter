import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenmanage/src/context/context.dart';
import 'package:zenmanage/src/rule_engine.dart';

/// Reference buckets are what the Zenmanage API computes:
/// `crc32b(salt + ':' + identifier) % 100` over the UTF-8 bytes.
void main() {
  final engine = RuleEngine();

  bool inRollout(String salt, String identifier, int percentage) {
    final rulesJson = jsonEncode({
      'flags': [
        {
          'key': 'new-dashboard',
          'type': 'boolean',
          'target': {
            'value': {
              'value': {'boolean': false}
            }
          },
          'rules': <dynamic>[],
          'rollout': {
            'percentage': percentage,
            'salt': salt,
            'target': {
              'value': {
                'value': {'boolean': true}
              }
            },
            'rules': <dynamic>[],
          },
        }
      ],
    });

    return engine.evaluateFlag(
      flagKey: 'new-dashboard',
      rulesJson: rulesJson,
      contexts: <Context>[Context.user(id: identifier)],
    )!.isEnabled();
  }

  group('rollout bucketing', () {
    final vectors = <({String name, String salt, String id, int bucket})>[
      (name: 'ASCII', salt: 'abc123', id: 'ctx-beta', bucket: 3),
      (name: 'ASCII', salt: 'abc123', id: 'ctx-alpha', bucket: 54),
      (name: 'ASCII', salt: 'abc123', id: 'user-123', bucket: 38),
      (name: 'two-byte identifier', salt: 'abc123', id: 'user-é', bucket: 49),
      (name: 'two-byte identifier', salt: 'abc123', id: 'José', bucket: 82),
      (name: 'three-byte identifier', salt: 'abc123', id: '用户-1', bucket: 98),
      (
        name: 'surrogate pair identifier',
        salt: 'abc123',
        id: 'user-😀',
        bucket: 70
      ),
      (
        name: 'combining mark identifier',
        salt: 'abc123',
        id: 'user-e\u0301',
        bucket: 9
      ),
      (name: 'non-ASCII salt', salt: 'salt-ü', id: 'ctx-alpha', bucket: 23),
      (name: 'non-Latin salt', salt: '盐-1', id: 'ctx-alpha', bucket: 20),
    ];

    for (final v in vectors) {
      test('${v.name}: "${v.salt}:${v.id}" lands in bucket ${v.bucket}', () {
        // A context is in a rollout when its bucket is below the percentage,
        // so these two results together pin the exact bucket.
        expect(inRollout(v.salt, v.id, v.bucket), isFalse);
        expect(inRollout(v.salt, v.id, v.bucket + 1), isTrue);
      });
    }
  });
}
