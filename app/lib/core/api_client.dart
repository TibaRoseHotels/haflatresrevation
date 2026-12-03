import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'config.dart';

class ApiException implements Exception {
  final String code, message;
  final Map<String, dynamic>? details;
  ApiException(this.code, this.message, [this.details]);
  @override
  String toString() => message;
}

/// Talks to the Apps Script web app.
/// - Content-Type is text/plain on purpose: "simple" CORS request (Apps Script cannot answer OPTIONS).
/// - Session token travels in the JSON POST body, never in URLs.
class ApiClient {
  ApiClient({http.Client? client, String? baseUrl})
      : _client = client ?? http.Client(),
        _baseUrl = baseUrl ?? AppConfig.apiUrl;

  final http.Client _client;
  final String _baseUrl;
  String? token;
  String lang = 'ar';
  void Function()? onUnauthorized;

  Future<dynamic> call(String action, [Map<String, dynamic>? params]) async {
    if (_baseUrl.isEmpty) {
      throw ApiException(
        'CONFIG',
        lang == 'en' ? 'API_URL was not configured at build time' : 'لم يتم ضبط API_URL عند بناء التطبيق',
      );
    }
    try {
      final req = http.Request('POST', Uri.parse(_baseUrl))
        ..headers['Content-Type'] = 'text/plain;charset=utf-8'
        ..body = jsonEncode({'action': action, 'token': token, 'lang': lang, 'params': params ?? {}});
      if (!kIsWeb) req.followRedirects = false;

      var res = await http.Response.fromStream(
        await _client.send(req).timeout(const Duration(seconds: 25)),
      );
      if (!kIsWeb && {301, 302, 303, 307, 308}.contains(res.statusCode)) {
        final loc = res.headers['location'];
        if (loc == null) {
          throw ApiException('NETWORK', lang == 'en' ? 'Unexpected redirect from server' : 'رد غير متوقع من الخادم');
        }
        res = await _client.get(Uri.parse(loc)).timeout(const Duration(seconds: 25));
      }
      if (res.statusCode >= 500) {
        throw ApiException('SERVER_ERROR', lang == 'en' ? 'Server error (${res.statusCode})' : 'خطأ في الخادم (${res.statusCode})');
      }
      final rawBody = utf8.decode(res.bodyBytes);
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) {
        throw ApiException('BAD_RESPONSE', lang == 'en' ? 'Invalid server response' : 'استجابة غير صالحة من الخادم');
      }
      if (decoded['ok'] == true) return decoded['data'];
      final code = '${decoded['code'] ?? 'ERROR'}';
      if (code == 'UNAUTHORIZED') onUnauthorized?.call();
      final details = decoded['details'] is Map ? Map<String, dynamic>.from(decoded['details'] as Map) : null;
      throw ApiException(code, '${decoded['message'] ?? 'خطأ'}', details);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException('NETWORK', lang == 'en' ? 'Connection timed out, please retry' : 'انتهت مهلة الاتصال، حاول مرة أخرى');
    } on FormatException {
      throw ApiException('BAD_RESPONSE', lang == 'en' ? 'Unexpected non-JSON response from server' : 'رد غير متوقع من الخادم (تحقق من نشر الباك)');
    } catch (_) {
      throw ApiException('NETWORK', lang == 'en' ? 'Unable to reach server, check internet' : 'تعذر الاتصال بالخادم، تأكد من الإنترنت');
    }
  }
}
