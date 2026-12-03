import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/config.dart';
import '../core/file_helper.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/utils.dart';
import '../widgets/qr_ticket_card.dart';
import 'booking_form_screen.dart';

class BookingDetailScreen extends StatefulWidget {
  const BookingDetailScreen({super.key, this.initial, this.bookingId});
  final Booking? initial;
  final String? bookingId;
  @override
  State<BookingDetailScreen> createState() => _BookingDetailScreenState();
}

class _BookingDetailScreenState extends State<BookingDetailScreen> {
  final _ticketKey = GlobalKey();
  Booking? _b;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _b = widget.initial;
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    try {
      final id = widget.initial?.bookingId ?? widget.bookingId!;
      final res = await AppScope.apiOf(context).call('getBooking', {'bookingId': id}) as Map;
      if (mounted) {
        setState(() {
          _b = Booking.fromJson(res['booking'] as Map);
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        if (_b == null) {
          setState(() => _error = e.message);
        } else {
          _toast(e.message);
        }
      }
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<Uint8List> _capturePng() async {
    final boundary = _ticketKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 3);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  String _message(bool isAr) {
    final b = _b!;
    if (isAr) {
      return 'أهلاً ${b.name}،\nتم تأكيد حجزك (${b.bookingId}) في ${AppConfig.eventNameAr} - ${AppConfig.hotelNameAr}.\n'
          'عدد التذاكر: ${b.qty} (${b.ticketTypeLabel})${b.tableNo.isNotEmpty ? ' - طاولة: ${b.tableNo}' : ''}.\n'
          'مرفق كود الدخول، برجاء إبرازه عند البوابة.';
    }
    return 'Hello ${b.name},\nYour reservation (${b.bookingId}) for ${AppConfig.eventNameEn} - ${AppConfig.hotelNameEn} is confirmed.\n'
        'Tickets: ${b.qty} (${b.ticketTypeLabel})${b.tableNo.isNotEmpty ? ' - Table: ${b.tableNo}' : ''}.\n'
        'Please present the attached QR code at the gate.';
  }

  Future<void> _saveImage() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final png = await _capturePng();
      final saved = await saveFileBytes(
        fileName: 'ticket-${_b!.bookingId}',
        ext: 'png',
        bytes: png,
        mimeType: 'image/png',
      );
      if (!mounted) return;
      _toast(saved != null
          ? context.t('تم حفظ صورة التذكرة: $saved', 'Ticket image saved: $saved')
          : context.t('تم حفظ الصورة', 'Image saved'));
    } catch (_) {
      _toast(context.t('تعذر حفظ الصورة', 'Failed to save ticket image'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendWhatsApp() async {
    if (_busy) return;
    setState(() => _busy = true);
    final isAr = context.isAr;
    try {
      final png = await _capturePng();
      final text = _message(isAr);
      if (kIsWeb) {
        await saveFileBytes(
          fileName: 'ticket-${_b!.bookingId}',
          ext: 'png',
          bytes: png,
          mimeType: 'image/png',
        );
        final uri = Uri.parse('https://wa.me/${waNumber(_b!.phone)}?text=${Uri.encodeComponent(text)}');
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (mounted) _toast(context.t('تم حفظ الصورة، أرفقها في المحادثة', 'Image saved — attach it in WhatsApp chat'));
      } else {
        final ok = await shareTicketPng(
          pngBytes: png,
          fileName: 'ticket-${_b!.bookingId}',
          text: text,
        );
        if (!ok && mounted) {
          final uri = Uri.parse('https://wa.me/${waNumber(_b!.phone)}?text=${Uri.encodeComponent(text)}');
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      }
    } catch (_) {
      if (mounted) _toast(context.t('تعذر تجهيز الصورة للمشاركة', 'Failed to prepare ticket image'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editBooking() async {
    final updated = await Navigator.of(context).push<Booking>(
      MaterialPageRoute(builder: (_) => BookingFormScreen(existing: _b)),
    );
    if (updated != null && mounted) {
      setState(() => _b = updated);
      _toast(context.t('تم تحديث الحجز بنجاح', 'Booking updated successfully'));
    }
  }

  Future<void> _rotateQr() async {
    final api = AppScope.apiOf(context);
    final rotatedMsg = context.t('تم إنشاء كود QR جديد', 'New QR code generated');
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(context.t('تحديث كود الدخول (QR)', 'Regenerate QR Token')),
        content: Text(context.t(
          'سيتم إبطال الكود القديم فوراً وإنشاء كود جديد لهذا الحجز. هل أنت متأكد؟',
          'The previous QR code will be invalidated immediately and a new one issued. Continue?',
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.t('إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.t('تأكيد', 'Regenerate'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(
      () => api.call('rotateQr', {'bookingId': _b!.bookingId}),
      successMsg: rotatedMsg,
    );
  }

  Future<void> _addPayment() async {
    final formKey = GlobalKey<FormState>();
    final amountCtrl = TextEditingController();
    final receiptCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final payReqId = const Uuid().v4();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.t('إضافة دفعة', 'Add Payment')),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
                decoration: InputDecoration(
                  labelText: ctx.t('المبلغ (المتبقي ${fmtMoney(_b!.remaining)})', 'Amount (Rem. ${fmtMoney(_b!.remaining)})'),
                ),
                validator: (v) {
                  final a = double.tryParse(v ?? '');
                  if (a == null || a <= 0) return ctx.t('أدخل مبلغاً صحيحاً', 'Enter valid amount');
                  if (a > _b!.remaining) return ctx.t('أكبر من المتبقي', 'Exceeds remaining');
                  return null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: receiptCtrl,
                maxLength: 40,
                decoration: InputDecoration(labelText: ctx.t('رقم الإيصال', 'Receipt No.'), counterText: ''),
                validator: (v) => (v == null || v.trim().isEmpty) ? ctx.t('رقم الإيصال مطلوب', 'Receipt required') : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: notesCtrl,
                maxLength: 120,
                decoration: InputDecoration(labelText: ctx.t('ملاحظة (اختياري)', 'Note (optional)'), counterText: ''),
              ),
            ],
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
    );
    final amountVal = double.tryParse(amountCtrl.text) ?? 0;
    final receiptVal = receiptCtrl.text.trim();
    final noteVal = notesCtrl.text.trim();
    amountCtrl.dispose();
    receiptCtrl.dispose();
    notesCtrl.dispose();

    if (ok != true || !mounted) return;
    await _run(
      () => AppScope.apiOf(context).call('addPayment', {
        'requestId': payReqId,
        'bookingId': _b!.bookingId,
        'amount': amountVal,
        'receiptNo': receiptVal,
        'notes': noteVal,
      }),
      successMsg: context.t('تم تسجيل الدفعة بنجاح', 'Payment recorded'),
    );
  }

  Future<void> _cancel() async {
    final formKey = GlobalKey<FormState>();
    final reasonCtrl = TextEditingController();
    final refundCtrl = TextEditingController(text: _b!.paid > 0 ? fmtMoney(_b!.paid) : '0');
    final refundRecCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.t('إلغاء الحجز', 'Cancel Booking')),
        content: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: reasonCtrl,
                  maxLength: 200,
                  decoration: InputDecoration(labelText: ctx.t('سبب الإلغاء', 'Cancellation Reason')),
                  validator: (v) => (v == null || v.trim().isEmpty) ? ctx.t('سبب الإلغاء مطلوب', 'Reason required') : null,
                ),
                if (_b!.paid > 0) ...[
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: refundCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
                    decoration: InputDecoration(
                      labelText: ctx.t('مبلغ الاسترداد (المدفوع ${fmtMoney(_b!.paid)})', 'Refund Amount (Paid ${fmtMoney(_b!.paid)})'),
                    ),
                    validator: (v) {
                      final r = double.tryParse(v ?? '');
                      if (r == null || r < 0) return ctx.t('مبلغ غير صحيح', 'Invalid amount');
                      if (r > _b!.paid) return ctx.t('أكبر من المدفوع', 'Exceeds paid amount');
                      return null;
                    },
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: refundRecCtrl,
                    maxLength: 40,
                    decoration: InputDecoration(
                      labelText: ctx.t('رقم إيصال الاسترداد (اختياري)', 'Refund Receipt No. (optional)'),
                      counterText: '',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.t('رجوع', 'Back'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              if (formKey.currentState!.validate()) Navigator.pop(ctx, true);
            },
            child: Text(ctx.t('تأكيد الإلغاء', 'Confirm Cancel')),
          ),
        ],
      ),
    );

    final reason = reasonCtrl.text.trim();
    final refund = double.tryParse(refundCtrl.text) ?? 0;
    final refundRec = refundRecCtrl.text.trim();
    reasonCtrl.dispose();
    refundCtrl.dispose();
    refundRecCtrl.dispose();

    if (ok != true || !mounted) return;
    await _run(
      () => AppScope.apiOf(context).call('cancelBooking', {
        'bookingId': _b!.bookingId,
        'reason': reason,
        'refundAmount': refund,
        'refundReceiptNo': refundRec,
      }),
      successMsg: context.t('تم إلغاء الحجز وإرجاع السعة', 'Booking cancelled and capacity released'),
    );
  }

  Future<void> _run(Future<dynamic> Function() op, {String? successMsg}) async {
    setState(() => _busy = true);
    try {
      final res = await op() as Map;
      if (mounted) {
        setState(() => _b = Booking.fromJson(res['booking'] as Map));
        if (successMsg != null) _toast(successMsg);
      }
    } on ApiException catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = _b;
    final user = AppScope.authOf(context).user!;
    final currency = context.t('ج.م', 'EGP');

    return Scaffold(
      appBar: AppBar(
        title: Text(b == null ? context.t('الحجز', 'Booking') : '${context.t('حجز', 'Booking')} ${b.bookingId}'),
        actions: [
          if (b != null && !b.isCancelled && !b.isEntered && user.canBook)
            IconButton(
              tooltip: context.t('تعديل الحجز', 'Edit Booking'),
              icon: const Icon(Icons.edit),
              onPressed: _busy ? null : _editBooking,
            ),
          if (b != null && !b.isCancelled && !b.isEntered && user.isAdmin)
            IconButton(
              tooltip: context.t('تجديد كود QR', 'Regenerate QR'),
              icon: const Icon(Icons.qr_code_2),
              onPressed: _busy ? null : _rotateQr,
            ),
        ],
      ),
      body: b == null
          ? Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator())
          : Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (b.isCancelled)
                        _banner(
                          context.t('ملغي: ${b.cancelReason}', 'Cancelled: ${b.cancelReason}'),
                          Colors.red,
                        ),
                      if (b.isEntered)
                        _banner(
                          context.t('تم الدخول ${fmtTs(b.scannedAt)} (${b.scannedBy})',
                              'Checked in ${fmtTs(b.scannedAt)} (${b.scannedBy})'),
                          Colors.green,
                        ),
                      if (b.qrToken != null && b.qrToken!.isNotEmpty && !b.isCancelled)
                        Center(child: RepaintBoundary(key: _ticketKey, child: QrTicketCard(booking: b))),
                      const SizedBox(height: 12),
                      if (b.qrToken != null && b.qrToken!.isNotEmpty && !b.isCancelled)
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: _busy ? null : _sendWhatsApp,
                                icon: const Icon(Icons.send),
                                label: Text(context.t('إرسال عبر واتساب', 'Send via WhatsApp')),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _saveImage,
                              icon: const Icon(Icons.download),
                              label: Text(context.t('حفظ', 'Save')),
                            ),
                          ],
                        ),
                      const SizedBox(height: 12),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              _row(context.t('الاسم', 'Name'), b.name),
                              _row(context.t('التليفون', 'Phone'), b.phone, ltr: true),
                              _row(context.t('تاريخ الحجز', 'Date'), b.bookingDate, ltr: true),
                              _row(context.t('النوع', 'Type'), '${b.ticketTypeLabel} × ${b.qty}'),
                              _row(context.t('أرقام التذاكر', 'Tickets'), '${b.ticketFrom} - ${b.ticketTo}', ltr: true),
                              _row(context.t('سعر التذكرة', 'Unit Price'), '${fmtMoney(b.unitPrice)} $currency'),
                              _row(context.t('الإجمالي', 'Total'), '${fmtMoney(b.total)} $currency'),
                              _row(context.t('المدفوع', 'Paid'), '${fmtMoney(b.paid)} $currency'),
                              _row(context.t('المتبقي', 'Remaining'), '${fmtMoney(b.remaining)} $currency'),
                              if (b.refunded > 0) _row(context.t('المسترد', 'Refunded'), '${fmtMoney(b.refunded)} $currency'),
                              _row(context.t('رقم الإيصال', 'Receipt No.'), b.receiptNo.isEmpty ? '-' : b.receiptNo),
                              _row(context.t('الطاولة', 'Table'), b.tableNo.isEmpty ? '-' : b.tableNo),
                              _row(context.t('ملاحظات', 'Notes'), b.notes.isEmpty ? '-' : b.notes),
                              _row(context.t('سُجل بواسطة', 'Created By'), '${b.createdBy} - ${fmtTs(b.createdAt)}'),
                              if (b.updatedAt.isNotEmpty)
                                _row(context.t('آخر تعديل', 'Last Updated'), '${b.updatedBy} - ${fmtTs(b.updatedAt)}'),
                            ],
                          ),
                        ),
                      ),
                      if (b.payments.isNotEmpty)
                        Card(
                          child: Column(
                            children: [
                              ListTile(title: Text(context.t('سجل الدفعات والاسترداد', 'Payment & Refund History'))),
                              for (final p in b.payments)
                                ListTile(
                                  dense: true,
                                  leading: Icon(
                                    p.isRefund ? Icons.undo : Icons.payments,
                                    color: p.isRefund ? Colors.red : Colors.green,
                                  ),
                                  title: Text(
                                    '${p.isRefund ? context.t('استرداد', 'Refund') : context.t('دفعة', 'Payment')}: '
                                    '${fmtMoney(p.amount)} $currency - ${context.t('إيصال', 'Rec.')} ${p.receiptNo}',
                                  ),
                                  subtitle: Text('${fmtTs(p.paidAt)} - ${p.recordedBy}${p.notes.isNotEmpty ? ' • ${p.notes}' : ''}'),
                                ),
                            ],
                          ),
                        ),
                      if (!b.isCancelled && b.remaining > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : _addPayment,
                            icon: const Icon(Icons.add),
                            label: Text(context.t('إضافة دفعة', 'Add Payment')),
                          ),
                        ),
                      if (user.isAdmin && !b.isCancelled && !b.isEntered)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: TextButton.icon(
                            onPressed: _busy ? null : _cancel,
                            icon: const Icon(Icons.cancel, color: Colors.red),
                            label: Text(context.t('إلغاء الحجز', 'Cancel Booking'), style: const TextStyle(color: Colors.red)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _banner(String t, Color c) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(8)),
        child: Text(t, textAlign: TextAlign.center, style: TextStyle(color: c, fontWeight: FontWeight.bold)),
      );

  Widget _row(String k, String v, {bool ltr = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 120, child: Text(k, style: const TextStyle(color: Colors.grey))),
            Expanded(
              child: ltr ? Directionality(textDirection: TextDirection.ltr, child: Text(v)) : Text(v),
            ),
          ],
        ),
      );
}
