// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:convert';
import 'dart:io';

import 'package:firebase_functions/src/common/environment.dart';
import 'package:firebase_functions/src/common/expression.dart';
import 'package:firebase_functions/src/common/options.dart';
import 'package:firebase_functions/src/common/params.dart';
import 'package:firebase_functions/src/firebase.dart';
import 'package:firebase_functions/src/https/https.dart';
import 'package:firebase_functions/src/server.dart';
import 'package:google_cloud_shelf/google_cloud_shelf.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  group('server', () {
    group('RunFunctionsOptions', () {
      test('defaults to null (no header)', () {
        const opts = RunFunctionsOptions();
        expect(opts.poweredByHeader, isNull);
      });

      test('accepts a custom header value', () {
        const opts = RunFunctionsOptions(poweredByHeader: 'MyApp/1.0');
        expect(opts.poweredByHeader, 'MyApp/1.0');
      });
    });

    // Exercises gzip through the real router and its order with CORS.
    group('gzip', () {
      Handler handlerFor(void Function(Firebase) register) {
        FirebaseEnv.mockEnvironment = {'FIREBASE_PROJECT': 'demo-test'};
        final firebase = createFirebaseInternal();
        register(firebase);
        return createTestHandler(firebase);
      }

      final items = List.generate(200, (i) => 'Item $i');

      Request call(String path, {Map<String, String> headers = const {}}) =>
          Request(
            'POST',
            Uri.parse('http://localhost$path'),
            body: jsonEncode({'data': null}),
            headers: {
              'content-type': 'application/json',
              'accept-encoding': 'gzip',
              ...headers,
            },
          );

      Future<List<int>> bytes(Response response) =>
          response.read().expand((chunk) => chunk).toList();

      test('gzips a large callable result', () async {
        final handler = handlerFor(
          (f) => f.https.onCall(
            name: 'list',
            (request, response) async => CallableResult(items),
          ),
        );

        final response = await handler(call('/list'));

        expect(response.statusCode, 200);
        expect(response.headers['content-encoding'], 'gzip');
        final decoded = jsonDecode(
          utf8.decode(gzip.decode(await bytes(response))),
        );
        expect(decoded, {'result': items});
      });

      test('does not gzip a streaming callable', () async {
        final handler = handlerFor(
          (f) => f.https.onCall(name: 'list', (request, response) async {
            await response.sendChunk(items);
            return CallableResult(items);
          }),
        );

        final response = await handler(
          call('/list', headers: {'accept': 'text/event-stream'}),
        );

        expect(response.headers['content-type'], 'text/event-stream');
        expect(response.headers['content-encoding'], isNull);
        expect(await response.readAsString(), contains('Item 199'));
      });

      test('merges its Vary with the CORS Vary', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(
              cors: Cors(['https://example.com', 'https://other.com']),
            ),
            (request) async => Response.ok(
              jsonEncode(items),
              headers: {'content-type': 'application/json'},
            ),
          ),
        );

        final response = await handler(
          Request(
            'GET',
            Uri.parse('http://localhost/echo'),
            headers: {
              'origin': 'https://example.com',
              'accept-encoding': 'gzip',
            },
          ),
        );

        expect(response.headers['content-encoding'], 'gzip');
        expect(
          response.headers['vary']!.split(', '),
          containsAll(['Accept-Encoding', 'Origin']),
        );
      });
    });

    // Exercises CORS through the real router, including its interaction with
    // hosting rewrite path matching.
    group('CORS routing', () {
      Handler handlerFor(
        void Function(Firebase) register, {
        bool emulatorCors = false,
        Map<String, String> environment = const {},
      }) {
        FirebaseEnv.mockEnvironment = {
          'FIREBASE_PROJECT': 'demo-test',
          ...environment,
          if (emulatorCors)
            'FIREBASE_DEBUG_FEATURES':
                '{"enableCors":true,"skipTokenVerification":true}',
        };
        final firebase = createFirebaseInternal();
        register(firebase);
        return createTestHandler(firebase);
      }

      Request preflight(String path, {String origin = 'https://example.com'}) =>
          Request(
            'OPTIONS',
            Uri.parse('http://localhost$path'),
            headers: {
              'origin': origin,
              'access-control-request-method': 'POST',
              'access-control-request-headers': 'authorization,content-type',
            },
          );

      Request get(String path, {String origin = 'https://example.com'}) =>
          Request(
            'GET',
            Uri.parse('http://localhost$path'),
            headers: {'origin': origin},
          );

      // Two entries, so this exercises dynamic matching rather than the
      // single-entry collapse to a static header.
      void echoAllowingExample(Firebase f) => f.https.onRequest(
        name: 'echo',
        options: const HttpsOptions(
          cors: Cors(['https://example.com', 'https://other.com']),
        ),
        (request) async => Response.ok('ok'),
      );

      test('onRequest without cors emits no CORS headers', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            (request) async => Response.ok('ok'),
          ),
        );

        final response = await handler(get('/echo'));
        expect(
          response.headers.containsKey('access-control-allow-origin'),
          isFalse,
        );
      });

      test('preflight returns 204 and echoes Authorization', () async {
        final handler = handlerFor(echoAllowingExample);
        final response = await handler(preflight('/echo'));

        expect(response.statusCode, 204);
        expect(
          response.headers['access-control-allow-origin'],
          'https://example.com',
        );
        // The wildcard would not authorise Authorization; it must be echoed.
        expect(
          response.headers['access-control-allow-headers'],
          'authorization,content-type',
        );
        expect(response.headers['vary'], contains('Origin'));
      });

      test('preflight works on a hosting sub-path', () async {
        // The router matches on parts[0], so /echo/deep/path must still resolve
        // to `echo` and answer the preflight.
        final handler = handlerFor(echoAllowingExample);
        final response = await handler(preflight('/echo/deep/path'));

        expect(response.statusCode, 204);
        expect(
          response.headers['access-control-allow-origin'],
          'https://example.com',
        );
      });

      test('disallowed origin gets no allow-origin header', () async {
        final handler = handlerFor(echoAllowingExample);
        final response = await handler(
          preflight('/echo', origin: 'https://evil.com'),
        );

        expect(
          response.headers.containsKey('access-control-allow-origin'),
          isFalse,
        );
      });

      test('callable advertises POST only', () async {
        final handler = handlerFor(
          (f) => f.https.onCall(
            name: 'greet',
            (request, response) async => CallableResult('hi'),
          ),
        );

        final response = await handler(preflight('/greet'));
        expect(response.statusCode, 204);
        expect(response.headers['access-control-allow-methods'], 'POST');
      });

      test('callable preflight carries corsMaxAgeSeconds', () async {
        final handler = handlerFor(
          (f) => f.https.onCall(
            name: 'greet',
            options: const CallableOptions(
              corsMaxAgeSeconds: CorsMaxAgeSeconds(600),
            ),
            (request, response) async => CallableResult('hi'),
          ),
        );

        final response = await handler(preflight('/greet'));
        expect(response.statusCode, 204);
        expect(response.headers['access-control-max-age'], '600');
      });

      test('typed callable preflight carries corsMaxAgeSeconds', () async {
        final handler = handlerFor(
          (f) => f.https.onCallWithData<Map<String, dynamic>, String>(
            name: 'typed',
            fromJson: (json) => json,
            options: const CallableOptions(
              corsMaxAgeSeconds: CorsMaxAgeSeconds(600),
            ),
            (request, response) async => 'hi',
          ),
        );

        final response = await handler(preflight('/typed'));
        expect(response.headers['access-control-max-age'], '600');
      });

      test('callable preflight reads corsMaxAgeSeconds from a param', () async {
        final maxAge = defineInt('CORS_MAX_AGE_SECONDS');
        final handler = handlerFor(
          (f) => f.https.onCall(
            name: 'greet',
            // ignore: non_const_argument_for_const_parameter
            options: CallableOptions(
              corsMaxAgeSeconds: CorsMaxAgeSeconds.param(maxAge),
            ),
            (request, response) async => CallableResult('hi'),
          ),
          environment: {'CORS_MAX_AGE_SECONDS': '900'},
        );

        final response = await handler(preflight('/greet'));
        expect(response.headers['access-control-max-age'], '900');
      });

      test('corsMaxAgeSeconds is resolved on preflights only', () async {
        final maxAge = _CountingExpression(600);
        final handler = handlerFor(
          (f) => f.https.onCall(
            name: 'greet',
            // ignore: non_const_argument_for_const_parameter
            options: CallableOptions(
              corsMaxAgeSeconds: CorsMaxAgeSeconds.expression(maxAge),
            ),
            (request, response) async => CallableResult('hi'),
          ),
        );

        await handler(
          Request(
            'POST',
            Uri.parse('http://localhost/greet'),
            headers: {
              'origin': 'https://example.com',
              'content-type': 'application/json',
            },
            body: '{"data":null}',
          ),
        );
        expect(maxAge.calls, 0);

        final response = await handler(preflight('/greet'));
        expect(response.headers['access-control-max-age'], '600');
        expect(maxAge.calls, 1);
      });

      test('onRequest sends corsMaxAgeSeconds on preflight only', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(
              cors: Cors(['https://example.com', 'https://other.com']),
              corsMaxAgeSeconds: CorsMaxAgeSeconds(600),
            ),
            (request) async => Response.ok('ok'),
          ),
        );

        final preflightResponse = await handler(preflight('/echo'));
        expect(preflightResponse.headers['access-control-max-age'], '600');

        final getResponse = await handler(get('/echo'));
        expect(
          getResponse.headers.containsKey('access-control-max-age'),
          isFalse,
        );
      });

      test('corsMaxAgeSeconds is ignored when CORS is off', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(
              corsMaxAgeSeconds: CorsMaxAgeSeconds(600),
            ),
            (request) async => Response.ok('ok'),
          ),
        );

        final response = await handler(preflight('/echo'));
        expect(response.headers.containsKey('access-control-max-age'), isFalse);
      });

      group('with setGlobalOptions', () {
        tearDown(() => setGlobalOptions(const GlobalOptions()));

        test('callable preflight uses the global corsMaxAgeSeconds', () async {
          final handler = handlerFor((f) {
            setGlobalOptions(
              const GlobalOptions(corsMaxAgeSeconds: CorsMaxAgeSeconds(600)),
            );
            f.https.onCall(
              name: 'greet',
              (request, response) async => CallableResult('hi'),
            );
          });

          final response = await handler(preflight('/greet'));
          expect(response.statusCode, 204);
          expect(response.headers['access-control-max-age'], '600');
        });

        test('function corsMaxAgeSeconds wins over the global one', () async {
          final handler = handlerFor((f) {
            setGlobalOptions(
              const GlobalOptions(corsMaxAgeSeconds: CorsMaxAgeSeconds(600)),
            );
            f.https.onCallWithData<Map<String, dynamic>, String>(
              name: 'typed',
              fromJson: (json) => json,
              options: const CallableOptions(
                corsMaxAgeSeconds: CorsMaxAgeSeconds(60),
              ),
              (request, response) async => 'hi',
            );
          });

          final response = await handler(preflight('/typed'));
          expect(response.headers['access-control-max-age'], '60');
        });

        test('global cors replaces the callable allow-any default', () async {
          final handler = handlerFor((f) {
            setGlobalOptions(
              const GlobalOptions(
                cors: Cors(['https://example.com', 'https://other.com']),
              ),
            );
            f.https.onCall(
              name: 'greet',
              (request, response) async => CallableResult('hi'),
            );
          });

          final allowed = await handler(preflight('/greet'));
          expect(
            allowed.headers['access-control-allow-origin'],
            'https://example.com',
          );

          final denied = await handler(
            preflight('/greet', origin: 'https://evil.com'),
          );
          expect(
            denied.headers.containsKey('access-control-allow-origin'),
            isFalse,
          );
        });

        test('global cors turns on an unconfigured onRequest', () async {
          final handler = handlerFor((f) {
            setGlobalOptions(
              const GlobalOptions(
                cors: Cors(['https://example.com', 'https://other.com']),
              ),
            );
            f.https.onRequest(
              name: 'echo',
              (request) async => Response.ok('ok'),
            );
          });

          final allowed = await handler(get('/echo'));
          expect(
            allowed.headers['access-control-allow-origin'],
            'https://example.com',
          );

          final denied = await handler(
            get('/echo', origin: 'https://evil.com'),
          );
          expect(
            denied.headers.containsKey('access-control-allow-origin'),
            isFalse,
          );
        });

        test('global options set after a function still apply', () async {
          final handler = handlerFor((f) {
            f.https.onCall(
              name: 'greet',
              (request, response) async => CallableResult('hi'),
            );
            setGlobalOptions(
              const GlobalOptions(corsMaxAgeSeconds: CorsMaxAgeSeconds(600)),
            );
          });

          final response = await handler(preflight('/greet'));
          expect(response.headers['access-control-max-age'], '600');
        });

        test('global cors answers onRequest preflights itself', () async {
          var handlerCalls = 0;
          final handler = handlerFor((f) {
            setGlobalOptions(const GlobalOptions(cors: Cors(['*'])));
            f.https.onRequest(name: 'echo', (request) async {
              handlerCalls++;
              return Response.ok('ok');
            });
          });

          final response = await handler(preflight('/echo'));
          expect(response.statusCode, 204);
          expect(handlerCalls, 0);
        });

        test('function cors wins over the global one', () async {
          final handler = handlerFor((f) {
            setGlobalOptions(const GlobalOptions(cors: Cors(['*'])));
            f.https.onRequest(
              name: 'echo',
              options: const HttpsOptions(cors: Cors(<Object>[])),
              (request) async => Response.ok('ok'),
            );
          });

          final response = await handler(get('/echo'));
          expect(
            response.headers.containsKey('access-control-allow-origin'),
            isFalse,
          );
        });
      });

      test('emulator enableCors turns on an unconfigured onRequest', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            (request) async => Response.ok('ok'),
          ),
          emulatorCors: true,
        );

        final response = await handler(get('/echo'));
        expect(
          response.headers['access-control-allow-origin'],
          'https://example.com',
        );
      });

      test('error response from a thrown exception keeps CORS headers', () async {
        // Without this, a callable rejecting a bad token returns a bare 401 and
        // the browser reports an opaque CORS failure instead of the real status.
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(cors: corsAllowAnyOrigin),
            (request) async => throw HttpResponseException.unauthorized(),
          ),
        );

        final response = await handler(get('/echo'));
        expect(response.statusCode, 401);
        expect(
          response.headers['access-control-allow-origin'],
          'https://example.com',
        );
      });

      test('unhandled error response keeps CORS headers', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(cors: corsAllowAnyOrigin),
            (request) async => throw StateError('kaboom'),
          ),
        );

        final response = await handler(get('/echo'));
        expect(response.statusCode, 500);
        expect(
          response.headers['access-control-allow-origin'],
          'https://example.com',
        );
      });

      test('a single allowed origin is emitted statically', () async {
        // Matches how Node.js collapses a one-element allow-list: the header is
        // set regardless of the request, leaving the browser to reject it.
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(cors: Cors(['https://example.com'])),
            (request) async => Response.ok('ok'),
          ),
        );

        final response = await handler(
          get('/echo', origin: 'https://evil.com'),
        );
        expect(
          response.headers['access-control-allow-origin'],
          'https://example.com',
        );
      });

      test('regex origins are matched', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(
              cors: Cors([CorsPattern(r'^https://.*\.example\.com$')]),
            ),
            (request) async => Response.ok('ok'),
          ),
        );

        final ok = await handler(
          get('/echo', origin: 'https://app.example.com'),
        );
        expect(
          ok.headers['access-control-allow-origin'],
          'https://app.example.com',
        );

        final bad = await handler(get('/echo', origin: 'https://evil.com'));
        expect(bad.headers.containsKey('access-control-allow-origin'), isFalse);
      });

      test('emulator enableCors respects an explicit opt-out', () async {
        final handler = handlerFor(
          (f) => f.https.onRequest(
            name: 'echo',
            options: const HttpsOptions(cors: corsDisabled),
            (request) async => Response.ok('ok'),
          ),
          emulatorCors: true,
        );

        final response = await handler(get('/echo'));
        expect(
          response.headers.containsKey('access-control-allow-origin'),
          isFalse,
        );
      });
    });

    group('hosting rewrite path handling', () {
      late Handler handler;

      setUp(() {
        FirebaseEnv.mockEnvironment = {'FIREBASE_PROJECT': 'demo-test'};
        final firebase = createFirebaseInternal();
        firebase.https.onRequest(
          name: 'echo',
          (request) async => Response.ok(request.requestedUri.path),
        );
        handler = createTestHandler(firebase);
      });

      // Hosting rewrite of root path: emulator sends /{function}
      test('/{fn} → handler sees /', () async {
        final request = Request('GET', Uri.parse('http://localhost/echo'));
        final response = await handler(request);
        expect(await response.readAsString(), '/');
      });

      // Hosting rewrite with sub-path: emulator sends /{function}/{rest}
      // Bug: was routing to a function named 'other' instead of 'echo'
      test('/{fn}/{rest} → handler sees /{rest}', () async {
        final request = Request(
          'GET',
          Uri.parse('http://localhost/echo/other'),
        );
        final response = await handler(request);
        expect(await response.readAsString(), '/other');
      });

      // Direct emulator call: /{project}/{region}/{function}
      test('/{project}/{region}/{fn} → handler sees /', () async {
        final request = Request(
          'GET',
          Uri.parse('http://localhost/my-project/us-central1/echo'),
        );
        final response = await handler(request);
        expect(await response.readAsString(), '/');
      });

      // Direct emulator call with sub-path: /{project}/{region}/{function}/{rest}
      test('/{project}/{region}/{fn}/{rest} → handler sees /{rest}', () async {
        final request = Request(
          'GET',
          Uri.parse('http://localhost/my-project/us-central1/echo/other'),
        );
        final response = await handler(request);
        expect(await response.readAsString(), '/other');
      });

      // Emulator sends /{fn}/{a}/{b} for a client request to /{a}/{b} — 3 segments,
      // no header. Must not be confused with /{project}/{region}/{fn} direct format.
      test('/{fn}/{a}/{b} → handler sees /{a}/{b} (no header)', () async {
        final request = Request(
          'GET',
          Uri.parse('http://localhost/echo/deep/path'),
        );
        final response = await handler(request);
        expect(await response.readAsString(), '/deep/path');
      });

      // X-Firebase-Function header: emulator uses /{fn}/{rest} even for deep paths
      test(
        'X-Firebase-Function header routes correctly for deep path',
        () async {
          final request = Request(
            'GET',
            Uri.parse('http://localhost/echo/deep/path'),
            headers: {'x-firebase-function': 'echo'},
          );
          final response = await handler(request);
          expect(await response.readAsString(), '/deep/path');
        },
      );

      test('unknown function returns 404', () async {
        final request = Request('GET', Uri.parse('http://localhost/unknown'));
        final response = await handler(request);
        expect(response.statusCode, 404);
      });
    });
  });
}

final class _CountingExpression extends Expression<int> {
  _CountingExpression(this.result);

  final int result;
  int calls = 0;

  @override
  int runtimeValue() {
    calls++;
    return result;
  }

  @override
  String toCEL() => 'counting';
}
