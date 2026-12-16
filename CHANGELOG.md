## 0.9.2-wip

- Allow `build` 5 (`'>=4.0.4 <6.0.0'`), enabling `build_runner` 2.17+.
- Allow `google_cloud_firestore` 0.7 (`'>=0.6.0 <0.8.0'`) and
  `google_cloud_logging` 0.7 (`'>=0.6.0 <0.8.0'`).

## 0.9.1

- Fix `No workspace packages matching` errors in commands such as
  `dart pub deps` and, on Dart < 3.14, `dart run`, when depending on
  `firebase_functions` directly or transitively, caused by omitting a
  `workspace:` member's `pubspec.yaml` from the 0.9.0 archive.

## 0.9.0

- Require `firebase_admin_sdk: ^0.6.0` and `google_cloud_firestore: ^0.6.0`.
- **BREAKING:** Param classes (`Param`, `SecretParam`, `JsonSecretParam`,
  `StringParam`, `IntParam`, `DoubleParam`, `BooleanParam`, `ListParam`,
  `EnumListParam` and `InternalExpression`) can no longer be constructed,
  subclassed or implemented, including in `const` declarations. Define params
  with `define*()` instead, e.g. `final apiKey = defineSecret('API_KEY')`.
  Directly constructed params were missing from the manifest's `params:` and
  deployed under a name guessed from the variable. To set param values in
  tests, use `withEnvironment()` or `runFunctionsTest(environment: ...)`.
- Fix Identity blocking functions rejecting every request in production with
  `Invalid JWT: unknown "kid"`. The token verifier fetched Google's OAuth2
  keys instead of the `securetoken@system.gserviceaccount.com` keys that sign
  Auth Blocking tokens.
- Add `corsMaxAgeSeconds` to `HttpsOptions` and `CallableOptions`, sent as
  `Access-Control-Max-Age` on preflight responses when CORS is on. Without it,
  browsers cache a preflight for 5 seconds and repeat it before almost every
  call.
- Add `cors` and `corsMaxAgeSeconds` to `GlobalOptions`, so
  `setGlobalOptions()` sets them for every HTTPS and callable function. A
  function's own values still win. A global `cors` also turns CORS on for
  `onRequest` functions without their own, so the SDK answers their `OPTIONS`
  requests before the handler runs, and replaces the callables' default of
  allowing any origin. **BREAKING:** a class that implements `GlobalOptions`
  must add the two getters.
- Add `withEnvironment()` and an `environment` parameter to
  `runFunctionsTest()` in `package:firebase_functions/testing.dart`, to set
  the values of params and secrets in tests.
- **BREAKING:** Functions invoked through `FunctionsTestClient` now see the
  same environment as when `runFunctionsTest()` registered them, instead of
  the process environment.
- Fix secrets and `.param()` options referring to a param defined in another
  file, in a static field, as a local variable or through an import prefix
  using a name guessed from the variable, or `{{ params.UNKNOWN }}`, instead of
  the name it was defined with. `define*()` calls made through an import
  prefix, such as `params.defineSecret('API_KEY')`, are now listed in
  `params:`.
- Fix `functions.yaml` leaving out options written with dot shorthand, such as
  `options: const .new(...)`, `memory: .new(.gb1)` or
  `defineInt('MIN', const .new(defaultValue: 1))`. Functions using them were
  deployed with the default settings.
- Fix `functions.yaml` leaving out options that refer to a `const` variable,
  including a static field or an import-prefixed name, or that use another
  const expression, such as `options: shared.httpsOptions`,
  `defineInt('MIN', myParamOptions)`, `labels: {...baseLabels, 'env': 'prod'}`
  or `TimeoutSeconds(baseTimeout * 2)`. A `const` options variable now also
  resolves to its own declaration instead of a same-named variable in another
  file.
- Fix `functions.yaml` leaving out functions and options declared in `part`
  files.
- Fix `functions.yaml` leaving out a custom `MemoryOption`, such as
  `MemoryOption(3000)`. Its size is now emitted as declared, and the build
  warns about sizes that Cloud Functions does not support, which firebase-tools
  rejects.
- Fix `.param()` options given a built-in param, such as `projectID` or
  `ParamInput.projectId`, emitting a guessed name or `{{ params.UNKNOWN }}`
  instead of `{{ params.PROJECT_ID }}`. `projectID`, `databaseURL`,
  `storageBucket` and `gcloudProject` are now `const`.
- Resolve `FirebaseEnv.projectId` from `FIREBASE_CONFIG` (both inline JSON and
  JSON file paths) before falling back to flat project ID environment variables,
  and support `FIREBASE_CONFIG` file paths in built-in parameter expressions.

## 0.8.0

- Add `retry` option to event-handling triggers (Firestore, Realtime
  Database, Storage, Pub/Sub, Remote Config, Eventarc, Test Lab, and Firebase
  Alerts), matching the Node.js SDK's `EventHandlerOptions.retry`. The value
  is written to `eventTrigger.retry` in the generated manifest; previously
  these triggers always emitted `retry: false` with no way to override it.
  Effective redelivery on deploy still requires Firebase CLI support that is
  not yet available for Dart event triggers.
- Fix `extractAuthToken` dropping custom claims from `AuthData.token` for
  verified (non-emulator) ID tokens; custom claims set via
  `auth.setCustomUserClaims()` are now included alongside the standard claims.
- Fix CORS to match the Node.js SDK: preflights echo
  `Access-Control-Request-Headers` instead of sending `*`, which the Fetch spec
  excludes `Authorization` from, breaking authenticated callables in the
  browser; error responses keep their CORS headers.
- **BREAKING:** `Cors` is now `Option<List<Object>>`, accepting exact origins or
  `CorsPattern` regexes, with `corsAllowAnyOrigin`, `corsAnyOriginWildcard` and
  `corsDisabled` for the `cors: true`/`'*'`/`false` equivalents.
- Support dependencies with native build hooks (e.g. `sqlite3`): projects
  declaring an SDK constraint of `^3.13.0` or later now generate a manifest
  `command` pointing at `dart build cli`'s bundle, and require firebase-tools
  15.28.1 or later to deploy. Projects below that constraint keep building with
  `dart compile exe` as before.
- Require `firebase_admin_sdk: ^0.5.4` and `google_cloud_firestore: ^0.5.3`.

## 0.7.0

- **BREAKING:** Replace custom `HttpsError` implementation with
  `HttpResponseException` from `package:google_cloud_shelf`. Surfacing errors
  in HTTP and callable handlers now uses standard `HttpResponseException`
  constructors (e.g., `HttpResponseException.badRequest(...)`,
  `HttpResponseException.unauthorized(...)`).
- Re-export `HttpResponseException` directly from
  `package:firebase_functions/firebase_functions.dart`.
- **BREAKING:** Remove the `logger` field from `logger.dart` and made its
  method functions.

  You can fix this with:

  ```diff
  -  import '../logger/logger.dart';
  +  import '../../logger.dart' as logger;
  ```

- **BREAKING:** Remove the `logger` exports from
  `package:firebase_functions/firebase_functions.dart`.

  You can fix this by explicitly importanting the logging library:

  ```dart
  import '../../logger.dart' as logger;
  ```

- Fix secret name resolution in `defineSecret`: the secret name is now taken
  from the argument passed to `defineSecret` rather than the Dart variable name.
- Added `RunFunctionsOptions` with `poweredByHeader` to override the shelf's default.
- Fix manifest generation for function options declared with named factories,
  including `Memory.fromInt` in `CallableOptions`.
- Fix manifest discovery for functions registered with cascade syntax (e.g.
  `firebase.https..onCall(...)..onCall(...)`), which were previously omitted
  from `functions.yaml`.
- Emit a build warning when no functions are discovered instead of silently
  writing an endpoint-less `functions.yaml`.
- Fix normalize function names by lowercasing only, not camelCase-to-kebab
- Document and test `ServiceAccount('service-account@')` project-relative
  shorthand parity with the Node.js SDK.

## 0.6.0

- Add `runFunctions` as the primary API.
- Deprecate `fireUp` in favor of `runFunctions`.
- Split `README.md` into multiple pages:
  - `docs/config.md`
  - `docs/triggers.md`
  - `test/README.md`

## 0.5.2

- Add a comment to the generated manifest (`functions.yaml`) to indicate that
  it is managed by this package.
- Add "Learn more" and "Usage" sections to README.md.

## 0.5.1

- Update constraint: `meta: ^1.17.0`
- Remove the use of footnotes in README.md, since they are not supported by
  `package:markdown`.
- Add a landing page for the package examples.

## 0.5.0

- Initial release.
