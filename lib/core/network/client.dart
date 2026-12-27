import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:onexray/core/errors/failure.dart';
import 'package:onexray/core/network/constants.dart';
import 'package:onexray/core/network/https_connector.dart';
import 'package:onexray/core/network/model.dart';
import 'package:onexray/core/proxy/host.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:package_info_plus/package_info_plus.dart';

class NetClient {
  static final NetClient _singleton = NetClient._internal();

  factory NetClient() => _singleton;

  NetClient._internal()
    : _downloadClient = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 60),
        ),
      ),
      _activeProxyPortListenable = DesktopProxyHost().activeProxyPortListenable,
      _httpsConnector = const HttpsFallbackConnector() {
    _attachProxyAdapter(_activeProxyPortListenable!);
  }

  @visibleForTesting
  NetClient.forTesting(
    Dio client, {
    ValueListenable<int?>? activeProxyPort,
    HttpsFallbackConnector? httpsConnector,
  }) : _downloadClient = client,
       _activeProxyPortListenable = activeProxyPort,
       _httpsConnector = httpsConnector ?? const HttpsFallbackConnector(),
       _initFuture = Future.value() {
    if (activeProxyPort != null) {
      _attachProxyAdapter(activeProxyPort);
    } else if (httpsConnector != null) {
      _downloadClient.httpClientAdapter = _buildHttpClientAdapter();
    }
  }

  //========================
  final Dio _downloadClient;
  final ValueListenable<int?>? _activeProxyPortListenable;
  final HttpsFallbackConnector _httpsConnector;

  Future<void>? _initFuture;

  String get downloadUserAgent =>
      _downloadClient.options.headers['User-Agent']?.toString() ?? '';

  /// Creates an [HttpClient] that automatically routes non-loopback requests
  /// through the active desktop local proxy when Proxy mode is running, and
  /// applies dual-stack TCP + TLS fallback for direct HTTPS hostnames.
  HttpClient createHttpClient({
    Duration? connectionTimeout,
    Duration? idleTimeout,
    HttpsFallbackConnector? httpsConnector,
  }) {
    final client = HttpClient();
    if (connectionTimeout != null) {
      client.connectionTimeout = connectionTimeout;
    }
    if (idleTimeout != null) {
      client.idleTimeout = idleTimeout;
    }
    client.connectionFactory = (httpsConnector ?? _httpsConnector).connect;
    client.findProxy = (uri) =>
        resolveProxy(uri, activeProxyPort: _activeProxyPortListenable?.value);
    return client;
  }

  static bool isLoopbackHost(String host) {
    var normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return true;
    if (normalized.startsWith('[') && normalized.endsWith(']')) {
      normalized = normalized.substring(1, normalized.length - 1);
    }
    final zoneIndex = normalized.indexOf('%');
    if (zoneIndex != -1) {
      normalized = normalized.substring(0, zoneIndex);
    }
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    if (normalized.isEmpty ||
        normalized == 'localhost' ||
        normalized.endsWith('.localhost')) {
      return true;
    }
    final address = InternetAddress.tryParse(normalized);
    if (address == null) return false;
    if (address.isLoopback) return true;
    final raw = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return raw.length == 4 && raw[0] == 127;
    }
    // IPv4-mapped IPv6 loopback (::ffff:127.0.0.0/104).
    return raw.length == 16 &&
        raw.sublist(0, 10).every((byte) => byte == 0) &&
        raw[10] == 0xff &&
        raw[11] == 0xff &&
        raw[12] == 127;
  }

  static String resolveProxy(
    Uri uri, {
    int? activeProxyPort,
    String Function(Uri uri)? environmentProxy,
  }) {
    if (isLoopbackHost(uri.host)) {
      return 'DIRECT';
    }
    if (activeProxyPort != null &&
        activeProxyPort > 0 &&
        activeProxyPort <= 65535) {
      return 'PROXY ${NetConstants.proxyHost}:$activeProxyPort';
    }
    return (environmentProxy ?? HttpClient.findProxyFromEnvironment)(uri);
  }

  void _attachProxyAdapter(ValueListenable<int?> listenable) {
    _downloadClient.httpClientAdapter = _buildHttpClientAdapter();
    listenable.addListener(_handleActiveProxyPortChanged);
  }

  IOHttpClientAdapter _buildHttpClientAdapter() => IOHttpClientAdapter(
    createHttpClient: () =>
        createHttpClient(idleTimeout: const Duration(seconds: 3)),
  );

  void _handleActiveProxyPortChanged() {
    final previous = _downloadClient.httpClientAdapter;
    _downloadClient.httpClientAdapter = _buildHttpClientAdapter();
    previous.close(force: false);
  }

  @visibleForTesting
  void disposeForTesting() {
    _activeProxyPortListenable?.removeListener(_handleActiveProxyPortChanged);
    _downloadClient.httpClientAdapter.close(force: true);
  }

  Future<void> asyncInit() {
    return _initFuture ??= _initialize();
  }

  Future<void> _initialize() async {
    _downloadClient.options.headers['User-Agent'] = await defaultUserAgent();
  }

  static Future<String> defaultUserAgent() async {
    var version = '0.0.0';
    var userAgent = 'OneXray (${Platform.operatingSystem})';
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      version = packageInfo.version;
      userAgent =
          'OneXray/$version '
          '(${packageInfo.packageName}; build:${packageInfo.buildNumber}; '
          '${Platform.operatingSystem})';
    } catch (error) {
      ygLogger('Unable to build the OneXray User-Agent: $error');
    }
    // Providers can select an Xray JSON template by this leading product.
    return 'v2rayN/$version $userAgent';
  }

  static const _maxDownloadRedirects = 8;

  static bool isHttpsDownloadUri(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      uri.port > 0 &&
      uri.port <= 65535;

  Future<String?> getText(
    String url, {
    DownloadRequestHeaders? requestHeaders,
    bool httpsOnly = false,
  }) async =>
      (await getTextResponse(
        url,
        requestHeaders: requestHeaders,
        httpsOnly: httpsOnly,
      )).data ??
      '';

  Future<Response<String>> getTextResponse(
    String url, {
    DownloadRequestHeaders? requestHeaders,
    bool httpsOnly = false,
  }) async {
    try {
      var uri = Uri.parse(url);
      if (httpsOnly && !isHttpsDownloadUri(uri)) {
        throw const AppFailure(
          FailureCategory.input,
          'downloadUrl',
          cause: 'A valid HTTPS download URL is required',
        );
      }
      await asyncInit();
      final headers = requestHeaders?.toHttpHeaders();
      for (
        var redirectCount = 0;
        redirectCount <= _maxDownloadRedirects;
        redirectCount++
      ) {
        final res = await _downloadClient.getUri<String>(
          uri,
          options: Options(
            responseType: ResponseType.plain,
            headers: headers,
            followRedirects: false,
            validateStatus: (status) =>
                status != null && status >= 200 && status < 400,
          ),
        );
        final status = res.statusCode ?? 0;
        if (status < 300) {
          return res;
        }
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (location == null ||
            location.isEmpty ||
            redirectCount == _maxDownloadRedirects) {
          throw const AppFailure(
            FailureCategory.network,
            'redirect',
            cause: 'Missing redirect location or too many redirects',
          );
        }
        final next = uri.resolve(location);
        if (next.scheme != uri.scheme ||
            next.host != uri.host ||
            next.port != uri.port) {
          // Consent belongs to the subscription origin, not a redirect target.
          // Do not restore the identifier later in the redirect chain.
          headers?.remove('x-hwid');
        }
        uri = next;
        if (httpsOnly && !isHttpsDownloadUri(uri)) {
          throw const AppFailure(
            FailureCategory.network,
            'redirect',
            cause: 'Download redirected to a non-HTTPS URL',
          );
        }
      }
      throw const AppFailure(
        FailureCategory.network,
        'redirect',
        cause: 'Too many download redirects',
      );
    } catch (e) {
      // Subscription URLs can contain credentials; never log the request URI.
      ygLogger('text download failed: ${failureDetails(e)}');
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> getJson(String url) async {
    try {
      await asyncInit();
      final res = await _downloadClient.get<Map<String, dynamic>>(url);
      return res.data;
    } catch (e) {
      ygLogger('JSON download failed: ${failureDetails(e)}');
      rethrow;
    }
  }

  /// Streams a binary download directly to [savePath], enforcing HTTPS across
  /// every redirect hop and reporting byte progress.
  Future<void> downloadFile(
    String url,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
    bool httpsOnly = true,
  }) async {
    IOSink? sink;
    final output = File(savePath);
    try {
      var uri = Uri.parse(url);
      if (httpsOnly && !isHttpsDownloadUri(uri)) {
        throw const AppFailure(
          FailureCategory.input,
          'downloadUrl',
          cause: 'A valid HTTPS download URL is required',
        );
      }
      await asyncInit();
      Response<ResponseBody>? response;
      for (
        var redirectCount = 0;
        redirectCount <= _maxDownloadRedirects;
        redirectCount++
      ) {
        final res = await _downloadClient.getUri<ResponseBody>(
          uri,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            receiveTimeout: const Duration(minutes: 5),
            followRedirects: false,
            validateStatus: (status) =>
                status != null && status >= 200 && status < 400,
          ),
        );
        final status = res.statusCode ?? 0;
        if (status < 300) {
          response = res;
          break;
        }
        await res.data?.stream.drain<void>();
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (location == null ||
            location.isEmpty ||
            redirectCount == _maxDownloadRedirects) {
          throw const AppFailure(
            FailureCategory.network,
            'redirect',
            cause: 'Missing redirect location or too many redirects',
          );
        }
        uri = uri.resolve(location);
        if (httpsOnly && !isHttpsDownloadUri(uri)) {
          throw const AppFailure(
            FailureCategory.network,
            'redirect',
            cause: 'Download redirected to a non-HTTPS URL',
          );
        }
      }
      final body = response?.data;
      if (response == null || body == null) {
        throw const AppFailure(
          FailureCategory.network,
          'download',
          cause: 'Download returned an empty response',
        );
      }
      final total =
          int.tryParse(
            response.headers.value(HttpHeaders.contentLengthHeader) ?? '',
          ) ??
          -1;
      await output.parent.create(recursive: true);
      sink = output.openWrite();
      var received = 0;
      await for (final chunk in body.stream) {
        if (cancelToken?.isCancelled ?? false) {
          throw DioException.requestCancelled(
            requestOptions: response.requestOptions,
            reason: cancelToken?.cancelError,
          );
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
    } catch (e) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        if (output.existsSync()) {
          output.deleteSync();
        }
      } catch (_) {}
      ygLogger('file download failed: ${failureDetails(e)}');
      rethrow;
    }
  }
}
