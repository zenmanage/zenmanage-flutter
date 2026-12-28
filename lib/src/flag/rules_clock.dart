/// The two clocks that say when the rules are due
library;

import 'package:flutter/foundation.dart';

/// Tells the time in two ways, since each can be wrong on its own.
abstract interface class RulesClock {
  /// Milliseconds since some moment in the past. It never goes back, but it can
  /// stand still while a phone sleeps.
  int get elapsed;

  /// Milliseconds since the Unix epoch. The user or the network can set it.
  int get wallTime;
}

RulesClock _rulesClock = SystemRulesClock();

/// The clock of every client that is created from now on.
///
/// This file isn't exported, so apps can't reach it.
RulesClock get rulesClock => _rulesClock;

@visibleForTesting
set rulesClock(RulesClock clock) => _rulesClock = clock;

/// The device's own clocks.
class SystemRulesClock implements RulesClock {
  final Stopwatch _stopwatch = Stopwatch()..start();

  @override
  int get elapsed => _stopwatch.elapsedMilliseconds;

  @override
  int get wallTime => DateTime.now().millisecondsSinceEpoch;
}
