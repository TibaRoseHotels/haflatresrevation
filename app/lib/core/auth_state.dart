import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'models.dart';

abstract class TokenStore {
  Future<String?> readToken();
  Future<void> writeToken(String token);
  Future<void> deleteToken();
}

class PrefsTokenStore implements TokenStore {
  static const _key = 'nye_auth_token';
  @override
  Future<String?> readToken() async => (await SharedPreferences.getInstance()).getString(_key);
  @override
  Future<void> writeToken(String token) async => (await SharedPreferences.getInstance()).setString(_key, token);
  @override
  Future<void> deleteToken() async => (await SharedPreferences.getInstance()).remove(_key);
}

class AuthState extends ChangeNotifier {
  AuthState(this.api, {TokenStore? store}) : _store = store ?? PrefsTokenStore() {
    api.onUnauthorized = () => _clearLocalSession();
  }

  final ApiClient api;
  final TokenStore _store;
  UserInfo? user;
  bool ready = false;
  String? initError;
  bool _loggingOut = false;
  bool _refreshing = false;
  Timer? _refreshTimer;
  DateTime? _expiresAt;

  static const _refreshThreshold = Duration(hours: 4);

  /// Restore a saved session and validate it with the server.
  /// Network failures preserve the stored token so users can retry instead of losing sessions.
  Future<void> init() async {
    initError = null;
    try {
      final t = await _store.readToken();
      if (t != null && t.isNotEmpty) {
        api.token = t;
        _expiresAt = _decodeExp(t);
        user = UserInfo.fromJson(await api.call('me') as Map);
        _startRefreshTimer();
        unawaited(refreshIfNeeded());
      }
    } on ApiException catch (e) {
      if (e.code == 'UNAUTHORIZED') {
        await _clearLocalSession(notify: false);
      } else {
        initError = e.message;
      }
    } catch (_) {
      initError = api.lang == 'en' ? 'Unable to verify session' : 'تعذر التحقق من الجلسة';
    }
    ready = true;
    notifyListeners();
  }

  Future<void> retryInit() async {
    ready = false;
    notifyListeners();
    await init();
  }

  Future<void> login(String username, String password) async {
    final data = await api.call('login', {'username': username, 'password': password}) as Map;
    await _applySession(data);
    initError = null;
    notifyListeners();
  }

  /// Proactively renews the 8-hour HMAC session token when less than 4 hours remain.
  Future<void> refreshIfNeeded({bool force = false}) async {
    if (_refreshing || user == null || api.token == null) return;
    final exp = _expiresAt ?? _decodeExp(api.token!);
    if (!force && exp != null && exp.difference(DateTime.now()) > _refreshThreshold) {
      return;
    }
    _refreshing = true;
    try {
      final data = await api.call('refreshToken') as Map;
      await _applySession(data);
      notifyListeners();
    } on ApiException catch (e) {
      if (e.code == 'UNAUTHORIZED') {
        await _clearLocalSession();
      }
    } catch (_) {
      // Transient network error: keep existing valid token until next check
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _applySession(Map data) async {
    final tok = '${data['token']}';
    api.token = tok;
    await _store.writeToken(tok);
    user = UserInfo.fromJson(data['user'] as Map);
    final expMs = data['expiresAt'];
    _expiresAt = (expMs is num)
        ? DateTime.fromMillisecondsSinceEpoch(expMs.toInt())
        : _decodeExp(tok);
    _startRefreshTimer();
  }

  void _startRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      unawaited(refreshIfNeeded());
    });
  }

  DateTime? _decodeExp(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 2) return null;
      final normalized = base64Url.normalize(parts[0]);
      final jsonMap = jsonDecode(utf8.decode(base64Url.decode(normalized))) as Map;
      final exp = jsonMap['exp'];
      if (exp is num) return DateTime.fromMillisecondsSinceEpoch(exp.toInt());
    } catch (_) {}
    return null;
  }

  Future<void> logout() async {
    if (_loggingOut) return;
    _loggingOut = true;
    try {
      if (api.token != null) {
        await api.call('logout').timeout(const Duration(seconds: 5));
      }
    } catch (_) {
      // Proceed with local clear even if offline
    } finally {
      await _clearLocalSession();
      _loggingOut = false;
    }
  }

  Future<void> _clearLocalSession({bool notify = true}) async {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _expiresAt = null;
    api.token = null;
    user = null;
    initError = null;
    await _store.deleteToken();
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }
}
