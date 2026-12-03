import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:google_fonts/google_fonts.dart';
import 'core/api_client.dart';
import 'core/app_scope.dart';
import 'core/auth_state.dart';
import 'core/i18n.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final api = ApiClient();
  final locale = LocaleNotifier();
  final auth = AuthState(api);
  locale.addListener(() {
    api.lang = locale.locale.languageCode;
  });
  locale.init().then((_) => auth.init());
  runApp(NyeApp(api: api, auth: auth, locale: locale));
}

class NyeApp extends StatelessWidget {
  const NyeApp({
    super.key,
    required this.api,
    required this.auth,
    required this.locale,
  });

  final ApiClient api;
  final AuthState auth;
  final LocaleNotifier locale;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([auth, locale]),
      builder: (context, _) {
        final base = ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF8A6D1D),
            brightness: Brightness.light,
          ),
          useMaterial3: true,
        );
        final isAr = locale.isAr;
        TextTheme textTheme;
        try {
          textTheme = GoogleFonts.cairoTextTheme(base.textTheme);
        } catch (_) {
          textTheme = base.textTheme;
        }
        return AppScope(
          api: api,
          auth: auth,
          locale: locale,
          child: MaterialApp(
            title: isAr ? 'حجز حفلة رأس السنة' : 'NYE Gala Booking',
            debugShowCheckedModeBanner: false,
            locale: locale.locale,
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: base.copyWith(
              textTheme: textTheme,
              inputDecorationTheme: const InputDecorationTheme(
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            home: const _Gate(),
          ),
        );
      },
    );
  }
}

class _Gate extends StatelessWidget {
  const _Gate();

  @override
  Widget build(BuildContext context) {
    final auth = AppScope.authOf(context);
    if (!auth.ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (auth.user != null) {
      return const HomeScreen();
    }
    if (auth.initError != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.wifi_off, size: 48, color: Colors.orange),
                      const SizedBox(height: 12),
                      Text(
                        context.t('تعذر التحقق من الجلسة المحفوظة', 'Could not verify saved session'),
                        style: Theme.of(context).textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(auth.initError!, textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          FilledButton.icon(
                            onPressed: auth.retryInit,
                            icon: const Icon(Icons.refresh),
                            label: Text(context.t('إعادة المحاولة', 'Retry')),
                          ),
                          const SizedBox(width: 12),
                          TextButton(
                            onPressed: auth.logout,
                            child: Text(context.t('تسجيل الدخول بحساب آخر', 'Sign in again')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return const LoginScreen();
  }
}
