import 'dart:async';
import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/i18n.dart';
import '../core/utils.dart';

class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key});
  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  List<Map> _rows = [];
  bool _loading = true;
  String? _error, _action;
  String _q = '';
  int _seq = 0;
  Timer? _debounce;

  static const _actions = [
    'LOGIN_OK',
    'LOGIN_FAIL',
    'LOGIN_LOCKED',
    'LOGOUT',
    'BOOKING_CREATE',
    'BOOKING_UPDATE',
    'PAYMENT_ADD',
    'BOOKING_CANCEL',
    'QR_ROTATE',
    'SCAN_OK',
    'SCAN_DUPLICATE',
    'SCAN_INVALID',
    'SCAN_CANCELLED',
    'SCAN_UNPAID_BLOCKED',
    'SETTINGS_UPDATE',
    'USER_CREATE',
    'USER_UPDATE',
    'USER_UNLOCK',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mySeq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await AppScope.apiOf(context).call('logs', {'q': _q, 'action': _action ?? ''}) as List;
      if (mounted && mySeq == _seq) setState(() => _rows = data.map((e) => e as Map).toList());
    } on ApiException catch (e) {
      if (mounted && mySeq == _seq) setState(() => _error = e.message);
    } finally {
      if (mounted && mySeq == _seq) setState(() => _loading = false);
    }
  }

  Color _color(String a) =>
      a.contains('FAIL') || a.contains('INVALID') || a.contains('LOCKED') || a.contains('CANCEL') || a.contains('DUPLICATE') || a.contains('BLOCKED')
          ? Colors.red
          : (a.contains('OK') || a.contains('CREATE') ? Colors.green : Colors.blueGrey);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.t('سجل النشاط', 'Activity Logs')),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: context.t('بحث بالمستخدم / رقم الحجز / التفاصيل', 'Search user / ref / details'),
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: (v) {
                      _q = v.trim();
                      _debounce?.cancel();
                      _debounce = Timer(const Duration(milliseconds: 450), _load);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                DropdownButton<String?>(
                  value: _action,
                  hint: Text(context.t('كل العمليات', 'All Actions')),
                  items: [
                    DropdownMenuItem<String?>(value: null, child: Text(context.t('كل العمليات', 'All Actions'))),
                    ..._actions.map((a) => DropdownMenuItem<String?>(value: a, child: Text(a))),
                  ],
                  onChanged: (v) {
                    setState(() => _action = v);
                    _load();
                  },
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
          Expanded(
            child: ListView.separated(
              itemCount: _rows.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final r = _rows[i];
                final a = '${r['action']}';
                return ListTile(
                  dense: true,
                  leading: Icon(Icons.circle, size: 12, color: _color(a)),
                  title: Text('$a  •  ${r['username']} (${r['role']})'),
                  subtitle: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text('${fmtTs('${r['timestamp']}')}  ${r['target']}  ${r['details']}'),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
