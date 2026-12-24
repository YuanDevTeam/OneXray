import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:onexray/core/errors/failure.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/service/advanced/xray/geodata/model.dart';
import 'package:onexray/service/advanced/xray/geodata/progress.dart';

class GeoDataHttpValidators {
  final String? etag;
  final String? lastModified;

  const GeoDataHttpValidators({this.etag, this.lastModified});

  bool get isEmpty => etag == null && lastModified == null;
}

class GeoDataDownloadResult {
  final bool notModified;
  final GeoDataHttpValidators validators;

  const GeoDataDownloadResult({
    this.notModified = false,
    this.validators = const GeoDataHttpValidators(),
  });
}

/// Keep every redirect HTTPS and bound downloads before indexing/publication.
Future<GeoDataDownloadResult> downloadGeoData(
  String url,
  File destination, [
  GeoDataDownloadProgress? onProgress,
  GeoDataHttpValidators? validators,
]) => _downloadGeoData(
  url,
  destination,
  onProgress: onProgress,
  validators: validators,
  resolveUri: GeoDataInput.httpsUri,
  netClient: NetClient(),
);

@visibleForTesting
Future<GeoDataDownloadResult> downloadGeoDataForTesting(
  String url,
  File destination, {
  GeoDataDownloadProgress? onProgress,
  GeoDataHttpValidators? validators,
  Uri Function(String value)? resolveUri,
  NetClient? netClient,
}) => _downloadGeoData(
  url,
  destination,
  onProgress: onProgress,
  validators: validators,
  resolveUri: resolveUri ?? GeoDataInput.httpsUri,
  netClient: netClient ?? NetClient(),
);

Future<GeoDataDownloadResult> _downloadGeoData(
  String url,
  File destination, {
  required GeoDataDownloadProgress? onProgress,
  required GeoDataHttpValidators? validators,
  required Uri Function(String value) resolveUri,
  required NetClient netClient,
}) async {
  var uri = resolveUri(url);
  final requestEtag = _sanitizeEtag(validators?.etag);
  final requestLastModified = _sanitizeHeaderValue(validators?.lastModified);
  final conditional = requestEtag != null || requestLastModified != null;
  await netClient.asyncInit();
  for (var redirects = 0; redirects <= 5; redirects++) {
    final client = netClient.createHttpClient(
      connectionTimeout: const Duration(seconds: 10),
    );
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        netClient.downloadUserAgent,
      );
      if (requestEtag != null) {
        request.headers.set(HttpHeaders.ifNoneMatchHeader, requestEtag);
      }
      if (requestLastModified != null) {
        request.headers.set(
          HttpHeaders.ifModifiedSinceHeader,
          requestLastModified,
        );
      }
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if ({301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null) {
          throw const FormatException('Invalid Geodata redirect');
        }
        uri = resolveUri(uri.resolve(location).toString());
        continue;
      }
      if (response.statusCode == HttpStatus.notModified && conditional) {
        await response.drain<void>();
        return GeoDataDownloadResult(
          notModified: true,
          validators: GeoDataHttpValidators(
            etag: _singleEtag(response.headers) ?? requestEtag,
            lastModified:
                _singleHeader(
                  response.headers,
                  HttpHeaders.lastModifiedHeader,
                ) ??
                requestLastModified,
          ),
        );
      }
      const limit = 512 * 1024 * 1024;
      if (response.statusCode != HttpStatus.ok) {
        throw AppFailure(
          FailureCategory.network,
          'httpStatus',
          cause: 'HTTP ${response.statusCode}',
        );
      }
      if (response.contentLength > limit) {
        throw const AppFailure(
          FailureCategory.input,
          'contentTooLarge',
          cause: 'Geodata exceeds the 512 MiB download limit',
        );
      }
      final decompressed =
          response.compressionState ==
          HttpClientResponseCompressionState.decompressed;
      final total = response.contentLength > 0 && !decompressed
          ? response.contentLength
          : null;
      var received = 0;
      onProgress?.call(received, total);
      final sink = destination.openWrite();
      try {
        await sink.addStream(
          response
              .map((chunk) {
                received += chunk.length;
                if (received > limit) {
                  throw const FormatException('Geodata file is too large');
                }
                onProgress?.call(received, total);
                return chunk;
              })
              .timeout(const Duration(seconds: 60)),
        );
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (received == 0) throw const FormatException('Geodata file is empty');
      return GeoDataDownloadResult(
        validators: GeoDataHttpValidators(
          etag: _singleEtag(response.headers),
          lastModified: _singleHeader(
            response.headers,
            HttpHeaders.lastModifiedHeader,
          ),
        ),
      );
    } finally {
      client.close(force: true);
    }
  }
  throw const FormatException('Too many Geodata redirects');
}

String? _singleEtag(HttpHeaders headers) =>
    _sanitizeEtag(_singleHeader(headers, HttpHeaders.etagHeader));

String? _sanitizeEtag(String? value) {
  final sanitized = _sanitizeHeaderValue(value);
  if (sanitized == null) return null;
  return RegExp(r'^(?:W/)?"[^"]*"$').hasMatch(sanitized) ? sanitized : null;
}

String? _singleHeader(HttpHeaders headers, String name) {
  final values = headers[name];
  if (values == null || values.length != 1) return null;
  return _sanitizeHeaderValue(values.single);
}

String? _sanitizeHeaderValue(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty ||
      trimmed.length > 1024 ||
      trimmed.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
    return null;
  }
  return trimmed;
}
