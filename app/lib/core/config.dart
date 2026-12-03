class AppConfig {
  /// Pass at build time via --dart-define=API_URL=... or --dart-define-from-file=env/staging.json
  static const apiUrl = String.fromEnvironment('API_URL');

  /// Supported values: dev | staging | production
  static const appEnv = String.fromEnvironment('APP_ENV', defaultValue: 'production');
  static bool get isDev => appEnv == 'dev';
  static bool get isStaging => appEnv == 'staging';
  static bool get isProduction => !isDev && !isStaging;
  static bool get isNonProd => isDev || isStaging;

  static const hotelNameAr = 'فندق تيباروز النزهة';
  static const hotelNameEn = 'Tiba Rose El Nozha Hotel';
  static const eventNameAr = 'حفلة رأس السنة';
  static const eventNameEn = "New Year's Eve Gala";
  static const defaultMaxCapacity = 600;
}
