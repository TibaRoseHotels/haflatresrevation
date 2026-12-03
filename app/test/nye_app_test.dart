import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nye_booking/core/api_client.dart';
import 'package:nye_booking/core/app_scope.dart';
import 'package:nye_booking/core/auth_state.dart';
import 'package:nye_booking/core/i18n.dart';
import 'package:nye_booking/core/models.dart';
import 'package:nye_booking/core/utils.dart';
import 'package:nye_booking/screens/booking_form_screen.dart';
import 'package:nye_booking/screens/home_screen.dart';
import 'package:nye_booking/screens/login_screen.dart';
import 'package:nye_booking/screens/scan_screen.dart';
import 'package:nye_booking/widgets/capacity_card.dart';
import 'package:nye_booking/widgets/qr_ticket_card.dart';

class _MemTokenStore implements TokenStore {
  String? value;
  @override
  Future<String?> readToken() async => value;
  @override
  Future<void> writeToken(String token) async => value = token;
  @override
  Future<void> deleteToken() async => value = null;
}

Widget _wrap(Widget child, {ApiClient? api, AuthState? auth, LocaleNotifier? locale}) {
  final a = api ?? ApiClient(baseUrl: 'https://example.test/exec');
  final l = locale ?? LocaleNotifier();
  final au = auth ?? AuthState(a, store: _MemTokenStore());
  return AppScope(
    api: a,
    auth: au,
    locale: l,
    child: MaterialApp(
      locale: l.locale,
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: child,
    ),
  );
}

void main() {
  group('AuthState & ApiClient (BUG-05, BUG-21)', () {
    test('init preserves token on transient network error and recovers on retryInit', () async {
      var failNetwork = true;
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map;
        if (body['action'] == 'me') {
          if (failNetwork) throw http.ClientException('offline');
          return http.Response(
            jsonEncode({'ok': true, 'data': {'username': 'gate1', 'fullName': 'Gate Staff', 'role': 'gate'}}),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
      });

      final store = _MemTokenStore()..value = 'valid-saved-token';
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');
      final auth = AuthState(api, store: store);

      await auth.init();
      expect(auth.ready, true);
      expect(auth.user, isNull);
      expect(auth.initError, isNotNull);
      expect(store.value, 'valid-saved-token'); // NOT deleted!

      failNetwork = false;
      await auth.retryInit();
      expect(auth.user?.username, 'gate1');
      expect(auth.initError, isNull);
    });

    test('init clears token when server returns UNAUTHORIZED', () async {
      final mockHttp = MockClient((_) async => http.Response(
            jsonEncode({'ok': false, 'code': 'UNAUTHORIZED', 'message': 'Expired'}),
            200,
          ));
      final store = _MemTokenStore()..value = 'expired-token';
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');
      final auth = AuthState(api, store: store);

      await auth.init();
      expect(auth.user, isNull);
      expect(auth.initError, isNull);
      expect(store.value, isNull);
    });

    test('ApiClient distinguishes TIMEOUT, NETWORK, SERVER_ERROR, and BAD_RESPONSE', () async {
      final timeoutClient = MockClient((_) async => throw TimeoutException('slow'));
      final apiTimeout = ApiClient(client: timeoutClient, baseUrl: 'https://example.test/exec');
      expect(
        () => apiTimeout.call('login'),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'TIMEOUT')),
      );

      final netClient = MockClient((_) async => throw http.ClientException('offline'));
      final apiNet = ApiClient(client: netClient, baseUrl: 'https://example.test/exec');
      expect(
        () => apiNet.call('login'),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'NETWORK')),
      );

      final srvClient = MockClient((_) async => http.Response('Internal Error', 500));
      final apiSrv = ApiClient(client: srvClient, baseUrl: 'https://example.test/exec');
      expect(
        () => apiSrv.call('login'),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'SERVER_ERROR')),
      );

      final htmlClient = MockClient((_) async => http.Response('<html>Error</html>', 200));
      final apiHtml = ApiClient(client: htmlClient, baseUrl: 'https://example.test/exec');
      expect(
        () => apiHtml.call('prices'),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'BAD_RESPONSE')),
      );
    });

    test('AuthState.refreshIfNeeded renews near-expiry token without logging user out', () async {
      final soonExp = DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch;
      final nearExpiryToken = '${base64Url.encode(utf8.encode(jsonEncode({'u': 'gate1', 'exp': soonExp}))).replaceAll('=', '')}.sig1';
      final freshExp = DateTime.now().add(const Duration(hours: 8)).millisecondsSinceEpoch;
      final freshToken = '${base64Url.encode(utf8.encode(jsonEncode({'u': 'gate1', 'exp': freshExp}))).replaceAll('=', '')}.sig2';

      var refreshed = false;
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map;
        if (body['action'] == 'me') {
          return http.Response(
            jsonEncode({'ok': true, 'data': {'username': 'gate1', 'fullName': 'Gate 1', 'role': 'gate'}}),
            200,
          );
        }
        if (body['action'] == 'refreshToken') {
          refreshed = true;
          return http.Response(
            jsonEncode({
              'ok': true,
              'data': {
                'token': freshToken,
                'expiresAt': freshExp,
                'user': {'username': 'gate1', 'fullName': 'Gate 1', 'role': 'gate'},
              }
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
      });

      final store = _MemTokenStore()..value = nearExpiryToken;
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');
      final auth = AuthState(api, store: store);

      await auth.init();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(refreshed, true);
      expect(store.value, freshToken);
      expect(auth.user?.username, 'gate1');
      auth.dispose();
    });
  });

  group('Models & Utils', () {
    test('Booking.fromJson handles null values safely', () {
      final b = Booking.fromJson({
        'bookingId': 'B-0001',
        'name': 'Ali',
        'phone': '01012345678',
        'ticketType': 'vip',
        'ticketTypeLabel': 'VIP',
        'qty': 2,
        'ticketFrom': 1,
        'ticketTo': 2,
        'unitPrice': 1000,
        'total': 2000,
        'paid': 500,
        'remaining': 1500,
        'status': 'active',
        'tableNo': null,
        'notes': null,
      });
      expect(b.tableNo, '');
      expect(b.notes, '');
      expect(b.isCancelled, false);
    });

    test('csvCell escapes formula prefixes and waNumber formats Egyptian phones', () {
      expect(csvCell('=1+1'), '"\'=1+1"');
      expect(csvCell('+cmd'), '"\'+cmd"');
      expect(waNumber('01068487205'), '201068487205');
    });
  });

  group('UI Widgets & Screens', () {
    testWidgets('CapacityCard renders 600 max capacity and type breakdown', (tester) async {
      final cap = CapacitySummary.fromJson({
        'maxCapacity': 600,
        'totalBooked': 500,
        'remainingCapacity': 100,
        'occupancyPercent': 83.33,
        'byType': [
          {'code': 'normal', 'label': 'عادي', 'booked': 300, 'bookings': 10},
          {'code': 'vip', 'label': 'VIP', 'booked': 150, 'bookings': 5},
          {'code': 'kids', 'label': 'أطفال', 'booked': 50, 'bookings': 4},
        ],
      });
      await tester.pumpWidget(_wrap(Scaffold(body: CapacityCard(capacity: cap))));
      expect(find.text('600'), findsOneWidget);
      expect(find.text('500'), findsOneWidget);
      expect(find.text('100'), findsOneWidget);
      expect(find.text('عادي: 300'), findsOneWidget);
      expect(find.text('VIP: 150'), findsOneWidget);
      expect(find.text('أطفال: 50'), findsOneWidget);
    });

    testWidgets('QrTicketCard shows guest info & bookingId without printing raw qrToken', (tester) async {
      const secretToken = 'a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2';
      final b = Booking.fromJson({
        'bookingId': 'B-0099',
        'name': 'Mona Hassan',
        'ticketType': 'vip',
        'ticketTypeLabel': 'VIP',
        'qty': 4,
        'ticketFrom': 10,
        'ticketTo': 13,
        'tableNo': 'T-12',
        'status': 'active',
        'qrToken': secretToken,
      });
      await tester.pumpWidget(_wrap(Scaffold(body: QrTicketCard(booking: b))));
      expect(find.text('Mona Hassan'), findsOneWidget);
      expect(find.text('حجز: B-0099'), findsOneWidget);
      expect(find.text('طاولة: T-12'), findsOneWidget);
      expect(find.text(secretToken), findsNothing);
    });

    testWidgets('LoginScreen validates empty inputs', (tester) async {
      await tester.pumpWidget(_wrap(const LoginScreen()));
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      expect(find.text('مطلوب'), findsNWidgets(2));
    });

    testWidgets('BookingFormScreen displays available seats and rejects exceeding remaining capacity', (tester) async {
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map;
        if (body['action'] == 'prices') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'ok': true, 'data': [{'code': 'normal', 'label': 'عادي', 'price': 500}]})),
            200,
          );
        }
        if (body['action'] == 'capacity') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'ok': true, 'data': {'maxCapacity': 600, 'totalBooked': 590, 'remainingCapacity': 10, 'occupancyPercent': 98.33, 'byType': []}})),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
      });
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');
      await tester.pumpWidget(_wrap(const BookingFormScreen(), api: api));
      await tester.pumpAndSettle();

      expect(find.text('المقاعد المتاحة حالياً: 10 من 600'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextFormField, 'الاسم'), 'Test Guest');
      await tester.enterText(find.widgetWithText(TextFormField, 'رقم التليفون'), '01012345678');
      await tester.enterText(find.widgetWithText(TextFormField, 'العدد'), '11');
      await tester.enterText(find.widgetWithText(TextFormField, 'رقم التذاكر من'), '1');
      await tester.pump();

      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pump();

      expect(find.text('السعة المتاحة 10 فقط'), findsOneWidget);
    });

    testWidgets('BookingFormScreen rejects zero-price ticket configuration', (tester) async {
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map;
        if (body['action'] == 'prices') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'ok': true, 'data': [{'code': 'normal', 'label': 'عادي', 'price': 0}]})),
            200,
          );
        }
        if (body['action'] == 'capacity') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'ok': true, 'data': {'maxCapacity': 600, 'totalBooked': 0, 'remainingCapacity': 600, 'occupancyPercent': 0.0, 'byType': []}})),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
      });
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');
      await tester.pumpWidget(_wrap(const BookingFormScreen(), api: api));
      await tester.pumpAndSettle();

      await tester.enterText(find.widgetWithText(TextFormField, 'الاسم'), 'Zero Guest');
      await tester.enterText(find.widgetWithText(TextFormField, 'رقم التليفون'), '01012345678');
      await tester.enterText(find.widgetWithText(TextFormField, 'العدد'), '2');
      await tester.enterText(find.widgetWithText(TextFormField, 'رقم التذاكر من'), '1');
      await tester.pump();

      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pump();

      expect(find.text('سعر هذا النوع غير مضبوط (0)'), findsOneWidget);
    });

    testWidgets('HomeScreen shows Gate Scanner for gate role and preserves strict RBAC', (tester) async {
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map;
        if (body['action'] == 'capacity') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'ok': true, 'data': {'maxCapacity': 600, 'totalBooked': 120, 'remainingCapacity': 480, 'occupancyPercent': 20.0, 'byType': []}})),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
      });
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');

      // Gate user sees ONLY Gate Scanner tile (not restricted by kIsWeb)
      final gateAuth = AuthState(api, store: _MemTokenStore())..user = UserInfo('gate1', 'بوابة 1', 'gate');
      await tester.pumpWidget(_wrap(const HomeScreen(), api: api, auth: gateAuth));
      await tester.pumpAndSettle();

      expect(find.text('مسح الكود'), findsOneWidget);
      expect(find.text('تسجيل حجز'), findsNothing);
      expect(find.text('الحجوزات'), findsNothing);
      expect(find.text('التقارير'), findsNothing);
      expect(find.text('سجل النشاط'), findsNothing);
      expect(find.text('الإعدادات والمستخدمون'), findsNothing);

      // Reservations user does NOT see Gate Scanner, Logs, or Admin Settings
      final resAuth = AuthState(api, store: _MemTokenStore())..user = UserInfo('res1', 'حجوزات', 'reservations');
      await tester.pumpWidget(_wrap(const HomeScreen(), api: api, auth: resAuth));
      await tester.pumpAndSettle();

      expect(find.text('تسجيل حجز'), findsOneWidget);
      expect(find.text('الحجوزات'), findsOneWidget);
      expect(find.text('التقارير'), findsOneWidget);
      expect(find.text('مسح الكود'), findsNothing);
      expect(find.text('سجل النشاط'), findsNothing);
      expect(find.text('الإعدادات والمستخدمون'), findsNothing);
    });

    testWidgets('ScanScreen manual verification handles ENTERED (unpaid warning) and UNPAID_BLOCKED', (tester) async {
      var mode = 'warn';
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map;
        if (body['action'] == 'manualVerify') {
          final params = body['params'] as Map;
          if (params['confirm'] == true) {
            if (mode == 'blocked') {
              return http.Response.bytes(
                utf8.encode(jsonEncode({
                  'ok': true,
                  'data': {
                    'status': 'UNPAID_BLOCKED',
                    'booking': {
                      'bookingId': 'B-0010', 'name': 'Khaled', 'qty': 2,
                      'ticketType': 'vip', 'ticketTypeLabel': 'VIP',
                      'ticketFrom': 1, 'ticketTo': 2, 'tableNo': 'T5',
                      'remaining': 500, 'status': 'active',
                    },
                  }
                })),
                200,
              );
            }
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'ok': true,
                'data': {
                  'status': 'ENTERED',
                  'unpaidWarning': true,
                  'booking': {
                    'bookingId': 'B-0010', 'name': 'Khaled', 'qty': 2,
                    'ticketType': 'vip', 'ticketTypeLabel': 'VIP',
                    'ticketFrom': 1, 'ticketTo': 2, 'tableNo': 'T5',
                    'remaining': 500, 'status': 'active',
                  },
                }
              })),
              200,
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'ok': true,
              'data': {
                'matches': [
                  {
                    'bookingId': 'B-0010', 'name': 'Khaled', 'qty': 2,
                    'ticketType': 'vip', 'ticketTypeLabel': 'VIP',
                    'ticketFrom': 1, 'ticketTo': 2, 'tableNo': 'T5',
                    'remaining': 500, 'status': 'active',
                  }
                ],
              }
            })),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
      });
      final api = ApiClient(client: mockHttp, baseUrl: 'https://example.test/exec');

      await tester.pumpWidget(_wrap(const ScanScreen(), api: api));
      await tester.pump();

      // Open Manual Verification sheet
      await tester.tap(find.text('تحقق يدوي (بدون كاميرا)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.enterText(find.byType(TextField), 'B-0010');
      await tester.tap(find.text('بحث'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Khaled (B-0010)'), findsOneWidget);

      // 1) Check in with unpaid warning
      await tester.tap(find.text('دخول'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('تم الدخول ✔'), findsOneWidget);
      expect(find.textContaining('تنبيه: يوجد مبلغ متبقي'), findsOneWidget);
      await tester.tap(find.text('مسح التالي'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // 2) Check in when UNPAID_BLOCKED
      mode = 'blocked';
      await tester.tap(find.text('تحقق يدوي (بدون كاميرا)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(find.byType(TextField), 'B-0010');
      await tester.tap(find.text('بحث'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('دخول'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('ممنوع الدخول — غير مسدد'), findsOneWidget);
    });
  });
}
