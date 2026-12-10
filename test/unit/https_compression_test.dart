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

import 'package:firebase_functions/src/https/compression.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  group('gzipResponseMiddleware', () {
    final largeJson = jsonEncode({
      'result': List.generate(200, (i) => {'id': i, 'title': 'Item $i'}),
    });

    Request request({
      String method = 'POST',
      String? acceptEncoding = 'gzip, deflate, br',
    }) => Request(
      method,
      Uri.parse('http://localhost/fn'),
      headers: {'accept-encoding': ?acceptEncoding},
    );

    Future<Response> serve(Response response, Request request) async =>
        gzipResponseMiddleware((_) => response)(request);

    Response json(String body, {Map<String, String> headers = const {}}) =>
        Response.ok(
          body,
          headers: {'content-type': 'application/json', ...headers},
        );

    Future<List<int>> bytes(Response response) =>
        response.read().expand((chunk) => chunk).toList();

    test('gzips a large JSON body when the client accepts gzip', () async {
      final response = await serve(json(largeJson), request());

      expect(response.headers['content-encoding'], 'gzip');
      expect(response.headers['vary'], 'Accept-Encoding');
      final body = await bytes(response);
      expect(response.contentLength, body.length);
      expect(body.length, lessThan(utf8.encode(largeJson).length));
      expect(utf8.decode(gzip.decode(body)), largeJson);
    });

    test('keeps the status code and other headers', () async {
      final response = await serve(
        Response(
          400,
          body: largeJson,
          headers: {'content-type': 'application/json', 'x-custom': 'kept'},
        ),
        request(),
      );

      expect(response.statusCode, 400);
      expect(response.headers['x-custom'], 'kept');
      expect(response.headers['content-encoding'], 'gzip');
    });

    test(
      'sends the body as is, with Vary, when gzip is not accepted',
      () async {
        for (final acceptEncoding in [null, 'br', 'gzip;q=0', 'identity']) {
          final response = await serve(
            json(largeJson),
            request(acceptEncoding: acceptEncoding),
          );

          expect(
            response.headers['content-encoding'],
            isNull,
            reason: '$acceptEncoding',
          );
          expect(response.headers['vary'], 'Accept-Encoding');
          expect(await response.readAsString(), largeJson);
        }
      },
    );

    test('accepts gzip through a wildcard or a non-zero quality', () async {
      for (final acceptEncoding in ['*', 'GZIP', 'br, gzip;q=0.5', 'x-gzip']) {
        final response = await serve(
          json(largeJson),
          request(acceptEncoding: acceptEncoding),
        );

        expect(
          response.headers['content-encoding'],
          'gzip',
          reason: acceptEncoding,
        );
      }
    });

    test('lets an explicit gzip;q=0 win over a wildcard', () async {
      final response = await serve(
        json(largeJson),
        request(acceptEncoding: '*, gzip;q=0'),
      );

      expect(response.headers['content-encoding'], isNull);
    });

    test('appends Accept-Encoding to an existing Vary', () async {
      final response = await serve(
        json(largeJson, headers: {'vary': 'Origin'}),
        request(),
      );

      expect(response.headers['vary'], 'Origin, Accept-Encoding');
    });

    test('keeps a Vary that already lists Accept-Encoding or *', () async {
      for (final vary in ['accept-encoding', '*']) {
        final response = await serve(
          json(largeJson, headers: {'vary': vary}),
          request(),
        );

        expect(response.headers['vary'], vary);
      }
    });

    test('gzips text and structured text types', () async {
      for (final type in [
        'text/plain',
        'text/html; charset=utf-8',
        'application/javascript',
        'application/problem+json',
        'image/svg+xml',
      ]) {
        final response = await serve(
          Response.ok(largeJson, headers: {'content-type': type}),
          request(),
        );

        expect(response.headers['content-encoding'], 'gzip', reason: type);
      }
    });

    group('leaves the response untouched', () {
      Future<void> expectUntouched(Response original, [Request? req]) async {
        final response = await serve(original, req ?? request());
        expect(response, same(original));
      }

      test('for a body under the threshold', () async {
        await expectUntouched(json('x' * (gzipMinBytes - 1)));
      });

      test('for a streamed body of unknown length', () async {
        await expectUntouched(
          Response.ok(
            Stream.value(utf8.encode(largeJson)),
            headers: {'content-type': 'application/json'},
          ),
        );
      });

      test('for server-sent events, even of known length', () async {
        await expectUntouched(
          Response.ok(
            largeJson,
            headers: {'content-type': 'text/event-stream'},
          ),
        );
      });

      test('for a body that already has a Content-Encoding', () async {
        await expectUntouched(
          json(largeJson, headers: {'content-encoding': 'br'}),
        );
      });

      test('for a non-text type', () async {
        await expectUntouched(
          Response.ok(largeJson, headers: {'content-type': 'image/png'}),
        );
      });

      test('for a body without a Content-Type', () async {
        await expectUntouched(Response.ok(utf8.encode(largeJson)));
      });

      test('for a HEAD request', () async {
        await expectUntouched(json(largeJson), request(method: 'HEAD'));
      });

      test('for a 204 or 304 response', () async {
        await expectUntouched(Response(204));
        await expectUntouched(Response.notModified());
      });
    });
  });
}
