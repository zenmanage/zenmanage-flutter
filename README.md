# Zenmanage Flutter SDK

[![pub package](https://img.shields.io/pub/v/zenmanage.svg)](https://pub.dev/packages/zenmanage)
[![CI](https://github.com/zenmanage/zenmanage-flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/zenmanage/zenmanage-flutter/actions/workflows/ci.yml)
[![Codacy Badge](https://app.codacy.com/project/badge/Grade/9449c02139ea4490ab36a44ecff7d1ef)](https://app.codacy.com/gh/zenmanage/zenmanage-flutter/dashboard?utm_source=gh&utm_medium=referral&utm_content=&utm_campaign=Badge_grade)
[![Coverage Gate](https://img.shields.io/badge/coverage%20gate-90%25-brightgreen)](https://github.com/zenmanage/zenmanage-flutter/actions/workflows/ci.yml)
[![Dart SDK Version](https://img.shields.io/badge/Dart-3.0+-blue.svg)](https://dart.dev)
[![Flutter SDK Version](https://img.shields.io/badge/Flutter-3.0+-blue.svg)](https://flutter.dev)

The official Dart/Flutter SDK for Zenmanage feature flags and experiments.

Add feature flags to your Flutter app in minutes. Control feature rollouts, A/B test, and manage configurations without deploying code.

## Why Zenmanage?

- 🚀 **Fast**: Rules cached locally - ~1ms evaluation time
- 🎯 **Targeted**: Roll out features to specific users, organizations, or segments  
- 🛡️ **Safe**: Graceful fallbacks and error handling built-in
- 📊 **Insightful**: Automatic usage tracking (optional)
- 🧪 **Testable**: Easy to mock in tests
- ⚡ **Async-first**: Designed for mobile with async/await throughout

## Installation

Add this to your `pubspec.yaml`:

```yaml
dependencies:
  zenmanage: ^3.0.0
```

Then run:

```bash
flutter pub get
```

**Requirements**:
- Dart 3.0+
- Flutter 3.0+

## Quick Start

### 1. Get Your Mobile Token

Get your mobile token (`mob_...`) from [zenmanage.com](https://zenmanage.com). Use a client token (`cli_...`) instead for Flutter web. Server tokens are not accepted in Flutter apps.

### 2. Initialize the SDK

```dart
import 'package:zenmanage/zenmanage.dart';

final zenmanage = Zenmanage(
  ConfigBuilder.create()
      .withEnvironmentToken('mob_your_token_here')
      .build(),
);

// Optional: prefetch rules during startup
await zenmanage.initialize();
```

### 3. Check a Feature Flag

```dart
final flag = await zenmanage.flags().single('new-dashboard');

if (flag.isEnabled()) {
  showNewDashboard();
} else {
  showOldDashboard();
}
```

That's it! 🎉

For a longer walkthrough, including widgets, context targeting, and caching, see the [Flutter quickstart](https://zenmanage.com/developers/quickstarts/flutter/).

## Flutter Bindings

Use [ZenmanageInitializer] for app-wide async initialization and
[ZenmanageFlagBuilder] for widget-level consumption.

```dart
class MyApp extends StatelessWidget {
  const MyApp({super.key, required this.zenmanage});

  final Zenmanage zenmanage;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: ZenmanageInitializer(
        zenmanage: zenmanage,
        loadingBuilder: (_) => const CircularProgressIndicator(),
        child: ZenmanageFlagBuilder(
          flagKey: 'new-dashboard',
          defaultValue: false,
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const SizedBox.shrink();
            }
            return snapshot.data!.isEnabled()
                ? const NewDashboard()
                : const OldDashboard();
          },
        ),
      ),
    );
  }
}
```

If the rules can't be loaded at startup (the API is down, say), the app still
starts. `ZenmanageInitializer` shows `child` anyway, and each flag uses the
default you gave it. Pass `onError` to learn of the failure, for example to
log it. It doesn't change what is shown:

```dart
ZenmanageInitializer(
  zenmanage: zenmanage,
  onError: (error, stackTrace) => reportError(error, stackTrace),
  child: const MyHome(),
)
```

To show your own screen instead of `child` after a failed load, pass
`errorBuilder`. It replaces `child`, so use it only when the app can't run
without the rules. While it is shown, `ZenmanageInitializer` tries again after 30
seconds, or after the cache TTL if that is shorter, and shows `child` once the
rules are loaded. For a Retry button, call `zenmanage.initialize()` and handle
the `ApiException` it can throw. If it works, `child` appears by itself.

If you replace `zenmanage` during the first load or while the error screen is
shown, the new client is loaded at once and the old one's result is ignored.

## Common Use Cases

### Roll Out a New Feature Gradually

```dart
import 'package:zenmanage/zenmanage.dart';

// Create user context
final userContext = Context.user(
  id: 'user_123',
  name: 'John Doe',
  attributes: {'country': 'US', 'plan': 'premium'},
);

// Check if user has access to beta features
final betaAccess = await zenmanage.flags()
    .withContext(userContext)
    .single('beta-program');

if (betaAccess.isEnabled()) {
  enableBetaFeatures();
}
```

### A/B Testing

```dart
final userContext = Context.user(id: userId);

final variant = await zenmanage.flags()
    .withContext(userContext)
    .single('checkout-flow');

if (variant.asString() == 'test_v1') {
  showCheckoutV1();
} else if (variant.asString() == 'test_v2') {
  showCheckoutV2();
} else {
  showCheckoutControl();
}
```

### Multiple Contexts

```dart
final userContext = Context.user(id: 'user_123');
final orgContext = Context.organization(id: 'org_456');

final enterpriseFeature = await zenmanage.flags()
    .withContexts([userContext, orgContext])
    .single('enterprise-analytics');
```

Each `flags()` call gives you a new manager, so a context you set on it applies to that manager only and reads on different managers can't affect each other. If you keep hold of a manager and reuse it, it keeps its context until you change it with `withContext()` / `withContexts()` or remove it with `clearContext()`.

### Handling Missing Flags

```dart
// Option 1: Use singleOrDefault
final flag = await zenmanage.flags().singleOrDefault(
  'optional-feature',
  Flag(key: 'optional-feature', value: false, type: 'boolean'),
);

// Option 2: Use catchError
final flag = await zenmanage.flags()
    .single('optional-feature')
    .catchError((e) => Flag(
      key: 'optional-feature',
      value: false,
      type: 'boolean',
    ));
```

## Type-Safe Value Access

Flags support type-safe accessors:

```dart
final flag = await zenmanage.flags().single('my-flag');

// Boolean access
if (flag.asBool()) { }

// String access
final theme = flag.asString();

// Number access
final limit = flag.asInt();
final timeout = flag.asDouble();

// JSON/Map access (a json flag whose decoded value is a JSON object)
final config = flag.asJson();

// List access (a json flag whose decoded value is a JSON array)
final items = flag.asList<String>();

// Raw value
final value = flag.getValue();
```

### Value Types & Cross-Type Coercion

A flag's `type` is one of `boolean`, `string`, `number`, or `json`. A `json` flag's decoded value is either map-shaped (a JSON object, read with `asJson()`) or list-shaped (a JSON array, read with `asList<T>()`).

Each accessor returns the flag's value only when the flag's `type` matches it. For any other type it returns a fixed fallback. **Nothing is converted and no accessor throws.**

| Called on →<br>Flag type ↓ | `isEnabled` | `asBool` | `asString` | `asNumber` | `asJson` (map) | `asList` (list) |
|---|---|---|---|---|---|---|
| `boolean` | the bool | the bool | `""` | `0` | `{}` | `[]` |
| `string` | `false` | `true` | the string | `0` | `{}` | `[]` |
| `number` | `false` | `true` | `""` | the number | `{}` | `[]` |
| `json` (map-shaped) | `false` | `true` | `""` | `0` | the decoded map | `[]` |
| `json` (list-shaped) | `false` | `true` | `""` | `0` | `{}` | the decoded list |

* `asInt()` and `asDouble()` follow `asNumber()`: the number as an `int` or `double`, and `0` for every other type.
* `asBool()` is `true` for every non-boolean flag, because the flag exists and has a value. Use `isEnabled()` to ask whether a flag is on: it is `true` only for a boolean flag set to `true`.
* `asList<T>()` returns `[]` if any element isn't a `T`, for example `asList<String>()` on `["a", 1]`. Use `asList<dynamic>()` for a mixed array.
* The string `"42"` is a string, not a number: `asNumber()` returns `0` for it, and `asString()` returns `""` for the number `42`. Read a flag with the accessor that matches its type.

## Caching Strategies

### In-Memory Cache (Default)

Fastest but lost on app restart:

```dart
final zenmanage = Zenmanage(
  ConfigBuilder.create()
      .withEnvironmentToken('mob_your_token_here')
      .withCache(InMemoryCache())
      .build(),
);
```

### SharedPreferences Cache (Persistent)

Persists rules across app restarts:

```dart
import 'package:zenmanage/zenmanage.dart';

final cache = SharedPreferencesCache(namespace: 'zenmanage');
await cache.initialize();

final zenmanage = Zenmanage(
  ConfigBuilder.create()
      .withEnvironmentToken('mob_your_token_here')
      .withCache(cache)
      .withCacheTtl(86400) // 24 hours
      .build(),
);
```

### No Cache

Nothing is saved, so the rules are loaded each time the app starts. They stay in memory for the cache TTL:

```dart
final zenmanage = Zenmanage(
  ConfigBuilder.create()
      .withEnvironmentToken('mob_your_token_here')
      .withCache(NullCache())
      .build(),
);
```

### Your Own Cache

`withCache()` takes any class that implements `Cache`. `setRules()` gets the rules file as the API sent it, with one more field, `zenmanage_asked_at`: when the API was asked for it, in Unix seconds. Store the text as it is. An entry without that field is fine too.

A cache that throws, returns `false` from `setRules()`, or takes longer than 10 seconds doesn't break a flag read. The rules stay in memory and the SDK logs a warning. If the call that took too long ends later, the SDK makes sure the cache has the current rules, or none after `clearCache()`.

## Loading the Rules

The first flag read loads the rules, and the first one after the cache TTL loads them again. The TTL is an hour unless you set it with `withCacheTtl()`. It goes on while the phone sleeps. With a TTL of 0, every read loads the rules.

The read that starts a load waits until the new rules are there and saved. There is never more than one load at a time:

* When there are no rules yet, all other reads wait for the same load.
* During a reload, all other reads use the old rules at once.

Every manager from `flags()` or `fork()` shares the rules, so one load serves them all.

### When the API Can't Be Reached

* Flags keep the values they had. If there are no rules yet, you get your defaults. See [Error Handling](#error-handling).
* After a failed load, no flag read asks the API again for 30 seconds, or for the cache TTL if that is shorter. The first read after that tries again and waits for the result. If the API accepts connections but never answers, that takes about 30 seconds: 3 attempts of 10 seconds.
* `initialize()` doesn't wait those 30 seconds when there are no rules at all, so you can call it from a Retry button. When there are rules, it returns without a request.
* An app that starts without a connection uses the rules it last saved, however old they are. The API is still asked first. This needs `SharedPreferencesCache`: the default `InMemoryCache` is empty after a restart.

### Clearing the Rules

`clearCache()` removes the rules from memory and from the cache, and ends the wait after a failed load. The next read asks the API. If a load is in progress when you call it, the rules that arrive from the API after the call are used and saved.

### More Than One Isolate or Process

Each isolate or process has its own rules in memory. When several of them use the same cache, a slow load in one doesn't put older rules back over newer ones that another has saved. The SDK checks just before it saves, without a lock, so two that save at the same moment can still end with the older rules until the next load.

With `SharedPreferencesCache` that check only sees what the same isolate saved. The `shared_preferences` plugin reads the device's storage once for each isolate, so there the last one to save wins. The time that is saved with the rules still tells later loads how old they are.

## Configuration

### Environment Token

Use a mobile key (`mob_*`) in iOS and Android apps, or a client key (`cli_*`) for Flutter web, where there is no mobile key. Server keys (`srv_*`) are rejected when the config is built: a key bundled into an app can be extracted by anyone.

```dart
ConfigBuilder.create()
    .withEnvironmentToken('mob_your_token_here') // Required
    .build()
```

### API Endpoint

Override the API endpoint:

```dart
ConfigBuilder.create()
    .withEnvironmentToken('mob_your_token_here')
    .withApiEndpoint('https://api.example.com') // Default: https://api.zenmanage.com
    .build()
```

### Cache TTL

Control how long rules are cached (in seconds):

```dart
ConfigBuilder.create()
    .withEnvironmentToken('mob_your_token_here')
    .withCacheTtl(7200) // 2 hours
    .build()
```

### Usage Reporting

Enable/disable usage reporting (default: enabled):

```dart
ConfigBuilder.create()
    .withEnvironmentToken('mob_your_token_here')
    .withUsageReporting(false) // Disable usage tracking
    .build()
```

`single()` reports the flag each time you call it. `all()` reports nothing itself. Each flag it returns reports once, the first time you read its value with `value`, `isEnabled()` or one of the `as` methods.

### Request Timeout and Retries

A rules request waits up to 10 seconds by default. If it fails, the SDK tries again, up to 3 attempts in total with 100ms and then 200ms of backoff. It is not retried when another attempt can't succeed: a rejected token (HTTP 401 or 403), or a 404 from the API. This is the same behavior as the other Zenmanage SDKs.

```dart
ConfigBuilder.create()
    .withEnvironmentToken('mob_your_token_here')
    .withRequestTimeout(const Duration(seconds: 5)) // Default: 10 seconds
    .build()
```

Usage reports are fire-and-forget and wait at most 5 seconds (or the request timeout, if that is shorter).

## Error Handling

Flag reads don't throw API errors. When the rules can't be loaded and there are none from an earlier load, in memory or saved:

* `single()` returns the `defaultValue` you pass. Without one it throws `FlagNotFoundException`, the same as for a flag that doesn't exist.
* `singleOrDefault()` returns your default flag.
* `all()` returns an empty list.

`initialize()` is the call that tells you why a load failed. It throws an `ApiException`:

```dart
import 'package:zenmanage/zenmanage.dart';

try {
  await zenmanage.initialize();
} on ApiException catch (e) {
  print('Rules not loaded (HTTP ${e.statusCode}): ${e.message}');
}

try {
  final flag = await zenmanage.flags().single('my-flag');
} on FlagNotFoundException catch (e) {
  print(e.message);
}
```

`statusCode` is `null` when there was no response, such as a timeout or no network. The message can name the host of the request, but never the address of the rules file, since whoever has that can read it. With `ZenmanageInitializer`, `onError` and `errorBuilder` get the same error. A [logger](#logging) gets one warning for every failed load, also one that a flag read started.

The SDK's exceptions all extend `ZenmanageException`:

| Exception | Thrown by | When |
|---|---|---|
| `ConfigurationException` | `ConfigBuilder.build()`, or `initialize()` if you build a `Config` without it | The environment token is missing, or isn't a mobile or client key |
| `ApiException` | `initialize()`, `FlagManager.prefetch()` | The rules can't be loaded, and there are none from an earlier load |
| `FlagNotFoundException` | `single()` without a `defaultValue` | The flag isn't in the rules, or there are no rules |
| `CacheException` | `SharedPreferencesCache.initialize()`, `clearCache()` | The device's storage can't be used, or `clearCache()` took longer than 10 seconds |

## Logging

The SDK logs nothing by default. To see what it is doing (rule fetch attempts, retries, failures), pass a `ZenmanageLogger` to the config:

```dart
import 'package:zenmanage/zenmanage.dart';

class AppLogger implements ZenmanageLogger {
  @override
  void debug(String message, [Map<String, Object?>? metadata]) =>
      debugPrint('[zenmanage] $message ${metadata ?? ''}');

  @override
  void info(String message, [Map<String, Object?>? metadata]) =>
      debugPrint('[zenmanage] $message ${metadata ?? ''}');

  @override
  void warn(String message, [Map<String, Object?>? metadata]) =>
      debugPrint('[zenmanage] WARN $message ${metadata ?? ''}');

  @override
  void error(String message, [Map<String, Object?>? metadata]) =>
      debugPrint('[zenmanage] ERROR $message ${metadata ?? ''}');
}

final config = ConfigBuilder.create()
    .withEnvironmentToken('mob_your_token_here')
    .withLogger(AppLogger())
    .build();
```

Each failed load logs one warning, however many reads it serves: `Failed to load rules, falling back to defaults` or `Failed to load rules, keeping the old rules`. The metadata has the error and its HTTP status. Each attempt also logs `Failed to fetch rules`. A logger that throws doesn't break a flag read.

A cache or logger that reads a flag while the rules are being loaded gets the old rules, or your default, because the load can't go on until it returns.

## Testing

### Mock the API

```dart
import 'package:mocktail/mocktail.dart';
import 'package:zenmanage/zenmanage.dart';

void main() {
  test('shows feature when flag is enabled', () async {
    // Use InMemoryCache or NullCache for deterministic tests
    final zenmanage = Zenmanage(
      ConfigBuilder.create()
          .withEnvironmentToken('mob_test_token')
          .withCache(NullCache())
          .build(),
    );

    // Your test here
  });
}
```

### Use Default Values

```dart
void main() {
  test('handles missing flags gracefully', () async {
    final flag = await zenmanage.flags().singleOrDefault(
      'optional-feature',
      Flag(key: 'optional-feature', value: false, type: 'boolean'),
    );

    expect(flag.isEnabled(), isFalse);
  });
}
```

## Examples

See the [example/](example/) directory for complete examples:

- [simple_flags.dart](example/simple_flags.dart) - Basic flag operations
- [context_based_flags.dart](example/context_based_flags.dart) - Using context for personalization
- [ab_testing.dart](example/ab_testing.dart) - A/B testing setup
- [percentage_rollouts.dart](example/percentage_rollouts.dart) - Gradual feature rollouts
- [caching.dart](example/caching.dart) - Caching strategies
- [defaults.dart](example/defaults.dart) - Default values and error handling
- [lib/main.dart](example/lib/main.dart) - Runnable Flutter app example

Run a script example from the package root with `flutter test` (plain `dart` can't load a Flutter package), or run the example app on a device:

```bash
flutter test example/simple_flags.dart

cd example && flutter run
```

## API Reference

### Zenmanage

Main SDK class:

```dart
class Zenmanage {
  Future<void> initialize({List<Context>? contexts}); // Async startup prefetch
  FlagManager flags(); // A new flag manager (own context) on every call
  String get cacheBackendName; // Get current cache backend name
  Future<void> clearCache(); // Clear all rules, in memory and saved
}
```

### Flutter Widgets

```dart
class ZenmanageInitializer extends StatefulWidget {
  const ZenmanageInitializer({
    required Zenmanage zenmanage,
    required Widget child,
    List<Context> contexts = const <Context>[],
    WidgetBuilder? loadingBuilder,
    Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
    void Function(Object error, StackTrace? stackTrace)? onError,
  });
}

class ZenmanageFlagBuilder extends StatefulWidget {
  const ZenmanageFlagBuilder({
    required String flagKey,
    required Widget Function(BuildContext, AsyncSnapshot<Flag>) builder,
    dynamic defaultValue,
    Context? context,
  });
}
```

### ConfigBuilder

Fluent configuration builder:

```dart
class ConfigBuilder {
  static ConfigBuilder create();
  ConfigBuilder withEnvironmentToken(String token);
  ConfigBuilder withCache(Cache cache);
  ConfigBuilder withApiEndpoint(String endpoint);
  ConfigBuilder withCacheTtl(int ttl);
  ConfigBuilder withUsageReporting(bool enabled);
  ConfigBuilder withRequestTimeout(Duration timeout);
  ConfigBuilder withLogger(ZenmanageLogger logger);
  Config build();
}
```

### FlagManager

Flag evaluation:

```dart
class FlagManager {
  Future<Flag> single(String flagKey, {dynamic defaultValue});
  Future<List<Flag>> all();
  Future<Flag> singleOrDefault(String flagKey, Flag defaultFlag);
  FlagManager withContext(Context context);
  FlagManager withContexts(List<Context> contexts);
  FlagManager clearContext();
  Future<void> prefetch({List<Context>? contexts});
  Future<void> clearCache();
}
```

### Flag

Feature flag value:

```dart
class Flag {
  String get key;
  dynamic get value;
  String get type;
  
  bool isEnabled();
  dynamic getValue();
  bool asBool();
  String asString();
  num asNumber();
  int asInt();
  double asDouble();
  Map<String, dynamic> asJson();
  List<T> asList<T>();
}
```

### Context

Entity context for targeting:

```dart
class Context {
  factory Context({
    required String type,
    required String identifier,
    String? name,
    Map<String, dynamic>? attributes,
  });
  
  factory Context.user({
    required String id,
    String? name,
    Map<String, dynamic>? attributes,
  });
  
  factory Context.organization({
    required String id,
    String? name,
    Map<String, dynamic>? attributes,
  });
  
  factory Context.account({
    required String id,
    String? name,
    Map<String, dynamic>? attributes,
  });
}
```

## Troubleshooting

### "Invalid environment token"

Ensure you're using a mobile token that starts with `mob_` (or a client token that starts with `cli_` for Flutter web). Server tokens (`srv_`) are rejected. Get one from [zenmanage.com](https://zenmanage.com).

### "Flag not found"

Check that the flag key matches exactly (case-sensitive). Use `singleOrDefault` or `catchError` for optional flags.

You also get this error when the rules couldn't be loaded, for example without a network. Call `initialize()` to see why: it tries again, and throws the `ApiException` if that fails. See [Error Handling](#error-handling).

### No cache persisting

Use `SharedPreferencesCache` instead of `InMemoryCache` for persistence across app restarts.

### Tests fail with "Flag not found" or API errors

Use `NullCache` and provide default values with `singleOrDefault`.

## Contributing

We welcome contributions! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

## License

MIT - See [LICENSE](LICENSE) file for details

## Support

- 📚 [Documentation](https://zenmanage.com/developers/quickstarts/flutter/)
- 🐛 [Issue Tracker](https://github.com/zenmanage/zenmanage-flutter/issues)
- 💬 [Discussions](https://github.com/zenmanage/zenmanage-flutter/discussions)
- 🌐 [Zenmanage Website](https://zenmanage.com)
