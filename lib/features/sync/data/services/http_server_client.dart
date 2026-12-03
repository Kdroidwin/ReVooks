import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mekuru/core/services/http_transport.dart';

import 'server_client.dart';

/// Transport shared by the HTTP-backed clients: base-URL normalization,
/// request timeout, transport-error → [SyncException] mapping, and JSON
/// decoding. Subclasses put authentication in [send].
abstract class HttpServerClient implements ServerClient {
  final String baseUrl;
  final http.Client httpClient;
  final Duration requestTimeout;

  /// Server name used in error messages.
  final String serverName;

  HttpServerClient({
    required String baseUrl,
    required this.serverName,
    http.Client? httpClient,
    this.requestTimeout = const Duration(seconds: 15),
  }) : baseUrl = baseUrl.endsWith('/')
           ? baseUrl.substring(0, baseUrl.length - 1)
           : baseUrl,
       httpClient = httpClient ?? http.Client();

  /// Send a request and return the response whatever its status; transport
  /// failures (timeout, unreachable host) become [SyncException]s.
  Future<http.Response> sendRaw(
    String method,
    String path, {
    Map<String, String>? headers,
    Map<String, dynamic>? body,
  }) async {
    try {
      var uri = Uri.parse('$baseUrl$path');
      var currentMethod = method;
      final requestHeaders = <String, String>{
        'Accept': 'application/json',
        ...?headers,
      };
      var requestBody = body == null ? null : jsonEncode(body);
      if (requestBody != null) {
        requestHeaders['Content-Type'] = 'application/json';
      }

      // package:http forwards non-standard headers on redirects. API keys
      // such as Komga's X-API-Key are therefore copied to a redirected host.
      // Preserve normal same-origin redirects, but never send credentials to
      // a different origin (or downgrade an HTTPS request).
      const maxRedirects = 5;
      for (var redirectCount = 0; ; redirectCount++) {
        final request = http.Request(currentMethod, uri)
          ..followRedirects = false
          ..headers.addAll(requestHeaders);
        if (requestBody != null) request.body = requestBody;

        final response = await sendWithTimeout(
          httpClient,
          request,
          timeout: requestTimeout,
        );
        if (!_isRedirect(response.statusCode)) return response;
        final location = _headerValue(response.headers, 'location');
        if (location == null || redirectCount >= maxRedirects) return response;

        final Uri nextUri;
        try {
          nextUri = uri.resolve(location);
        } on FormatException {
          return response;
        }
        if (!_hasSameOrigin(uri, nextUri) || nextUri.userInfo.isNotEmpty) {
          return response;
        }

        final changesToGet =
            response.statusCode == 303 &&
                currentMethod.toUpperCase() != 'HEAD' ||
            (response.statusCode == 301 || response.statusCode == 302) &&
                currentMethod.toUpperCase() == 'POST';
        if (changesToGet) {
          currentMethod = 'GET';
          requestBody = null;
          requestHeaders.removeWhere(
            (name, _) => const {
              'content-type',
              'content-length',
              'content-encoding',
            }.contains(name.toLowerCase()),
          );
        }
        uri = nextUri;
      }
    } on NetworkException catch (e) {
      throw SyncException(
        0,
        e.timedOut
            ? '$serverName server timed out'
            : 'Cannot reach $serverName server: ${e.message}',
      );
    }
  }

  static bool _isRedirect(int statusCode) =>
      statusCode == 301 ||
      statusCode == 302 ||
      statusCode == 303 ||
      statusCode == 307 ||
      statusCode == 308;

  static String? _headerValue(Map<String, String> headers, String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) return entry.value;
    }
    return null;
  }

  static bool _hasSameOrigin(Uri first, Uri second) =>
      (first.scheme == 'http' || first.scheme == 'https') &&
      first.scheme.toLowerCase() == second.scheme.toLowerCase() &&
      first.host.toLowerCase() == second.host.toLowerCase() &&
      first.port == second.port &&
      second.userInfo.isEmpty;

  /// Authenticated request that must succeed (2xx), else [SyncException].
  Future<http.Response> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
  });

  /// [response] when it is 2xx; throws [SyncException] otherwise.
  http.Response ensureSuccess(
    http.Response response,
    String method,
    String path,
  ) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncException(
        response.statusCode,
        '$serverName request failed: $method $path',
        reason: refusalReason(response),
      );
    }
    return response;
  }

  /// [SyncException.reason] for a failed [response]; null when the server
  /// gives none this client knows.
  String? refusalReason(http.Response response) => null;

  Future<dynamic> getJson(String path) async =>
      decodeJsonBody(await send('GET', path));

  @override
  void dispose() => httpClient.close();
}
