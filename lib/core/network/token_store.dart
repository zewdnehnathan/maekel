import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class TokenStore {
  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static const _refreshKey = 'maekel.refresh_token';
  String? _accessToken;
  String? _refreshToken;
  int _generation = 0;
  Future<void> _writes = Future.value();
  VoidCallback? onExpired;

  String? get accessToken => _accessToken;
  String? get refreshToken => _refreshToken;
  int get generation => _generation;

  void setAccessToken(String? token) {
    _accessToken = token;
  }

  void startSession(String? access, String? refresh) {
    _generation++;
    rotate(access, refresh);
  }

  void rotate(String? access, String? refresh) {
    _accessToken = access;
    _refreshToken = refresh;
    if (!kIsWeb) {
      _writes = _writes.then((_) async {
        try {
          if (refresh == null) {
            await _secure.delete(key: _refreshKey);
          } else {
            await _secure.write(key: _refreshKey, value: refresh);
          }
        } catch (_) {
          // A platform without secure storage can still use an in-memory session.
        }
      });
    }
  }

  Future<String?> storedRefreshToken() async {
    if (kIsWeb) return null;
    try {
      await _writes;
      return await _secure.read(key: _refreshKey);
    } catch (_) {
      return null;
    }
  }

  void clear() {
    startSession(null, null);
  }

  void expire() {
    clear();
    onExpired?.call();
  }
}
