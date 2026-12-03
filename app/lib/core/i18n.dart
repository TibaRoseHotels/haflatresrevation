import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LocaleNotifier extends ChangeNotifier {
  Locale _locale = const Locale('ar');
  Locale get locale => _locale;
  bool get isAr => _locale.languageCode == 'ar';

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final code = prefs.getString('app_lang');
      if (code == 'en' || code == 'ar') {
        _locale = Locale(code!);
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> toggle() async {
    _locale = isAr ? const Locale('en') : const Locale('ar');
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('app_lang', _locale.languageCode);
    } catch (_) {}
  }
}

extension L10nContext on BuildContext {
  bool get isAr => Localizations.localeOf(this).languageCode == 'ar';
  String t(String ar, String en) => isAr ? ar : en;
}
