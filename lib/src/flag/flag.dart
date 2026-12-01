/// Flag model for type-safe access to feature flag values
library;

/// Represents a feature flag with type-safe value accessors
class Flag {
  /// Creates a flag with the given key, value, and type
  Flag({
    required this.key,
    required this.value,
    required this.type,
  });

  /// The unique key/identifier for this flag
  final String key;

  /// The raw value of the flag
  final dynamic value;

  /// The type of the flag value (boolean, string, number, json)
  final String type;

  /// Returns true only for a boolean flag that is on.
  ///
  /// Every other flag type returns `false`, whatever its value: a string or
  /// number flag is never "enabled". Use [asBool] if you need to know whether
  /// a non-boolean flag holds a value.
  bool isEnabled() => value is bool && value as bool;

  /// Gets the raw flag value
  dynamic getValue() => value;

  /// The value of a boolean flag.
  ///
  /// Every other flag type returns `true`, because the flag exists and has a
  /// value. Nothing is converted and nothing throws. Use [isEnabled] to ask
  /// whether a boolean flag is on.
  bool asBool() => value is bool ? value as bool : true;

  /// The value of a string flag.
  ///
  /// Every other flag type returns `''`. Nothing is converted and nothing
  /// throws.
  String asString() => value is String ? value as String : '';

  /// The value of a number flag.
  ///
  /// Every other flag type returns `0`. Nothing is converted, so the string
  /// `"42"` and the boolean `true` both return `0`, and nothing throws.
  num asNumber() => value is num ? value as num : 0;

  /// The value of a number flag as an integer, or `0` for any other flag type
  /// (see [asNumber]).
  int asInt() {
    final number = asNumber();
    return number.isFinite ? number.toInt() : 0;
  }

  /// The value of a number flag as a double, or `0.0` for any other flag type
  /// (see [asNumber]).
  double asDouble() => asNumber().toDouble();

  /// Converts the flag value to a JSON object/map
  ///
  /// Returns an empty map `{}` for a non-json flag, or for a json flag
  /// whose decoded value is list-shaped rather than map-shaped — the same
  /// safe zero-value fallback the other typed accessors use, never a
  /// lossy conversion or a thrown exception. Use [asList] for list-shaped
  /// json values.
  Map<String, dynamic> asJson() {
    if (value is Map<String, dynamic>) {
      return value as Map<String, dynamic>;
    }
    if (value is Map) {
      return Map<String, dynamic>.from(value as Map);
    }
    return <String, dynamic>{};
  }

  /// Converts the flag value to a list
  ///
  /// Returns an empty list `[]` for a non-json flag, or for a json flag
  /// whose decoded value is map-shaped rather than list-shaped — the same
  /// safe zero-value fallback the other typed accessors use, never a
  /// lossy conversion or a thrown exception. Use [asJson] for map-shaped
  /// json values.
  List<T> asList<T>() {
    if (value is List<T>) {
      return value as List<T>;
    }
    if (value is List) {
      return List<T>.from(value as List);
    }
    return <T>[];
  }

  @override
  String toString() => 'Flag(key: $key, value: $value, type: $type)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Flag &&
          runtimeType == other.runtimeType &&
          key == other.key &&
          value == other.value &&
          type == other.type;

  @override
  int get hashCode => key.hashCode ^ value.hashCode ^ type.hashCode;
}
