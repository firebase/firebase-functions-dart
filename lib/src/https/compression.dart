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

import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:shelf/shelf.dart';

/// Bodies smaller than this are sent as is, like the `compression` middleware
/// used with Express: gzip framing makes tiny bodies larger.
@visibleForTesting
const gzipMinBytes = 1024;

const _compressibleMimeTypes = {
  'application/javascript',
  'application/json',
  'application/xml',
  'image/svg+xml',
};

/// Gzips a response body when the client accepts it.
///
/// Cloud Run does not compress responses, and `dart:io`'s
/// `HttpServer.autoCompress` skips any response with a `Content-Length`, which
/// Shelf sets for every in-memory body. Without this, a callable returning a
/// large JSON document is sent uncompressed.
///
/// Only bodies of known length are compressed, so a streamed response such as
/// a callable's server-sent events is never buffered. A response that already
/// has a `Content-Encoding`, a non-text type or a body under [gzipMinBytes] is
/// left as is.
Handler gzipResponseMiddleware(Handler innerHandler) => (request) async {
  final response = await innerHandler(request);
  if (!_isCompressible(request, response)) return response;

  final vary = _withAcceptEncoding(response.headers['vary']);
  if (!_acceptsGzip(request.headers['accept-encoding'])) {
    return response.change(headers: {'vary': vary});
  }

  final body = await response
      .read()
      .fold(BytesBuilder(copy: false), (builder, chunk) => builder..add(chunk))
      .then((builder) => builder.takeBytes());
  return response.change(
    body: gzip.encode(body),
    headers: {'content-encoding': 'gzip', 'vary': vary},
  );
};

bool _isCompressible(Request request, Response response) {
  final length = response.contentLength;
  final mimeType = response.mimeType;
  return request.method.toUpperCase() != 'HEAD' &&
      response.statusCode >= 200 &&
      response.statusCode != 204 &&
      response.statusCode != 304 &&
      length != null &&
      length >= gzipMinBytes &&
      !response.headers.containsKey('content-encoding') &&
      mimeType != null &&
      _isCompressibleMimeType(mimeType.toLowerCase());
}

bool _isCompressibleMimeType(String mimeType) =>
    (mimeType.startsWith('text/') && mimeType != 'text/event-stream') ||
    _compressibleMimeTypes.contains(mimeType) ||
    mimeType.endsWith('+json') ||
    mimeType.endsWith('+xml');

/// Whether an `Accept-Encoding` header allows gzip, honouring `q=0`.
bool _acceptsGzip(String? acceptEncoding) {
  if (acceptEncoding == null) return false;
  double? gzipQuality;
  double? anyQuality;
  for (final entry in acceptEncoding.split(',')) {
    final parts = entry.split(';');
    final coding = parts.first.trim().toLowerCase();
    var quality = 1.0;
    for (final param in parts.skip(1)) {
      final [name, ...value] = param.split('=');
      if (name.trim().toLowerCase() == 'q' && value.isNotEmpty) {
        quality = double.tryParse(value.join('=').trim()) ?? 0;
      }
    }
    if (coding == 'gzip' || coding == 'x-gzip') gzipQuality = quality;
    if (coding == '*') anyQuality = quality;
  }
  return (gzipQuality ?? anyQuality ?? 0) > 0;
}

/// Adds `Accept-Encoding` to [vary], keeping the values already there.
String _withAcceptEncoding(String? vary) {
  if (vary == null || vary.trim().isEmpty) return 'Accept-Encoding';
  final values = vary.split(',').map((value) => value.trim());
  if (values.contains('*')) return '*';
  if (values.any((value) => value.toLowerCase() == 'accept-encoding')) {
    return vary;
  }
  return '$vary, Accept-Encoding';
}
