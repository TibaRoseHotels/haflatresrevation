import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/config.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../widgets/capacity_card.dart';
import 'admin_settings_screen.dart';
import 'booking_form_screen.dart';
import 'bookings_list_screen.dart';
import 'logs_screen.dart';
import 'reports_screen.dart';
import 'scan_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  CapacitySummary? _cap;
  bool _loadingCap = true;
  String? _capError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCapacity());
  }

  Future<void> _loadCapacity() async {
    if (!mounted) return;
    setState(() {
      _loadingCap = true;
      _capError = null;
    });
    try {
      final data = await AppScope.apiOf(context).call('capacity') as Map;
      if (mounted) setState(() => _cap = CapacitySummary.fromJson(data));
    } on ApiException catch (e) {
      if (mounted) setState(() => _capError = e.message);
    } finally {
      if (mounted) setState(() => _loadingCap = false);
    }
  }

  Future<void> _open(Widget w) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));
    _loadCapacity();
  }

  Future<void> _confirmLogout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(context.t('تسجيل الخروج', 'Sign Out')),
        content: Text(context.t('هل تريد تسجيل الخروج من النظام؟', 'Do you want to sign out?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.t('إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.t('خروج', 'Sign Out'))),
        ],
      ),
    );
    if (ok == true && mounted) {
      await AppScope.authOf(context, listen: false).logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = AppScope.authOf(context);
    final locale = AppScope.localeOf(context);
    final user = auth.user!;
    final isAr = context.isAr;

    final cards = <_Tile>[
      if (user.canBook)
        _Tile(
          Icons.edit_calendar,
          context.t('تسجيل حجز', 'New Booking'),
          context.t('حجز جديد وإرسال الكود', 'Create reservation & QR'),
          () => _open(const BookingFormScreen()),
        ),
      if (user.canBook)
        _Tile(
          Icons.list_alt,
          context.t('الحجوزات', 'Bookings'),
          context.t('بحث وتعديل وإضافة دفعات', 'Search, edit & payments'),
          () => _open(const BookingsListScreen()),
        ),
      if (user.canBook)
        _Tile(
          Icons.bar_chart,
          context.t('التقارير', 'Reports'),
          context.t('الإيرادات والحضور والطباعة', 'Revenue, attendance & print'),
          () => _open(const ReportsScreen()),
        ),
      if (user.canScan)
        _Tile(
          Icons.qr_code_scanner,
          context.t('مسح الكود', 'Gate Scanner'),
          context.t('تسجيل دخول الضيوف', 'Scan guest QR codes'),
          () => _open(const ScanScreen()),
        ),
      if (user.isAdmin)
        _Tile(
          Icons.history,
          context.t('سجل النشاط', 'Activity Logs'),
          context.t('كل العمليات لكل المستخدمين', 'Full audit trail'),
          () => _open(const LogsScreen()),
        ),
      if (user.isAdmin)
        _Tile(
          Icons.admin_panel_settings,
          context.t('الإعدادات والمستخدمون', 'Settings & Users'),
          context.t('سياسة البوابة وإدارة الحسابات', 'Gate policy & staff'),
          () => _open(const AdminSettingsScreen()),
        ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(isAr ? AppConfig.eventNameAr : AppConfig.eventNameEn)),
            if (AppConfig.isNonProd) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.orange),
                ),
                child: Text(
                  AppConfig.appEnv.toUpperCase(),
                  style: TextStyle(color: Colors.orange.shade900, fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ],
        ),
        actions: [
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '${user.fullName} (${user.roleLabel(isAr)})',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ),
          IconButton(
            tooltip: isAr ? 'English' : 'العربية',
            icon: const Icon(Icons.language),
            onPressed: locale.toggle,
          ),
          IconButton(
            tooltip: context.t('تسجيل الخروج', 'Sign Out'),
            icon: const Icon(Icons.logout),
            onPressed: _confirmLogout,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadCapacity,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780),
                child: Column(
                  children: [
                    CapacityCard(
                      capacity: _cap,
                      loading: _loadingCap,
                      error: _capError,
                      onRefresh: _loadCapacity,
                    ),
                    const SizedBox(height: 20),
                    if (cards.isEmpty)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            context.t(
                              'لا توجد صلاحيات مفعّلة لهذا الحساب.',
                              'No modules enabled for this account.',
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    else
                      Wrap(
                        spacing: 16,
                        runSpacing: 16,
                        alignment: WrapAlignment.center,
                        children: cards,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.icon, this.title, this.subtitle, this.onTap);
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 220, minHeight: 164),
      child: Card(
        elevation: 2,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 42, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 10),
                Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
                const SizedBox(height: 4),
                Text(subtitle, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
