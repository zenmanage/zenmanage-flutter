/// How a rules file lists the identifiers of its `context` and `segment` rules
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// How a rules file lists the identifiers of its `context` and `segment` rules.
///
/// A file with an `identifier_hash` marker lists them as digests, so the
/// evaluating context's identifier has to be hashed the same way before it is
/// compared. Rollout bucketing isn't affected: it always uses the raw
/// identifier.
///
/// The marker belongs to the flags of the file it came in. Build one of these
/// from each rules file and never carry it over to another.
final class IdentifierMatching {
  const IdentifierMatching._(this._mode, this._salt);

  /// No marker: identifiers are listed as they are.
  static const IdentifierMatching raw = IdentifierMatching._(_Mode.raw, null);

  /// A marker this release can't use: an algorithm it doesn't know, or no
  /// usable salt. No `context` or `segment` rule can match, negated or not.
  static const IdentifierMatching unmatchable =
      IdentifierMatching._(_Mode.unmatchable, null);

  /// Identifiers are listed as the lowercase hex of the SHA-256 of
  /// `salt:identifier`, in UTF-8.
  const IdentifierMatching.sha256({required String salt})
      : this._(_Mode.sha256, salt);

  final _Mode _mode;
  final String? _salt;

  /// Reads the `identifier_hash` member of a decoded rules file.
  ///
  /// Never throws. A marker that can't be read still says the identifiers
  /// aren't raw, so it is [unmatchable] and the rest of the file keeps
  /// evaluating. A missing or `null` marker is [raw].
  static IdentifierMatching fromPayload(Map<String, dynamic> payload) {
    final marker = payload['identifier_hash'];
    if (marker == null) {
      return raw;
    }
    if (marker is! Map) {
      return unmatchable;
    }

    final algorithm = marker['algorithm'];
    final salt = marker['salt'];
    if (algorithm != 'sha256' || salt is! String || salt.isEmpty) {
      return unmatchable;
    }

    return IdentifierMatching.sha256(salt: salt);
  }

  /// Whether the file lists identifiers as they are.
  bool get isRaw => _mode == _Mode.raw;

  /// Whether no `context` or `segment` rule can match this file.
  bool get isUnmatchable => _mode == _Mode.unmatchable;

  /// The form the file lists [identifier] in, or null when it can't be worked
  /// out.
  ///
  /// The identifier and the salt are hashed exactly as they are: nothing is
  /// trimmed, lowercased or normalized, and the salt is never decoded. They are
  /// hashed as UTF-8 bytes, not as UTF-16 code units like rollout bucketing
  /// used to; a lone surrogate encodes as U+FFFD.
  String? listedForm(String identifier) {
    switch (_mode) {
      case _Mode.raw:
        return identifier;
      case _Mode.sha256:
        return sha256.convert(utf8.encode('$_salt:$identifier')).toString();
      case _Mode.unmatchable:
        return null;
    }
  }

  /// A short, stable description for logs. Never includes the salt.
  @override
  String toString() => switch (_mode) {
        _Mode.raw => 'raw',
        _Mode.sha256 => 'sha256',
        _Mode.unmatchable => 'unmatchable',
      };
}

enum _Mode { raw, sha256, unmatchable }
