/// Flag model for type-safe access to feature flag values
library;

/// Represents a feature flag with type-safe value accessors
///
/// A flag from `FlagManager.all()` reports its usage the first time its value is
/// read, with [value], [getValue], [isEnabled] or one of the `as` methods.
/// Nothing else reports: not [key] or [type], and not comparing or printing it.
class Flag {
  /// Creates a flag with the given key, value, and type
  Flag({
    required this.key,
    required dynamic value,
    required this.type,
  })  : _value = value,
        _sendReport = null;

  Flag._reportingWhenRead(Flag flag, void Function() this._sendReport)
      : key = flag.key,
        _value = flag._value,
        type = flag.type;

  /// The unique key/identifier for this flag
  final String key;

  final dynamic _value;

  // Null when there is nothing to report, or not any more.
  void Function()? _sendReport;

  /// The raw value of the flag
  dynamic get value {
    final sendReport = _sendReport;
    _sendReport = null;
    sendReport?.call();
    return _value;
  }

  /// The type of the flag value (boolean, string, number, json)
  final String type;

  /// Returns true only for a boolean flag that is on.
  ///
  /// Every other flag type returns `false`, whatever its value: a string or
  /// number flag is never "enabled". Use [asBool] if you need to know whether
  /// a non-boolean flag holds a value.
  bool isEnabled() {
    final current = value;
    return type == 'boolean' && current == true;
  }

  /// Gets the raw flag value
  dynamic getValue() => value;

  /// The value of a boolean flag.
  ///
  /// Every other flag type returns `true`, because the flag exists and has a
  /// value. Nothing is converted and nothing throws. Use [isEnabled] to ask
  /// whether a boolean flag is on. A boolean flag whose value isn't a `bool`
  /// returns `false`.
  bool asBool() {
    final current = value;
    return type != 'boolean' || current == true;
  }

  /// The value of a string flag.
  ///
  /// Every other flag type returns `''`, as does a string flag whose value
  /// isn't a `String`. Nothing is converted and nothing throws.
  String asString() {
    final current = value;
    return type == 'string' && current is String ? current : '';
  }

  /// The value of a number flag.
  ///
  /// Every other flag type returns `0`, as does a number flag whose value
  /// isn't a number. Nothing is converted, so the string `"42"` and the
  /// boolean `true` both return `0`, and nothing throws.
  num asNumber() {
    final current = value;
    return type == 'number' && current is num ? current : 0;
  }

  /// The value of a number flag as an integer, or `0` for any other flag type
  /// (see [asNumber]).
  int asInt() {
    final number = asNumber();
    return number.isFinite ? number.toInt() : 0;
  }

  /// The value of a number flag as a double, or `0.0` for any other flag type
  /// (see [asNumber]).
  double asDouble() => asNumber().toDouble();

  /// The value of a json flag whose decoded value is a JSON object.
  ///
  /// Returns an empty map `{}` for a non-json flag, for a json flag whose
  /// value is list-shaped (use [asList] for those), and for a map with a key
  /// that isn't a `String`. Nothing is converted and nothing throws.
  Map<String, dynamic> asJson() {
    final current = value;
    if (type != 'json' || current is! Map) {
      return <String, dynamic>{};
    }
    if (current is Map<String, dynamic>) {
      return current;
    }
    if (current.keys.every((key) => key is String)) {
      return Map<String, dynamic>.from(current);
    }
    return <String, dynamic>{};
  }

  /// The value of a json flag whose decoded value is a JSON array.
  ///
  /// Returns an empty list `[]` for a non-json flag, for a json flag whose
  /// value is map-shaped (use [asJson] for those), and for a list with any
  /// element that isn't a [T], such as `asList<String>()` on `["a", 1]`.
  /// Elements are never converted or dropped one by one, and nothing throws.
  List<T> asList<T>() {
    final current = value;
    if (type != 'json' || current is! List) {
      return <T>[];
    }
    if (current is List<T>) {
      return current;
    }
    if (current.every((element) => element is T)) {
      return List<T>.from(current);
    }
    return <T>[];
  }

  @override
  String toString() => 'Flag(key: $key, value: $_value, type: $type)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Flag &&
          runtimeType == other.runtimeType &&
          key == other.key &&
          _value == other._value &&
          type == other.type;

  @override
  int get hashCode => key.hashCode ^ _value.hashCode ^ type.hashCode;
}

/// A copy of [flag] that calls [send] when its value is first read.
///
/// For the SDK only: `zenmanage.dart` doesn't export it.
Flag reportingWhenRead(Flag flag, void Function() send) =>
    Flag._reportingWhenRead(flag, send);
