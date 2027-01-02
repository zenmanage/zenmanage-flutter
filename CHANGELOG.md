# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- A flag from `all()` reports usage the first time its value is read, with the context from when `all()` was called. Before, flags read through `all()` were never reported. Calling `all()` still reports nothing, and neither does comparing or printing its flags. Code that reads the value of every flag marks every flag as used.

### Fixed

- Usage reports for a context with attributes are no longer lost. The SDK sent the attributes in a format that the API refused, so the flag's usage didn't update. Flag values were not affected, and `Context.toJson()` hasn't changed. (ZEN-2859)
- Usage reports are no longer lost when the context, or the default value, has characters outside ASCII, such as `Zoë`. (ZEN-2859)

## 3.0.0

Released on 2026-12-28.

### Changed
- **Breaking:** `single()` and `all()` no longer throw an `ApiException` when the rules can't be loaded and there are none from an earlier load, in memory or saved.
  - `single()` without a `defaultValue` now throws `FlagNotFoundException`, the same as for a flag that doesn't exist. With a `defaultValue` it still returns that value.
  - `all()` now returns an empty list.
  - `ZenmanageFlagBuilder` without a `defaultValue` still gives your builder a snapshot with an error. The error is now a `FlagNotFoundException`.

  **Check your code if it catches `ApiException` around `single()` or `all()`.** That `catch` no longer runs, and it doesn't handle the `FlagNotFoundException` that `single()` throws instead. Pass a `defaultValue` to `single()`, or catch `FlagNotFoundException`. After `all()`, check for an empty list, which can also mean that the environment has no flags.

  **These calls no longer tell you why a load failed**, for example the HTTP status. To find out, call `initialize()`, or `prefetch()` on a flag manager, and catch the `ApiException` there: both still throw it. `ZenmanageInitializer` still passes it to `onError` and `errorBuilder`. The same goes for the `ConfigurationException` you get if you build a `Config` without `ConfigBuilder` and give it a key the SDK refuses.
- Each failed load now logs one warning with the error and its HTTP status, however many reads it serves: `Failed to load rules, falling back to defaults`, or `Failed to load rules, keeping the old rules` when there are rules from an earlier load. It comes after the warnings for each attempt. Pass a logger to `ConfigBuilder.withLogger()` to get it.
- After a failed load, flag reads don't ask the API again for 30 seconds, or for the cache TTL if that is shorter. Until then they use the old rules, or your defaults if there are none. `initialize()` and `prefetch()` try again at once when there are no rules, so you can call them from a Retry button. With rules in memory they make no request in those 30 seconds. (ZEN-2334)
- While `ZenmanageInitializer` shows your `errorBuilder`, it tries again after those 30 seconds, and shows `child` once the rules are loaded. It also does so when another call loads them. Before, the error screen stayed until the app was restarted. `onError` is still called once, for the first failure. If a later try fails, `errorBuilder` is built again with the new error. (ZEN-2334)
- During a reload, only the read that started it waits. All others use the old rules at once. Before, each of them made its own request and waited for that. (ZEN-2334)
- The rules are saved with the time the API was asked for them, in the field `zenmanage_asked_at` of the saved JSON. If you wrote your own `Cache`, `setRules()` gets the file with that field. The key of `SharedPreferencesCache` stays the same, and 2.2.0 can read the entry after a downgrade. (ZEN-2334)
- `clearCache()` clears the rules in memory also when the cache throws, and it ends the wait after a failed load. It throws a `CacheException` if the cache takes longer than 10 seconds. (ZEN-2334)

### Fixed
- Saved rules that can't be read (the device's storage fails, or your own `Cache` throws) now count as no saved rules, and a warning is logged. Before, `all()` and `single()` threw the cache's error, or `single()` served your default, even when there were rules in memory. `initialize()` threw it too, instead of the `ApiException` that says why the load failed.
- An outage of the API no longer makes every flag read ask it again, up to three times, and wait for it. (ZEN-2334)
- Reads at the same time no longer each load the rules for themselves. They share one load, and so do all managers from `flags()` and `fork()`. (ZEN-2334)
- Saved rules that are used because the API can't be reached now count as loaded. Before, every later read asked the API again. (ZEN-2334)
- When saving the rules fails, the rules that were just loaded stay in use. Before, older saved rules could replace them for a whole cache TTL. The SDK logs a warning, also when `setRules()` of your own `Cache` returns `false`. (ZEN-2334)
- A cache that never answers no longer blocks flag reads. The SDK waits 10 seconds for it, logs a warning and goes on without it. (ZEN-2334)
- A call to the cache that ends after those 10 seconds no longer leaves old rules saved. The SDK saves the current ones again, or clears the cache again if you called `clearCache()`. (ZEN-2334)
- `ZenmanageInitializer` starts with the new client at once when you replace `zenmanage` during the first load. Before, the old client's result decided what was shown, and its failure went to `onError`. (ZEN-2334)
- Error messages and log entries no longer contain the address of the rules file, which gives access to it. They name the host at most, and still say why the request failed. `ApiException.originalError` doesn't have the address either: when the request for the rules file fails, it is now a `ClientException` from `package:http` with the message and the host, so it is no longer a `SocketException`. (ZEN-2334)
- A logger that throws no longer costs you the rules that were just loaded, and no longer replaces the error that `initialize()` throws. (ZEN-2334)
- The rules are loaded again after the cache TTL also when the device's clock was set back. (ZEN-2334)
- A slow load no longer puts older rules back over newer ones that something else saved in the same cache. `SharedPreferencesCache` can't see what another isolate or process saved, so there the last one to save still wins. (ZEN-2334)

## 2.2.0

Released on 2026-12-20.

### Added
- The SDK matches hashed identifiers. When the rules file has an `identifier_hash` marker, its context and segment rules list identifiers as the SHA-256 of `salt:identifier` (in UTF-8, as lowercase hex). The SDK hashes the identifier of the context you pass in the same way before it compares, so targeting works the same for every app. Rollout buckets still use the identifier as you gave it. A file without the marker is read as before. The SDK adds the `crypto` package for the hash.
- A rules file whose marker names an algorithm this version doesn't know, or has no usable salt, can't be matched: no context or segment rule matches, `notequal` and `notin` included, and one warning is logged. Attribute rules, rollouts and each flag's own value still apply. Update the SDK to match it.

### Changed
- `SharedPreferencesCache` saves the rules under `zenmanage.v2.<namespace>` (`zenmanage.v2.rules` by default) and no longer reads `zenmanage_<namespace>`. A rules file saved by this version can hold hashed identifiers, which an older version would compare with raw ones if it read the same key after a downgrade. The cost is one extra fetch after you upgrade; the old entry stays in the app's preferences and is not read. If you wrote your own `Cache`, it stores whatever the SDK gives it, so give it a new key or name in the same way.

## 2.1.2

Released on 2026-12-14.

### Fixed
- A rollout percentage above 100 in the rules file now includes every context with an identifier. Before, it left everyone out of the rollout. A percentage below 0 still includes nobody.
- A rule with a comparer this SDK version doesn't know is now skipped, and later rules still apply. Before, a negated one (such as `not_sounds_like`) matched everyone.
- A flag with no `type` in the rules file is now treated as missing: `single()` serves your default and `all()` leaves it out. Before, the SDK guessed the type from the value and served it.

## 2.1.1

Released on 2026-12-13.

### Fixed
- A rules request that the API answers with HTTP 404 is no longer retried. The SDK made 3 requests; it now makes 1 and falls back the same way it does for a 401 or 403. A 404 from the CDN is still retried.

## 2.1.0

Released on 2026-12-11.

### Added
- `ZenmanageInitializer` has an `onError` callback. It is called once with the error when the rules can't be loaded at startup, and it doesn't change what is shown.

### Changed
- `ZenmanageInitializer` now shows `child` when the rules can't be loaded and there is no `errorBuilder`. Before, it showed an empty box, so an outage on first start gave the user a blank screen and the app never got to use its flag defaults. If you pass an `errorBuilder`, nothing changes: it still replaces `child`. If you relied on the empty box, pass an `errorBuilder` that returns one.

### Fixed
- A rules file that can't be read no longer replaces the saved rules. When the CDN answers 200 with something that isn't a rules file (an HTML error page, an empty or cut-off body, an error object), the SDK used to save it over the good copy and treat it as fresh for the whole cache lifetime. Now it counts as a failed load: the fetch is retried, the saved copy stays, and the SDK falls back to it. A saved copy that isn't a rules file is no longer used as a fallback, and when no saved copy is usable, the rules already in memory keep being served until a load succeeds.

## 2.0.0

Released on 2026-12-04.

### Changed
- **Breaking:** the typed accessors no longer convert a flag's value to another type, and none of them throws. Each one returns the flag's value only when the flag has the matching type, and a fixed fallback otherwise. Code that worked on 1.0.2 gets different values without an error:
  - `asBool()` returns `true` for every non-boolean flag. Before, `0`, `""`, `"false"` and `"no"` returned `false`, and `"true"` returned `true` because of what the string said.
  - `asString()` returns `""` for a boolean or number flag. Before, `true` returned `"true"` and `42` returned `"42"`.
  - `asNumber()` returns `0` for a boolean or string flag. Before, `true` returned `1` and `"42"` returned `42`, and a string that was not a number threw `TypeConversionException`.
  - `asInt()` and `asDouble()` follow `asNumber()`.
  - `isEnabled()` returns `false` for every non-boolean flag. Before, a string or number flag was enabled when its value was non-empty or non-zero.
  - The flag's `type` decides which accessor returns the value. This matters for a `Flag` you build yourself: `Flag(key: 'k', value: {'a': 1}, type: 'string').asJson()` now returns `{}`.

  To migrate, read a flag with the accessor that matches its type: `isEnabled()` or `asBool()` for a boolean flag, `asString()` for a string flag and `asNumber()` for a number flag. To test whether a string or number flag is set, compare its value yourself, for example `flag.asString().isNotEmpty` or `flag.asNumber() != 0`. `TypeConversionException` is still exported but the SDK no longer throws it.

### Fixed
- Percentage rollouts now bucket identifiers with non-ASCII characters the same way the Zenmanage API and the other SDKs do. The SDK hashed only the low byte of each UTF-16 code unit; it now hashes the UTF-8 bytes.

  **Check this before upgrading if your context identifiers can contain non-ASCII characters** (accented letters, non-Latin scripts, emoji). Many of those users get a different bucket, so some move into a rollout that is already running and others move out of it. A context keeps its bucket when both its identifier and the rollout salt are made only of ASCII characters. The salts the Zenmanage API generates are. While your users are on mixed versions of your app, an affected user can get a different result from each one.
- `asList<T>()` no longer throws when an element of the array isn't a `T`. It returns `[]`. `asJson()` likewise returns `{}` instead of throwing for a map with a key that isn't a `String`.
- When `single()` uses your `defaultValue` because it can't read a flag's value, the returned flag now has the default's type.
- `notequal` and `notin` rules on the `context` selector no longer match a context the rule lists. They matched whenever any one target differed from the context, so a rule with two or more targets matched everyone of those types. They also now match when no target applies to the context's type: a rule targeting the user `alice` with `notin` matches an organization context.
- With several contexts, `context` rules now check all of them, the same as `segment` rules: `equal` and `in` match when any identified context is listed, and `notequal` and `notin` only when none is. Before, only one context was compared. A target without a type now applies to every context, and a context with an empty identifier no longer hides an identified one beside it.
- Other negated comparers on a `context` rule, such as `notcontains`, now match only when none of the targets for the context's type matches. Before, one target that didn't match was enough.
- A missing attribute now matches a negated comparer however it is capitalized (for example `notIn`), the same as an attribute that is present.

## 1.0.2

Released on 2026-11-29.

### Fixed
- Fixed how `segment` rules test membership. `notequal` and `notin` matched members of the segment: with more than one member, every context passed. Both now match only contexts outside the segment, including when the segment is empty or has no member of the context's type. With several contexts, all of them are checked: `equal` and `in` match when any is a member, and `notequal` and `notin` only when none is. A member without a type now matches even when other members are typed and no context has one of those types. A rule whose member list is missing or can't be read matches nothing. `in` compares each identifier as a whole instead of splitting it at commas. `context` rules are unchanged.

## 1.0.1

Released on 2026-11-13.

### Fixed
- `single()` now returns the `defaultValue` you pass when the rules can't be loaded (for example an invalid key or no network) and nothing is cached. In 1.0.0 it threw an `ApiException` instead, even though the 1.0.0 notes said it wouldn't. Without a `defaultValue`, `single()` still throws.
- `zenmanage.flags()` now returns a new `FlagManager` on every call, so a context set with `withContext()` or `withContexts()` applies to that read only. Before, every call returned the same manager: a context stuck until you called `clearContext()`, and two reads running at once with different contexts could evaluate (and report usage) for each other's context. All managers share one set of fetched rules, so this adds no extra requests. `ZenmanageFlagBuilder` no longer has this problem either. `initialize(contexts: ...)` now uses its contexts for the startup fetch only; it no longer sets them on later reads.

## 1.0.0

Released on 2026-11-11. First public release.

### Added
- Flag client for Dart and Flutter apps. `Zenmanage.initialize()` fetches the rules once, and flags are then evaluated locally with `flags().single()`, `singleOrDefault()` and `all()`.
- Flutter bindings for app-wide initialization and widget-level use: `ZenmanageProvider`, `ZenmanageInitializer` and `ZenmanageFlagBuilder`.
- Typed value accessors: `asBool()`, `asString()`, `asNumber()`, `asInt()`, `asDouble()`, `asJson()` and `asList()`. Calling the "wrong" accessor never throws; each one falls back to a safe zero value, the same as the other Zenmanage SDKs.
- `boolean`, `string`, `number` and `json` flags. A `Map` or `List` default passed to `single()` produces a `json` flag. A flag with a type this release doesn't recognize falls back to your default instead of failing the whole rules payload.
- Local rule evaluation with user, organization and account contexts and custom attributes, percentage rollouts, and A/B variants. Rules are evaluated from the lowest `position` to the highest and the first match wins.
- Three rule caches: `InMemoryCache` (default), `SharedPreferencesCache` (persists rules on the device) and `NullCache`.
- `single()` falls back to the default you provide, instead of throwing, when the rules can't be loaded (for example an invalid key or no network).
- Failed rules fetches are retried: up to 3 attempts with 100ms then 200ms of backoff, the same as the other Zenmanage SDKs. A rejected token (HTTP 401/403) is not retried.
- `ConfigBuilder.withRequestTimeout(Duration)` sets how long a rules request may wait. It defaults to 10 seconds; usage reports are capped at 5 seconds.
- `ConfigBuilder.withLogger(ZenmanageLogger)` routes SDK diagnostics (fetch attempts, retries, failures) to your own logging. Nothing is logged by default.
- `zenmanageSdkVersion`, the version reported to the API in the `X-ZEN-CLIENT-AGENT` header (`zenmanage-flutter/<version>`).
- Typed exceptions: `ConfigurationException`, `ApiException`, `FlagNotFoundException`, `TypeConversionException`, `RuleEvaluationException` and `CacheException`.
- Examples for common use cases, including a runnable Flutter example app in `example/`.

### Security
- Environment tokens must be a mobile key (`mob_...`) or a client key (`cli_...`; use this one for Flutter web, which has no mobile key). Server keys (`srv_...`) are rejected when the configuration is created: a server key bundled into an app can be extracted by anyone.
- All API communication uses HTTPS.
