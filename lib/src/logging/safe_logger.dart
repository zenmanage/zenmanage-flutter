/// Keeps a logger that fails from breaking the SDK
library;

import 'logger.dart';

/// Passes everything on to the app's logger, and drops what that throws.
///
/// A flag read, or rules that were just loaded, must not be lost because a
/// message about them couldn't be logged.
class SafeLogger implements ZenmanageLogger {
  /// Wraps [logger], unless it is wrapped already.
  factory SafeLogger(ZenmanageLogger logger) =>
      logger is SafeLogger ? logger : SafeLogger._(logger);

  const SafeLogger._(this._logger);

  final ZenmanageLogger _logger;

  @override
  void debug(String message, [Map<String, Object?>? metadata]) =>
      _safely(() => _logger.debug(message, metadata));

  @override
  void info(String message, [Map<String, Object?>? metadata]) =>
      _safely(() => _logger.info(message, metadata));

  @override
  void warn(String message, [Map<String, Object?>? metadata]) =>
      _safely(() => _logger.warn(message, metadata));

  @override
  void error(String message, [Map<String, Object?>? metadata]) =>
      _safely(() => _logger.error(message, metadata));

  static void _safely(void Function() log) {
    try {
      log();
    } catch (_) {
      // There is nowhere left to report it.
    }
  }
}
