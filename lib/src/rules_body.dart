/// Checks that text is a rules file before the SDK stores or serves it
library;

import 'dart:convert';

/// Whether [body] is a rules file: a JSON object whose `flags` is a list or a
/// map.
///
/// A CDN or a proxy in front of it can answer 200 with something else (an
/// HTML error page, an empty or cut-off body, an error object). That must
/// count as a failed load, never as rules.
bool isRulesBody(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return false;
    final flags = decoded['flags'];
    return flags is List || flags is Map;
  } on FormatException {
    return false;
  }
}
