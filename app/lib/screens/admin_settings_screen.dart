import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/i18n.dart';

class AdminSettingsScreen extends StatefulWidget {
  const AdminSettingsScreen({super.key});
  @override
  State<AdminSettingsScreen> createState() => _AdminSettingsScreenState();
}

class _AdminSettingsScreenState extends State<AdminSettingsScreen> {
  final _capCtrl = TextEditingController();
  bool _allowUnpaidEntry = true;
  bool _resSeeAll = false;
  List<Map> _users = [];
  bool _loading = true, _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _capCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = AppScope.apiOf(context);
    try {
      final res = await Future.wait([api.call('getSettings'), api.call('listUsers')]);
      if (!mounted) return;
      final settings = res[0] as Map;
      final users = (res[1] as List).map((e) => e as Map).toList();
      setState(() {
        _capCtrl.text = '${settings['MAX_CAPACITY'] ?? 600}';
        _allowUnpaidEntry = settings['ALLOW_UNPAID_ENTRY'] == true;
        _resSeeAll = settings['RESERVATIONS_SEE_ALL'] == true;
        _users = users;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _saveSettings() async {
    final cap = int.tryParse(_capCtrl.text.trim());
    if (cap == null || cap < 1) {
      _toast(context.t('السعة غير صحيحة', 'Invalid capacity'));
      return;
    }
    setState(() => _saving = true);
    try {
      await AppScope.apiOf(context).call('updateSettings', {
        'MAX_CAPACITY': cap,
        'ALLOW_UNPAID_ENTRY': _allowUnpaidEntry,
        'RESERVATIONS_SEE_ALL': _resSeeAll,
      });
      if (mounted) _toast(context.t('تم حفظ الإعدادات', 'Settings saved'));
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editUser([Map? existing]) async {
    final formKey = GlobalKey<FormState>();
    final uCtrl = TextEditingController(text: existing?['username']?.toString() ?? '');
    final nCtrl = TextEditingController(text: existing?['fullName']?.toString() ?? '');
    final pCtrl = TextEditingController();
    String role = existing?['role']?.toString() ?? 'reservations';
    bool active = existing == null ? true : existing['active'] == true;
    final isEdit = existing != null;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? ctx.t('تعديل مستخدم', 'Edit User') : ctx.t('إضافة مستخدم', 'Add User')),
          content: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: uCtrl,
                    enabled: !isEdit,
                    decoration: InputDecoration(labelText: ctx.t('اسم المستخدم', 'Username')),
                    validator: (v) => (v == null || v.trim().length < 3) ? ctx.t('3 أحرف على الأقل', 'Min 3 chars') : null,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: nCtrl,
                    decoration: InputDecoration(labelText: ctx.t('الاسم الكامل', 'Full Name')),
                    validator: (v) => (v == null || v.trim().isEmpty) ? ctx.t('مطلوب', 'Required') : null,
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: role,
                    decoration: InputDecoration(labelText: ctx.t('الصلاحية', 'Role')),
                    items: [
                      DropdownMenuItem(value: 'admin', child: Text(ctx.t('مدير (admin)', 'Admin'))),
                      DropdownMenuItem(value: 'reservations', child: Text(ctx.t('حجوزات (reservations)', 'Reservations'))),
                      DropdownMenuItem(value: 'gate', child: Text(ctx.t('بوابة (gate)', 'Gate'))),
                    ],
                    onChanged: (v) => setS(() => role = v ?? 'reservations'),
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: pCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: isEdit
                          ? ctx.t('كلمة مرور جديدة (اختياري)', 'New Password (optional)')
                          : ctx.t('كلمة المرور (8 أحرف+)', 'Password (8+ chars)'),
                    ),
                    validator: (v) {
                      final s = v ?? '';
                      if (!isEdit && s.length < 8) return ctx.t('8 أحرف على الأقل', 'Min 8 chars');
                      if (isEdit && s.isNotEmpty && s.length < 8) return ctx.t('8 أحرف على الأقل', 'Min 8 chars');
                      return null;
                    },
                  ),
                  if (isEdit)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(ctx.t('الحساب فعّال', 'Active')),
                      value: active,
                      onChanged: (v) => setS(() => active = v),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.t('إلغاء', 'Cancel'))),
            FilledButton(
              onPressed: () {
                if (formKey.currentState!.validate()) Navigator.pop(ctx, true);
              },
              child: Text(ctx.t('حفظ', 'Save')),
            ),
          ],
        ),
      ),
    );

    final username = uCtrl.text.trim();
    final fullName = nCtrl.text.trim();
    final pwd = pCtrl.text;
    uCtrl.dispose();
    nCtrl.dispose();
    pCtrl.dispose();

    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      final list = await AppScope.apiOf(context).call('saveUser', {
        'username': username,
        'fullName': fullName,
        'role': role,
        'active': active,
        if (pwd.isNotEmpty) 'password': pwd,
      }) as List;
      if (mounted) {
        setState(() => _users = list.map((e) => e as Map).toList());
        _toast(context.t('تم حفظ بيانات المستخدم', 'User saved'));
      }
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _unlock(String username) async {
    try {
      await AppScope.apiOf(context).call('unlockUser', {'username': username});
      if (mounted) _toast(context.t('تم فك الحظر عن $username', 'Unlocked $username'));
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.t('الإعدادات والمستخدمون', 'Settings & Users')),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(context.t('إعدادات الحدث والبوابة', 'Event & Gate Settings'),
                                    style: Theme.of(context).textTheme.titleMedium),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _capCtrl,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                                  decoration: InputDecoration(
                                    labelText: context.t('الحد الأقصى للسعة الإجمالية', 'Max Total Capacity'),
                                    prefixIcon: const Icon(Icons.event_seat),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(context.t('السماح بالدخول مع وجود متبقي (مع تحذير)', 'Allow Gate Entry with Unpaid Balance (Warning)')),
                                  subtitle: Text(context.t(
                                    'عند الإيقاف، تمنع البوابة دخول أي حجز عليه مبلغ متبقي',
                                    'When disabled, gate scanner blocks entry if remaining > 0',
                                  )),
                                  value: _allowUnpaidEntry,
                                  onChanged: (v) => setState(() => _allowUnpaidEntry = v),
                                ),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(context.t('رؤية موظفي الحجوزات لجميع الحجوزات', 'Reservations Staff See All Bookings')),
                                  subtitle: Text(context.t(
                                    'عند التفعيل، يرى موظف الحجوزات حجوزات زملائه لتسجيل الدفعات',
                                    'Allows reservations staff to view & collect payments across shifts',
                                  )),
                                  value: _resSeeAll,
                                  onChanged: (v) => setState(() => _resSeeAll = v),
                                ),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                  onPressed: _saving ? null : _saveSettings,
                                  icon: const Icon(Icons.save),
                                  label: Text(context.t('حفظ الإعدادات', 'Save Settings')),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(context.t('حسابات الموظفين', 'Staff Accounts'),
                                        style: Theme.of(context).textTheme.titleMedium),
                                    FilledButton.tonalIcon(
                                      onPressed: _saving ? null : () => _editUser(),
                                      icon: const Icon(Icons.person_add),
                                      label: Text(context.t('إضافة', 'Add')),
                                    ),
                                  ],
                                ),
                                const Divider(),
                                for (final u in _users)
                                  ListTile(
                                    leading: Icon(
                                      u['active'] == true ? Icons.verified_user : Icons.block,
                                      color: u['active'] == true ? Colors.green : Colors.red,
                                    ),
                                    title: Text('${u['fullName']} (${u['username']})'),
                                    subtitle: Text('${u['role']} • ${u['active'] == true ? context.t('فعّال', 'Active') : context.t('موقوف', 'Disabled')}'),
                                    trailing: Wrap(
                                      spacing: 4,
                                      children: [
                                        IconButton(
                                          tooltip: context.t('فك القفل', 'Unlock'),
                                          icon: const Icon(Icons.lock_open),
                                          onPressed: () => _unlock('${u['username']}'),
                                        ),
                                        IconButton(
                                          tooltip: context.t('تعديل', 'Edit'),
                                          icon: const Icon(Icons.edit),
                                          onPressed: () => _editUser(u),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
