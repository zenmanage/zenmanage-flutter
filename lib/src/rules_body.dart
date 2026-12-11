/// Checks that text is a rules file before the SDK stores or serves it
library;

import 'dart:convert';

/// Whether [body] is a rules file: a JSON object whose `flags` is a list of
/// flag objects, or a map of flags. An empty list or map is fine.
///
/// The entries are checked too, with the same shapes the rule engine reads: a
/// list holds only objects, and a map holds only objects, booleans, numbers or
/// strings. `{"flags": [null]}` has no readable flag, so it is not rules.
///
/// A CDN or a proxy in front of it can answer 200 with something else (an
/// HTML error page, an empty or cut-off body, an error object). That must
/// count as a failed load, never as rules.
bool isRulesBody(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return false;
    final flags = decoded['flags'];
    if (flags is List) return flags.every((flag) => flag is Map);
    if (flags is Map) {
      return flags.values.every(
        (flag) => flag is Map || flag is bool || flag is num || flag is String,
      );
    }
    return false;
  } on FormatException {
    return false;
  }
}
