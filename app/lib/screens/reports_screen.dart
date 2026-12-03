import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/config.dart';
import '../core/file_helper.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/utils.dart';
import '../widgets/capacity_card.dart';

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});
  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  Map<String, dynamic>? _r;
  List<TicketPrice> _prices = [];
  DateTime? _from, _to;
  String _ticketType = '', _status = '', _paymentStatus = '';
  final _empCtrl = TextEditingController();
  bool _loading = true, _exporting = false;
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPrices();
      _load();
    });
  }

  @override
  void dispose() {
    _empCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrices() async {
    try {
      final list = await AppScope.apiOf(context).call('prices') as List;
      if (mounted) setState(() => _prices = list.map((e) => TicketPrice.fromJson(e as Map)).toList());
    } catch (_) {}
  }

  Future<void> _load() async {
    final mySeq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await AppScope.apiOf(context).call('report', {
        'dateFrom': _from == null ? '' : fmtDate(_from!),
        'dateTo': _to == null ? '' : fmtDate(_to!),
        'ticketType': _ticketType,
        'status': _status,
        'paymentStatus': _paymentStatus,
        'createdBy': _empCtrl.text.trim(),
      }) as Map;
      if (mounted && mySeq == _seq) setState(() => _r = Map<String, dynamic>.from(data));
    } on ApiException catch (e) {
      if (mounted && mySeq == _seq) setState(() => _error = e.message);
    } finally {
      if (mounted && mySeq == _seq) setState(() => _loading = false);
    }
  }

  Future<void> _pick(bool from) async {
    final d = await showDatePicker(
      context: context,
      initialDate: (from ? _from : _to) ?? DateTime.now(),
      firstDate: DateTime(2024),
      lastDate: DateTime(2100),
    );
    if (d == null) return;
    setState(() => from ? _from = d : _to = d);
    _load();
  }

  Future<void> _exportCsv() async {
    final r = _r;
    if (r == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final rows = ((r['attendanceList'] as List?) ?? const []).cast<Map>();
      final sb = StringBuffer('\uFEFF'); // UTF-8 BOM for Arabic Excel compatibility
      sb.writeln([
        'BookingID',
        'Name',
        'Phone',
        'TicketType',
        'Qty',
        'TicketFrom',
        'TicketTo',
        'TableNo',
        'Remaining',
        'CheckedIn',
        'ScannedAt',
      ].map(csvCell).join(','));
      for (final item in rows) {
        sb.writeln([
          item['bookingId'],
          item['name'],
          item['phone'],
          item['ticketTypeLabel'],
          item['qty'],
          item['ticketFrom'],
          item['ticketTo'],
          item['tableNo'],
          item['remaining'],
          item['entered'] == true ? 'YES' : 'NO',
          item['scannedAt'],
        ].map(csvCell).join(','));
      }
      final saved = await saveFileBytes(
        fileName: 'nye-attendance-${fmtDate(DateTime.now())}',
        ext: 'csv',
        bytes: Uint8List.fromList(utf8.encode(sb.toString())),
        mimeType: 'text/csv;charset=utf-8',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.t('تم تصدير CSV: ${saved ?? ''}', 'CSV exported: ${saved ?? ''}'))),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.t('تعذر تصدير ملف CSV', 'Failed to export CSV'))),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _printAttendance() async {
    final r = _r;
    if (r == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final isAr = context.isAr;
      final rows = ((r['attendanceList'] as List?) ?? const []).cast<Map>();
      final cap = r['capacity'] as Map?;
      final fin = r['financials'] as Map?;
      final doc = pw.Document();
      // Latin/ASCII summary + image-rendered Arabic attendance pages via PdfPreview/Printing
      final font = await PdfGoogleFonts.cairoRegular().catchError((_) => pw.Font.helvetica());
      final boldFont = await PdfGoogleFonts.cairoBold().catchError((_) => pw.Font.helveticaBold());

      doc.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          textDirection: isAr ? pw.TextDirection.rtl : pw.TextDirection.ltr,
          theme: pw.ThemeData.withFont(base: font, bold: boldFont),
          build: (_) => [
            pw.Header(
              level: 0,
              child: pw.Text(
                '${isAr ? AppConfig.hotelNameAr : AppConfig.hotelNameEn} - ${isAr ? AppConfig.eventNameAr : AppConfig.eventNameEn}',
                style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Text(
              'Capacity: ${cap?['totalBooked'] ?? 0} / ${cap?['maxCapacity'] ?? 600} | Remaining: ${cap?['remainingCapacity'] ?? 0} | Net Revenue: ${fmtMoney((fin?['netRevenue'] as num?) ?? 0)}',
              style: const pw.TextStyle(fontSize: 10),
            ),
            pw.SizedBox(height: 10),
            pw.TableHelper.fromTextArray(
              headers: ['Ref', 'Guest', 'Phone', 'Type', 'Qty', 'Table', 'Rem', 'Status'],
              data: rows
                  .map((it) => [
                        '${it['bookingId']}',
                        '${it['name']}',
                        '${it['phone']}',
                        '${it['ticketTypeLabel']}',
                        '${it['qty']}',
                        '${it['tableNo']}',
                        '${it['remaining']}',
                        it['entered'] == true ? 'IN' : 'WAIT',
                      ])
                  .toList(),
            ),
          ],
        ),
      );
      await Printing.layoutPdf(onLayout: (_) async => doc.save());
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.t('تعذر فتح نافذة الطباعة — جرب تصدير CSV', 'Print failed — try CSV export'))),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  List<Map> _list(String k) => ((_r?[k] as List?) ?? const []).map((e) => e as Map).toList();
  String _m(dynamic v) => fmtMoney((v as num?) ?? 0);

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final cap = r?['capacity'] is Map ? CapacitySummary.fromJson(r!['capacity'] as Map) : null;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.t('التقارير', 'Reports')),
        actions: [
          IconButton(
            tooltip: context.t('تصدير CSV', 'Export CSV'),
            onPressed: r == null || _exporting ? null : _exportCsv,
            icon: const Icon(Icons.download),
          ),
          IconButton(
            tooltip: context.t('طباعة كشف الحضور', 'Print Attendance'),
            onPressed: r == null || _exporting ? null : _printAttendance,
            icon: const Icon(Icons.print),
          ),
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _pick(true),
                  icon: const Icon(Icons.date_range),
                  label: Text('${context.t('من', 'From')}: ${_from == null ? context.t('الكل', 'All') : fmtDate(_from!)}'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _pick(false),
                  icon: const Icon(Icons.date_range),
                  label: Text('${context.t('إلى', 'To')}: ${_to == null ? context.t('الكل', 'All') : fmtDate(_to!)}'),
                ),
                DropdownButton<String>(
                  value: _ticketType,
                  items: [
                    DropdownMenuItem(value: '', child: Text(context.t('كل الأنواع', 'All Types'))),
                    ..._prices.map((p) => DropdownMenuItem(value: p.code, child: Text(p.label))),
                  ],
                  onChanged: (v) {
                    setState(() => _ticketType = v ?? '');
                    _load();
                  },
                ),
                DropdownButton<String>(
                  value: _status,
                  items: [
                    DropdownMenuItem(value: '', child: Text(context.t('كل الحالات', 'All Status'))),
                    DropdownMenuItem(value: 'active', child: Text(context.t('نشط', 'Active'))),
                    DropdownMenuItem(value: 'cancelled', child: Text(context.t('ملغي', 'Cancelled'))),
                  ],
                  onChanged: (v) {
                    setState(() => _status = v ?? '');
                    _load();
                  },
                ),
                DropdownButton<String>(
                  value: _paymentStatus,
                  items: [
                    DropdownMenuItem(value: '', child: Text(context.t('كل الدفعات', 'All Payments'))),
                    DropdownMenuItem(value: 'paid', child: Text(context.t('مسدد', 'Paid'))),
                    DropdownMenuItem(value: 'unpaid', child: Text(context.t('متبقي', 'Unpaid'))),
                  ],
                  onChanged: (v) {
                    setState(() => _paymentStatus = v ?? '');
                    _load();
                  },
                ),
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: _empCtrl,
                    decoration: InputDecoration(labelText: context.t('الموظف', 'Employee')),
                    onSubmitted: (_) => _load(),
                  ),
                ),
                if (_from != null || _to != null || _ticketType.isNotEmpty || _status.isNotEmpty || _paymentStatus.isNotEmpty || _empCtrl.text.isNotEmpty)
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _from = null;
                        _to = null;
                        _ticketType = '';
                        _status = '';
                        _paymentStatus = '';
                        _empCtrl.clear();
                      });
                      _load();
                    },
                    child: Text(context.t('مسح الفلاتر', 'Clear Filters')),
                  ),
              ],
            ),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
          if (r != null)
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  if (cap != null) CapacityCard(capacity: cap),
                  const SizedBox(height: 12),
                  _stats(context, r),
                  _section(
                    context.t('حسب نوع التذكرة', 'By Ticket Type'),
                    [
                      context.t('النوع', 'Type'),
                      context.t('حجوزات', 'Bookings'),
                      context.t('تذاكر', 'Guests'),
                      context.t('الإجمالي', 'Value'),
                      context.t('المدفوع', 'Paid'),
                      context.t('المتبقي', 'Rem.'),
                      context.t('دخلوا', 'In'),
                    ],
                    _list('byType')
                        .map((e) => [
                              '${e['label']}',
                              '${e['bookings']}',
                              '${e['tickets']}',
                              _m(e['amount']),
                              _m(e['paid']),
                              _m(e['remaining']),
                              '${e['entered']}',
                            ])
                        .toList(),
                  ),
                  _section(
                    context.t('الحضور', 'Attendance'),
                    [context.t('البند', 'Status'), context.t('حجوزات', 'Bookings'), context.t('تذاكر', 'Guests')],
                    [
                      [context.t('دخلوا', 'Checked In'), '${r['attendance']['enteredBookings']}', '${r['attendance']['enteredTickets']}'],
                      [context.t('لم يدخلوا', 'Not Checked In'), '${r['attendance']['pendingBookings']}', '${r['attendance']['pendingTickets']}'],
                    ],
                  ),
                  _section(
                    context.t('حسب الموظف', 'By Employee'),
                    [context.t('المستخدم', 'Employee'), context.t('حجوزات', 'Bookings'), context.t('تذاكر', 'Guests'), context.t('الإجمالي', 'Value'), context.t('المدفوع', 'Paid')],
                    _list('byUser').map((e) => ['${e['user']}', '${e['bookings']}', '${e['tickets']}', _m(e['amount']), _m(e['paid'])]).toList(),
                  ),
                  _section(
                    context.t('حسب تاريخ الحجز', 'By Date'),
                    [context.t('التاريخ', 'Date'), context.t('حجوزات', 'Bookings'), context.t('تذاكر', 'Guests'), context.t('الإجمالي', 'Value'), context.t('المدفوع', 'Paid')],
                    _list('byDate').map((e) => ['${e['date']}', '${e['bookings']}', '${e['tickets']}', _m(e['amount']), _m(e['paid'])]).toList(),
                  ),
                  _section(
                    context.t('الطاولات', 'Tables'),
                    [context.t('الطاولة', 'Table'), context.t('حجوزات', 'Bookings'), context.t('أفراد', 'Guests')],
                    _list('tables').map((e) => ['${e['tableNo']}', '${e['bookings']}', '${e['guests']}']).toList(),
                  ),
                  _section(
                    context.t('مبالغ متبقية', 'Outstanding Balances'),
                    [context.t('الحجز', 'Ref'), context.t('الاسم', 'Name'), context.t('التليفون', 'Phone'), context.t('الطاولة', 'Table'), context.t('المتبقي', 'Rem.')],
                    _list('outstanding').map((e) => ['${e['bookingId']}', '${e['name']}', '${e['phone']}', '${e['tableNo']}', _m(e['remaining'])]).toList(),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      '${context.t('آخر تحديث', 'Generated at')}: ${fmtTs('${r['generatedAt']}')}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _stats(BuildContext context, Map r) {
    final t = r['totals'] as Map;
    final f = (r['financials'] as Map?) ?? t;
    Widget s(String k, String v, {Color? color}) => SizedBox(
          width: 148,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Text(v, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: color)),
                  Text(k, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
        );
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      alignment: WrapAlignment.center,
      children: [
        s(context.t('حجوزات نشطة', 'Active Bookings'), '${t['bookings']}'),
        s(context.t('إجمالي الضيوف', 'Total Guests'), '${t['tickets']}'),
        s(context.t('قيمة الحجوزات', 'Booking Value'), _m(f['bookingValue'] ?? t['amount'])),
        s(context.t('المحصل الفعلي', 'Collected'), _m(f['collected'] ?? t['paid']), color: Colors.green.shade700),
        s(context.t('المسترد', 'Refunds'), _m(f['refunds'] ?? 0), color: Colors.orange.shade800),
        s(context.t('صافي الإيراد', 'Net Revenue'), _m(f['netRevenue'] ?? t['paid']), color: Theme.of(context).colorScheme.primary),
        s(context.t('المتبقي', 'Outstanding'), _m(f['outstanding'] ?? t['remaining'])),
        s(context.t('ملغي', 'Cancelled'), '${t['cancelled']}', color: Colors.red.shade700),
      ],
    );
  }

  Widget _section(String title, List<String> cols, List<List<String>> rows) {
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (rows.isEmpty)
              Text(context.t('لا توجد بيانات', 'No data'))
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: cols.map((c) => DataColumn(label: Text(c))).toList(),
                  rows: rows.map((r) => DataRow(cells: r.map((c) => DataCell(Text(c))).toList())).toList(),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
