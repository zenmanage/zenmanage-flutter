/// Reads rules files, as the API sends them and as the SDK saves them
library;

import 'dart:convert';

/// The field of a saved rules file with the time the API was asked for it, in
/// Unix seconds. The API doesn't send it, and the rule engine ignores it.
const String askedAtField = 'zenmanage_asked_at';

/// Whether [body] is a rules file. See [decodeRulesBody].
bool isRulesBody(String body) => decodeRulesBody(body) != null;

/// Decodes [body] if it is a rules file: a JSON object whose `flags` is a list
/// of flag objects, or a map of flags. An empty list or map is fine. Returns
/// null for anything else.
///
/// The entries are checked too, with the same shapes the rule engine reads: a
/// list holds only objects, and a map holds only objects, booleans, numbers or
/// strings. `{"flags": [null]}` has no readable flag, so it is not rules.
///
/// A CDN or a proxy in front of it can answer 200 with something else (an
/// HTML error page, an empty or cut-off body, an error object). That must
/// count as a failed load, never as rules.
Map<String, dynamic>? decodeRulesBody(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return null;
    final flags = decoded['flags'];
    final isReadable = switch (flags) {
      List<dynamic>() => flags.every((flag) => flag is Map),
      Map<dynamic, dynamic>() => flags.values.every(
          (flag) =>
              flag is Map || flag is bool || flag is num || flag is String,
        ),
      _ => false,
    };
    return isReadable ? decoded : null;
  } on FormatException {
    return null;
  }
}

/// Adds the time the API was asked for them to the rules in [body], which must
/// be a rules file. [askedAt] is in milliseconds since the Unix epoch.
///
/// The field goes in front of the last brace, and the rest stays as the API sent
/// it: decoding and encoding it again would change large numbers on the web.
String withAskedAt(String body, int askedAt) {
  final end = body.lastIndexOf('}');
  return '${body.substring(0, end)},"$askedAtField":${askedAt / 1000}}';
}
