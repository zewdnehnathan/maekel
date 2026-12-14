import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../constants/app_constants.dart';
import 'api_exception.dart';
import 'token_store.dart';

class ApiClient {
  ApiClient({
    required TokenStore tokenStore,
    String? baseUrl,
    http.Client? httpClient,
  }) : _tokenStore = tokenStore,
       _baseUrl = baseUrl ?? AppConstants.apiBaseUrl,
       _http = httpClient ?? http.Client();

  final TokenStore _tokenStore;
  final String _baseUrl;
  final http.Client _http;
  Future<bool>? _refreshing;
  int? _refreshGeneration;
  static const _timeout = Duration(seconds: 15);

  Future<bool> refreshSession() {
    final generation = _tokenStore.generation;
    if (_refreshGeneration == generation && _refreshing != null)
      return _refreshing!;
    final token = _tokenStore.refreshToken;
    if (token == null) return Future.value(false);
    _refreshGeneration = generation;
    final refresh = _rotateToken(token, generation);
    _refreshing = refresh;
    return refresh.whenComplete(() {
      if (identical(_refreshing, refresh)) _refreshing = null;
    });
  }

  Future<bool> _rotateToken(String token, int generation) async {
    final response = await _http
        .post(
          _uri('/v1/auth/session/refresh'),
          headers: _headers(jsonBody: true),
          body: jsonEncode({'refreshToken': token}),
        )
        .timeout(_timeout);
    if (_tokenStore.generation != generation) return false;
    if (response.statusCode == 401 || response.statusCode == 403) {
      _tokenStore.expire();
      return false;
    }
    final data = _decode(response) as Map<String, dynamic>;
    _tokenStore.rotate(
      data['accessToken'] as String,
      data['refreshToken'] as String,
    );
    return true;
  }

  Future<http.Response> _request(
    bool auth,
    Future<http.Response> Function() send,
  ) async {
    final generation = _tokenStore.generation;
    final previousToken = _tokenStore.accessToken;
    if (auth && previousToken == null) await refreshSession();
    if (auth && _tokenStore.generation != generation) {
      throw ApiException(
        'Session expired',
        statusCode: 401,
        code: 'session_expired',
      );
    }
    final response = await send().timeout(_timeout);
    if (!auth) return response;
    if (_tokenStore.generation != generation) {
      throw ApiException(
        'Session changed',
        statusCode: 401,
        code: 'session_expired',
      );
    }
    if (response.statusCode == 401 &&
        (_tokenStore.accessToken != previousToken || await refreshSession()) &&
        _tokenStore.generation == generation) {
      final retry = await send().timeout(_timeout);
      if (_tokenStore.generation == generation) return retry;
      throw ApiException(
        'Session changed',
        statusCode: 401,
        code: 'session_expired',
      );
    }
    return response;
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final root = _baseUrl.endsWith('/')
        ? _baseUrl.substring(0, _baseUrl.length - 1)
        : _baseUrl;
    final normalized = path.startsWith('/') ? path : '/$path';
    return Uri.parse(
      '$root$normalized',
    ).replace(queryParameters: query == null || query.isEmpty ? null : query);
  }

  Map<String, String> _headers({bool auth = false, bool jsonBody = false}) {
    final headers = <String, String>{'Accept': 'application/json'};
    if (jsonBody) {
      headers['Content-Type'] = 'application/json';
    }
    if (auth) {
      final token = _tokenStore.accessToken;
      if (token == null || token.isEmpty) {
        throw ApiException(
          'Not signed in',
          statusCode: 401,
          code: 'unauthorized',
        );
      }
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  Future<dynamic> get(
    String path, {
    Map<String, String>? query,
    bool auth = false,
  }) async {
    final res = await _request(
      auth,
      () => _http.get(_uri(path, query), headers: _headers(auth: auth)),
    );
    return _decode(res);
  }

  Future<Uint8List> getBytes(String path, {bool auth = false}) async {
    final res = await _request(
      auth,
      () => _http.get(_uri(path), headers: _headers(auth: auth)),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) _decode(res);
    return res.bodyBytes;
  }

  Future<dynamic> post(
    String path, {
    Object? body,
    bool auth = false,
    Map<String, String>? headers,
  }) async {
    final res = await _request(
      auth,
      () => _http.post(
        _uri(path),
        headers: {
          ..._headers(auth: auth, jsonBody: body != null),
          ...?headers,
        },
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return _decode(res);
  }

  Future<dynamic> put(String path, {Object? body, bool auth = false}) async {
    final res = await _request(
      auth,
      () => _http.put(
        _uri(path),
        headers: _headers(auth: auth, jsonBody: body != null),
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return _decode(res);
  }

  Future<dynamic> patch(String path, {Object? body, bool auth = false}) async {
    final res = await _request(
      auth,
      () => _http.patch(
        _uri(path),
        headers: _headers(auth: auth, jsonBody: body != null),
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return _decode(res);
  }

  Future<dynamic> delete(String path, {bool auth = false}) async {
    final res = await _request(
      auth,
      () => _http.delete(_uri(path), headers: _headers(auth: auth)),
    );
    return _decode(res);
  }

  /// Multipart upload (e.g. market photo). [bytes] is the file body.
  Future<dynamic> postMultipart(
    String path, {
    required List<int> bytes,
    required String filename,
    Map<String, String>? query,
    String fieldName = 'file',
    String contentType = 'image/jpeg',
    bool auth = false,
  }) async {
    final request = http.MultipartRequest('POST', _uri(path, query));
    request.headers.addAll(_headers(auth: auth));
    MediaType? mediaType;
    try {
      mediaType = MediaType.parse(contentType);
    } catch (_) {
      mediaType = MediaType('image', 'jpeg');
    }
    request.files.add(
      http.MultipartFile.fromBytes(
        fieldName,
        bytes,
        filename: filename,
        contentType: mediaType,
      ),
    );
    final streamed = await _http.send(request);
    final res = await http.Response.fromStream(streamed);
    return _decode(res);
  }

  dynamic _decode(http.Response res) {
    final raw = res.body.isEmpty ? null : jsonDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return raw;
    }
    String message = 'Request failed (${res.statusCode})';
    String? code;
    if (raw is Map<String, dynamic>) {
      message = (raw['message'] as String?) ?? message;
      code = raw['error'] as String?;
    }
    throw ApiException(message, statusCode: res.statusCode, code: code);
  }
}
