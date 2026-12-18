/// Rule engine for local flag evaluation
library;

import 'dart:convert';
import 'dart:developer' as developer;

import 'context/context.dart';
import 'flag/flag.dart';
import 'identifier_matching.dart';

/// Evaluates feature flag rules locally
///
/// Rules are fetched from the API and cached. This engine evaluates them
/// against the provided context for fast, sub-millisecond evaluation times.
class RuleEngine {
  /// Creates a rule engine. [onWarning] receives the warnings the engine has
  /// for the rules it reads; it defaults to `dart:developer`'s log.
  RuleEngine({void Function(String message)? onWarning})
      : _onWarning = onWarning ?? _logWarning;

  static final List<int> _crc32Table = _createCrc32Table();

  final void Function(String message) _onWarning;

  /// The marker last warned about, so a rules file this release can't match is
  /// reported once and not on every flag read.
  String? _warnedMarker;

  /// The comparers this SDK can apply, without separators. Each can also be
  /// negated with a `not` prefix.
  static const Set<String> _knownComparers = <String>{
    'equal',
    'equals',
    'contains',
    'in',
    'startswith',
    'endswith',
    'gt',
    'gte',
    'lt',
    'lte',
    'isnull',
    'notnull',
    'regex',
  };

  /// Evaluates a single flag against the given rules and context
  ///
  /// Returns the flag value or null if the flag is not found
  Flag? evaluateFlag({
    required String flagKey,
    required String rulesJson,
    List<Context>? contexts,
    dynamic defaultValue,
  }) {
    try {
      final payload = _decodePayload(rulesJson);
      if (payload == null) {
        return null;
      }

      final flagData = _findFlag(payload, flagKey);
      if (flagData == null) {
        return null;
      }
      final identifiers = _identifierMatching(payload);

      final selected = _selectTargetAndRules(
        flagData,
        contexts ?? const <Context>[],
      );

      final targetValue = _extractTypedValue(selected.target);
      final matched = _evaluateMatchingRule(
        selected.rules,
        contexts ?? const <Context>[],
        identifiers,
      );

      final value = matched != null
          ? _extractTypedValue(matched['value'])
          : targetValue;

      final resolved = value ?? defaultValue;
      if (resolved == null) {
        return null;
      }

      // When the caller's default stands in for a value that couldn't be read,
      // the flag takes the default's type, so the typed accessors return it.
      return Flag(
        key: flagKey,
        value: resolved,
        type: value == null ? _inferType(resolved) : flagData['type'].toString(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Evaluates all flags against the given rules
  ///
  /// Returns a list of all available flags
  List<Flag> evaluateAllFlags({
    required String rulesJson,
    List<Context>? contexts,
  }) {
    final flags = <Flag>[];

    try {
      final payload = _decodePayload(rulesJson);
      if (payload == null) {
        return flags;
      }

      final identifiers = _identifierMatching(payload);
      final normalized = _normalizeFlags(payload);
      for (final flagData in normalized) {
        final key = flagData['key'] as String?;
        if (key == null || key.isEmpty) {
          continue;
        }

        final selected = _selectTargetAndRules(
          flagData,
          contexts ?? const <Context>[],
        );
        final targetValue = _extractTypedValue(selected.target);
        final matched = _evaluateMatchingRule(
          selected.rules,
          contexts ?? const <Context>[],
          identifiers,
        );
        final resolved = matched != null
            ? _extractTypedValue(matched['value'])
            : targetValue;

        if (resolved == null) {
          continue;
        }

        flags.add(
          Flag(
            key: key,
            value: resolved,
            type: flagData['type'].toString(),
          ),
        );
      }
    } catch (_) {
      // Silently ignore parsing errors
    }

    return flags;
  }

  /// The marker that comes with the flags of [payload]. It is read from the
  /// same file the flags come from, never kept from another one.
  IdentifierMatching _identifierMatching(Map<String, dynamic> payload) {
    final identifiers = IdentifierMatching.fromPayload(payload);
    if (identifiers.isUnmatchable) {
      _warnUnmatchable(payload['identifier_hash']);
    } else {
      // A file that can be matched ends the report, so a later one that can't
      // is reported again.
      _warnedMarker = null;
    }
    return identifiers;
  }

  /// Warns that the rules list identifiers in a way this release can't match.
  /// Said once for a marker, not on every evaluation.
  void _warnUnmatchable(dynamic marker) {
    // Compared as a whole, so two markers with the same algorithm and a
    // different problem (no salt, an empty one) are each reported. The salt is
    // public, but it is not written to a log.
    final seen = jsonEncode(marker);
    if (_warnedMarker == seen) {
      return;
    }
    _warnedMarker = seen;

    final algorithm = marker is Map ? marker['algorithm'] : null;
    _onWarning(
      'The rules hash identifiers in a way this SDK release cannot match '
      '(algorithm: ${algorithm is String ? algorithm : 'none'}), so no context '
      'or segment rule will match. Upgrade the zenmanage SDK.',
    );
  }

  static void _logWarning(String message) {
    developer.log(message, name: 'zenmanage.rule_engine', level: 900); // warning
  }

  Map<String, dynamic>? _decodePayload(String rulesJson) {
    final decoded = jsonDecode(rulesJson);
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    return decoded;
  }

  Map<String, dynamic>? _findFlag(Map<String, dynamic> payload, String key) {
    final normalized = _normalizeFlags(payload);
    for (final flag in normalized) {
      if (flag['key'] == key) {
        return flag;
      }
    }
    return null;
  }

  /// The flags of a rules file that the SDK can read. A flag with no type is
  /// left out, so it is treated as missing and the caller's default is used.
  List<Map<String, dynamic>> _normalizeFlags(Map<String, dynamic> payload) {
    return _rawFlags(payload)
        .where((flag) => flag['type']?.toString().isNotEmpty ?? false)
        .toList();
  }

  List<Map<String, dynamic>> _rawFlags(Map<String, dynamic> payload) {
    final rawFlags = payload['flags'];
    if (rawFlags is List) {
      return rawFlags
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    if (rawFlags is Map) {
      return rawFlags.entries
          .where((e) => e.value is Map || e.value is bool || e.value is num || e.value is String)
          .map((entry) {
        final value = entry.value;
        if (value is Map) {
          final map = Map<String, dynamic>.from(value);
          if (map.containsKey('target') || map.containsKey('rules') || map.containsKey('rollout')) {
            map.putIfAbsent('key', () => entry.key.toString());
            return map;
          }

          // Simplified shape: {"value": ..., "type": ...} directly, without
          // the nested target/rules/rollout structure.
          final rawValue = map['value'];
          final declaredType = map['type']?.toString() ?? '';
          return <String, dynamic>{
            'key': entry.key.toString(),
            'target': <String, dynamic>{
              'value': <String, dynamic>{
                'value': rawValue,
              },
            },
            'type': declaredType.isEmpty ? _inferType(rawValue) : declaredType,
            'rules': const <Map<String, dynamic>>[],
          };
        }

        return <String, dynamic>{
          'key': entry.key.toString(),
          'target': <String, dynamic>{
            'value': <String, dynamic>{
              'value': value,
            },
          },
          'type': _inferType(value),
          'rules': const <Map<String, dynamic>>[],
        };
      }).toList();
    }

    return const <Map<String, dynamic>>[];
  }

  ({Map<String, dynamic>? target, List<Map<String, dynamic>> rules})
      _selectTargetAndRules(
    Map<String, dynamic> flag,
    List<Context> contexts,
  ) {
    Map<String, dynamic>? target = _asMap(flag['target']);
    var rules = _asMapList(flag['rules']);

    final rollout = _asMap(flag['rollout']);
    if (rollout != null) {
      final percentage = _toPercentage(rollout['percentage']);
      final salt = rollout['salt']?.toString() ?? '';
      final contextIdentifier = _resolveContextIdentifier(contexts);

      if (percentage != null && _isInBucket(salt, contextIdentifier, percentage)) {
        target = _asMap(rollout['target']) ?? target;
        final rolloutRules = _asMapList(rollout['rules']);
        if (rolloutRules.isNotEmpty) {
          rules = rolloutRules;
        }
      }
    }

    return (target: target, rules: rules);
  }

  Map<String, dynamic>? _evaluateMatchingRule(
    List<Map<String, dynamic>> rules,
    List<Context> contexts,
    IdentifierMatching identifiers,
  ) {
    if (rules.isEmpty) {
      return null;
    }

    final sorted = List<Map<String, dynamic>>.from(rules)
      ..sort((a, b) => (_toInt(a['position']) ?? 0).compareTo(_toInt(b['position']) ?? 0));

    for (final rule in sorted) {
      if (_ruleMatches(rule, contexts, identifiers)) {
        return rule;
      }
    }

    return null;
  }

  bool _ruleMatches(
    Map<String, dynamic> rule,
    List<Context> contexts,
    IdentifierMatching identifiers,
  ) {
    final criteria = _asMap(rule['criteria']);
    if (criteria != null) {
      return _conditionMatches(criteria, contexts, identifiers);
    }

    final clauses = rule['clauses'];
    if (clauses is List && clauses.isNotEmpty) {
      return clauses.whereType<Map>().every(
            (c) => _conditionMatches(Map<String, dynamic>.from(c), contexts, identifiers),
          );
    }

    return true;
  }

  bool _conditionMatches(
    Map<String, dynamic> condition,
    List<Context> contexts,
    IdentifierMatching identifiers,
  ) {
    // Supports both modern shape (selector/comparer/values) and legacy (attribute/operator/value).
    final selector = (condition['selector'] ?? condition['attribute'])?.toString();
    final subtype = (condition['selector_subtype'] ?? condition['selectorSubtype'])?.toString();
    final comparer = (condition['comparer'] ?? condition['operator'])?.toString();

    if (selector == null || comparer == null) {
      return false;
    }

    // Checked before any negation: the opposite of a comparer that can't be
    // applied would match everyone.
    if (!_isKnownComparer(comparer)) {
      return false;
    }

    final isIdentifierRule = selector == 'context' || selector == 'segment';

    // The file lists identifiers in a way this release can't match. Checked
    // before an empty segment and before any negation: the opposite of a rule
    // that can't be applied would match everyone.
    if (isIdentifierRule && identifiers.isUnmatchable) {
      return false;
    }

    // A digest only says whether two identifiers are the same, so no other
    // comparer means anything against a hashed list.
    if (isIdentifierRule && !identifiers.isRaw && _membershipComparer(comparer) == null) {
      return false;
    }

    final values = _extractConditionValues(condition);

    // Checked first: an empty segment has no values, and still has everyone outside it.
    if (selector == 'segment') {
      final matchesListed = _membershipComparer(comparer);
      if (matchesListed != null) {
        // A missing or unreadable member list isn't an empty segment: nothing matches it.
        return _isMemberList(condition, values) &&
            _membershipMatches(
              values,
              contexts,
              matchesListed,
              identifiers,
              (identifier, member) => identifier == member,
            );
      }
    }

    if (values.isEmpty && _requiresExpectedValue(comparer)) {
      return false;
    }

    if (selector == 'context') {
      final matchesListed = _membershipComparer(comparer);
      if (matchesListed != null) {
        // `in` and `notin` read each target as a comma-separated list.
        final operator = comparer.toLowerCase().endsWith('in') ? 'in' : 'equal';
        return _membershipMatches(
          values,
          contexts,
          matchesListed,
          identifiers,
          // A digest holds no comma, so a hashed list is compared as it is.
          identifiers.isRaw
              ? (identifier, target) => _evaluateOperator(operator, identifier, target)
              : (identifier, target) => identifier == target,
        );
      }
    }

    if (selector == 'context' || selector == 'segment') {
      final context = _resolveContextForType(contexts, values.map((v) => v.type).whereType<String>().toSet());
      if (context == null || context.identifier.isEmpty) {
        return false;
      }
      final applicable = values.where((v) => v.type == null || v.type == context.type);
      if (applicable.isEmpty) {
        return false;
      }
      // A negated comparer is the opposite of its positive form over all the targets,
      // so one target that differs can't match a context another target lists.
      final positive = _toPositiveComparer(comparer);
      final anyMatches = applicable.any(
        (v) => _evaluateOperator(positive ?? comparer, context.identifier, v.identifier),
      );
      return positive == null ? anyMatches : !anyMatches;
    }

    if (selector == 'attribute') {
      if (subtype == null || subtype.isEmpty) {
        return false;
      }

      final context = _resolveAnyContext(contexts);
      if (context == null) {
        return false;
      }

      final actual = context.attributes[subtype];
      if (actual == null) {
        if (comparer == 'isnull') return true;
        if (comparer == 'notnull') return false;
        return _toPositiveComparer(comparer) != null;
      }

      final actualValues = _toValueList(actual);
      if (comparer == 'isnull') {
        return actualValues.isEmpty || actualValues.every((v) => v == null || v.toString().isEmpty);
      }
      if (comparer == 'notnull') {
        return actualValues.any((v) => v != null && v.toString().isNotEmpty);
      }
      final positiveComparer = _toPositiveComparer(comparer);
      if (positiveComparer != null) {
        // Negated operator: condition passes only if no positive match exists.
        for (final actualValue in actualValues) {
          for (final expected in values) {
            if (_evaluateOperator(positiveComparer, actualValue, expected.identifier)) {
              return false;
            }
          }
        }
        return true;
      }
      for (final actualValue in actualValues) {
        for (final expected in values) {
          if (_evaluateOperator(comparer, actualValue, expected.identifier)) {
            return true;
          }
        }
      }

      return false;
    }

    // Legacy shorthand where selector stores attribute key directly.
    final context = _resolveAnyContext(contexts);
    if (context == null) {
      return false;
    }

    final actual = context.attributes[selector];
    if (actual == null) {
      if (comparer == 'isnull') return true;
      if (comparer == 'notnull') return false;
      return _toPositiveComparer(comparer) != null;
    }

    final actualValues = _toValueList(actual);
    final expectedValues = values.map((e) => e.identifier).toList();
    final legacyPositive = _toPositiveComparer(comparer);
    if (legacyPositive != null) {
      for (final actualValue in actualValues) {
        for (final expected in expectedValues) {
          if (_evaluateOperator(legacyPositive, actualValue, expected)) {
            return false;
          }
        }
      }
      return true;
    }
    for (final actualValue in actualValues) {
      for (final expected in expectedValues) {
        if (_evaluateOperator(comparer, actualValue, expected)) {
          return true;
        }
      }
    }

    return false;
  }

  bool _isKnownComparer(String comparer) {
    final normalized = comparer.toLowerCase().replaceAll(RegExp('[-_]'), '');
    return _knownComparers.contains(normalized) ||
        (normalized.startsWith('not') && _knownComparers.contains(normalized.substring(3)));
  }

  /// Whether a context or segment comparer matches the listed contexts (`true`) or
  /// everyone else (`false`). Null for a comparer that doesn't test membership.
  bool? _membershipComparer(String comparer) {
    switch (comparer.toLowerCase().replaceAll(RegExp('[-_]'), '')) {
      case 'equal':
      case 'equals':
      case 'in':
        return true;
      case 'notequal':
      case 'notequals':
      case 'notin':
        return false;
      default:
        return null;
    }
  }

  /// Whether every entry of a segment rule's values was read as a member.
  bool _isMemberList(Map<String, dynamic> condition, List<_ConditionValue> members) {
    final raw = condition['values'] ?? condition['value'];
    if (raw is List) {
      return !raw.contains(null) && members.length == raw.length;
    }
    return raw != null && members.length == 1;
  }

  /// Tests whether a `context` or `segment` rule lists any of the contexts. A target
  /// applies to a context of its type, or to every context when it has none. With several
  /// contexts, `equal` and `in` match when any of them is listed, and `notequal` and
  /// `notin` only when none is. Contexts without an identifier don't count, and without an
  /// identified context nothing matches, negated or not.
  ///
  /// Whether a context has an identifier is decided on the raw one. [isSame] is
  /// given the identifier in the form the file lists it in (see
  /// [IdentifierMatching.listedForm]), so a hashed file is compared digest to
  /// digest.
  bool _membershipMatches(
    List<_ConditionValue> targets,
    List<Context> contexts,
    bool matchesListed,
    IdentifierMatching identifiers,
    bool Function(String identifier, String target) isSame,
  ) {
    final identified = contexts.where((context) => context.identifier.isNotEmpty);
    if (identified.isEmpty) {
      return false;
    }

    final isListed = identified.any((context) {
      final listed = identifiers.listedForm(context.identifier);
      if (listed == null) {
        return false;
      }
      return targets.any(
        (t) => (t.type == null || t.type == context.type) && isSame(listed, t.identifier),
      );
    });

    return isListed == matchesListed;
  }

  List<_ConditionValue> _extractConditionValues(Map<String, dynamic> condition) {
    final values = condition['values'];
    if (values is List) {
      return values.map((value) {
        if (value is Map) {
          final map = Map<String, dynamic>.from(value);
          return _ConditionValue(
            identifier: map['identifier']?.toString() ?? '',
            type: map['type']?.toString(),
          );
        }
        return _ConditionValue(identifier: value.toString(), type: null);
      }).where((v) => v.identifier.isNotEmpty).toList();
    }

    final value = condition['value'];
    if (value is List) {
      return value.map((v) => _ConditionValue(identifier: v.toString(), type: null)).toList();
    }

    if (value != null) {
      if (value is Map) {
        return <_ConditionValue>[
          _ConditionValue(
            identifier: value['identifier']?.toString() ?? '',
            type: value['type']?.toString(),
          )
        ].where((v) => v.identifier.isNotEmpty).toList();
      }

      return <_ConditionValue>[
        _ConditionValue(identifier: value.toString(), type: null)
      ];
    }

    return const <_ConditionValue>[];
  }

  /// Returns the positive (non-negated) form of a negated comparer, or null
  /// if the comparer is already positive or is a special case (notnull, isnull).
  String? _toPositiveComparer(String comparer) {
    final normalized = comparer.toLowerCase().replaceAll('-', '_');
    if (normalized == 'notnull' || normalized == 'isnull') return null;
    if (normalized.startsWith('not_')) return normalized.substring(4);
    if (normalized.startsWith('not') && normalized.length > 3) return normalized.substring(3);
    return null;
  }

  bool _evaluateOperator(String operator, dynamic actual, String expectedRaw) {
    final normalized = operator.toLowerCase().replaceAll('-', '_');
    bool negate = false;
    String base;
    if (normalized.startsWith('not_')) {
      negate = true;
      base = normalized.substring(4);
    } else if (normalized.startsWith('not') && normalized.length > 3) {
      negate = true;
      base = normalized.substring(3);
    } else {
      base = normalized;
    }

    // Comparer names arrive in a few equivalent spellings (e.g. "equals" vs
    // "equal", "starts_with" vs "startswith") — collapse underscores so a
    // single set of switch cases handles all of them.
    final baseKey = base.replaceAll('_', '');

    bool result;
    switch (baseKey) {
      case 'equal':
      case 'equals':
        result = '$actual' == expectedRaw;
        break;
      case 'contains':
        result = '$actual'.contains(expectedRaw);
        break;
      case 'in':
        result = expectedRaw
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .contains('$actual');
        break;
      case 'startswith':
        result = '$actual'.startsWith(expectedRaw);
        break;
      case 'endswith':
        result = '$actual'.endsWith(expectedRaw);
        break;
      case 'gt':
        result = (_toDouble(actual) ?? double.negativeInfinity) >
            (_toDouble(expectedRaw) ?? double.infinity);
        break;
      case 'gte':
        result = (_toDouble(actual) ?? double.negativeInfinity) >=
            (_toDouble(expectedRaw) ?? double.infinity);
        break;
      case 'lt':
        result = (_toDouble(actual) ?? double.infinity) <
            (_toDouble(expectedRaw) ?? double.negativeInfinity);
        break;
      case 'lte':
        result = (_toDouble(actual) ?? double.infinity) <=
            (_toDouble(expectedRaw) ?? double.negativeInfinity);
        break;
      case 'isnull':
        result = actual == null || actual.toString().isEmpty;
        break;
      case 'notnull':
        result = actual != null && actual.toString().isNotEmpty;
        break;
      case 'regex':
        result = RegExp(expectedRaw).hasMatch('$actual');
        break;
      default:
        result = false;
    }

    return negate ? !result : result;
  }

  bool _requiresExpectedValue(String comparer) {
    final normalized = comparer.toLowerCase().replaceAll('-', '_');
    return normalized != 'isnull' && normalized != 'notnull';
  }

  dynamic _extractTypedValue(dynamic source) {
    final map = _asMap(source);
    if (map == null) {
      return source;
    }

    final valueWrapper = _asMap(map['value']) ?? map;
    final typed = _asMap(valueWrapper['value']) ?? valueWrapper;

    if (typed.containsKey('boolean')) {
      return typed['boolean'];
    }
    if (typed.containsKey('string')) {
      return typed['string'];
    }
    if (typed.containsKey('number')) {
      return typed['number'];
    }
    if (typed.containsKey('json')) {
      return typed['json'];
    }
    if (typed.containsKey('value')) {
      return typed['value'];
    }

    // Wrapper key isn't one this SDK release knows how to unwrap (for
    // example a still-newer flag type this release predates). Treat it
    // the same as a flag that couldn't be resolved rather than handing
    // back the raw wrapper map, so evaluation falls back to the call-site
    // default instead of returning garbage.
    _logUnsupportedValue(typed);
    return null;
  }

  /// Logs (once per call) that a flag's value wrapper used a key this SDK
  /// release doesn't recognize, so evaluation is falling back to the
  /// call-site default instead of returning the raw wrapper.
  void _logUnsupportedValue(Map<String, dynamic> typed) {
    developer.log(
      'Unsupported flag value type encountered (keys: ${typed.keys.join(', ')}). '
      'Falling back to the call-site default. Upgrade the zenmanage SDK to '
      'add support for this type.',
      name: 'zenmanage.rule_engine',
      level: 900, // warning
    );
  }

  String _inferType(dynamic value) {
    if (value is bool) return 'boolean';
    if (value is num) return 'number';
    if (value is String) return 'string';
    return 'json';
  }

  static List<int> _createCrc32Table() {
    final table = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      var crc = i;
      for (var j = 0; j < 8; j++) {
        if ((crc & 1) == 1) {
          crc = (crc >> 1) ^ 0xedb88320;
        } else {
          crc = crc >> 1;
        }
      }
      table[i] = crc;
    }
    return table;
  }

  bool _isInBucket(String salt, String? contextIdentifier, int percentage) {
    if (contextIdentifier == null) {
      return false;
    }

    // The API and the other SDKs hash the UTF-8 bytes, so this must too.
    var crc = 0xffffffff;
    for (final byte in utf8.encode('$salt:$contextIdentifier')) {
      crc = (crc >> 8) ^ _crc32Table[(crc ^ byte) & 0xff];
    }

    final unsigned = (crc ^ 0xffffffff) & 0xffffffff;
    return (unsigned % 100) < percentage;
  }

  String? _resolveContextIdentifier(List<Context> contexts) {
    final context = _resolveAnyContext(contexts);
    if (context == null || context.identifier.isEmpty) {
      return null;
    }
    return context.identifier;
  }

  Context? _resolveContextForType(List<Context> contexts, Set<String> types) {
    if (contexts.isEmpty) {
      return null;
    }
    if (types.isEmpty) {
      return contexts.first;
    }

    for (final context in contexts) {
      if (types.contains(context.type)) {
        return context;
      }
    }
    return null;
  }

  Context? _resolveAnyContext(List<Context> contexts) {
    if (contexts.isEmpty) {
      return null;
    }
    return contexts.first;
  }

  List<dynamic> _toValueList(dynamic actual) {
    if (actual is List) {
      return actual;
    }
    return <dynamic>[actual];
  }

  Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return Map<String, dynamic>.from(value);
    }
    return null;
  }

  List<Map<String, dynamic>> _asMapList(dynamic value) {
    if (value is! List) {
      return const <Map<String, dynamic>>[];
    }

    return value
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  // Clamped before it becomes an int: JSON such as 1e400 decodes as Infinity,
  // which has no int value. NaN is unreadable, and clamp() would make it 100.
  int? _toPercentage(dynamic value) {
    final number = value is String ? num.tryParse(value) : value;
    if (number is! num || number.isNaN) {
      return null;
    }
    return number.clamp(0, 100).toInt();
  }

  int? _toInt(dynamic value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  double? _toDouble(dynamic value) {
    if (value is double) {
      return value;
    }
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value);
    }
    return null;
  }
}

final class _ConditionValue {
  const _ConditionValue({required this.identifier, required this.type});

  final String identifier;
  final String? type;
}
