import 'package:flutter/widgets.dart';
import 'api_client.dart';
import 'auth_state.dart';
import 'i18n.dart';

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.api,
    required this.auth,
    required this.locale,
    required super.child,
  });

  final ApiClient api;
  final AuthState auth;
  final LocaleNotifier locale;

  static AppScope of(BuildContext context, {bool listen = false}) {
    if (listen) {
      return context.dependOnInheritedWidgetOfExactType<AppScope>()!;
    }
    return context.getInheritedWidgetOfExactType<AppScope>()!;
  }

  static ApiClient apiOf(BuildContext context) => of(context).api;
  static AuthState authOf(BuildContext context, {bool listen = true}) => of(context, listen: listen).auth;
  static LocaleNotifier localeOf(BuildContext context, {bool listen = true}) => of(context, listen: listen).locale;

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      api != oldWidget.api || auth != oldWidget.auth || locale != oldWidget.locale;
}
