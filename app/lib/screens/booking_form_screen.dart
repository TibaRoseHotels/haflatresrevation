import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/utils.dart';
import 'booking_detail_screen.dart';

class BookingFormScreen extends StatefulWidget {
  const BookingFormScreen({super.key, this.existing});
  final Booking? existing;

  @override
  State<BookingFormScreen> createState() => _BookingFormScreenState();
}

class _BookingFormScreenState extends State<BookingFormScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _qty = TextEditingController();
  final _from = TextEditingController();
  final _to = TextEditingController();
  final _paid = TextEditingController();
  final _receipt = TextEditingController();
  final _table = TextEditingController();
  final _notes = TextEditingController();

  DateTime _date = DateTime.now();
  List<TicketPrice> _prices = [];
  TicketPrice? _type;
  CapacitySummary? _cap;
  bool _loading = true, _saving = false, _toAuto = true, _syncing = false;
  String? _error;
  final String _requestId = const Uuid().v4();

  bool get _isEdit => widget.existing != null;
  int get _qtyV => int.tryParse(_qty.text) ?? 0;
  double get _total => (_type?.price ?? 0) * _qtyV;
  double get _paidV => _isEdit ? widget.existing!.paid : (double.tryParse(_paid.text) ?? 0);
  double get _remaining => _total - _paidV;

  int? get _availableForThisBooking {
    final c = _cap;
    if (c == null) return null;
    return c.remainingCapacity + (widget.existing?.qty ?? 0);
  }

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _name.text = e.name;
      _phone.text = e.phone;
      _qty.text = '${e.qty}';
      _from.text = '${e.ticketFrom}';
      _to.text = '${e.ticketTo}';
      _table.text = e.tableNo;
      _notes.text = e.notes;
      final parsed = DateTime.tryParse(e.bookingDate);
      if (parsed != null) _date = parsed;
    }
    for (final c in [_qty, _from, _paid]) {
      c.addListener(_onChange);
    }
    _to.addListener(() {
      if (_to.text.isNotEmpty && !_syncing) _toAuto = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadInitialData());
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _qty.dispose();
    _from.dispose();
    _to.dispose();
    _paid.dispose();
    _receipt.dispose();
    _table.dispose();
    _notes.dispose();
    super.dispose();
  }

  void _onChange() {
    final f = int.tryParse(_from.text), q = _qtyV;
    if (_toAuto && f != null && q > 0) {
      _syncing = true;
      _to.text = '${f + q - 1}';
      _syncing = false;
    }
    setState(() {});
  }

  Future<void> _loadInitialData() async {
    if (!mounted) return;
    final api = AppScope.apiOf(context);
    try {
      final results = await Future.wait([
        api.call('prices'),
        api.call('capacity'),
      ]);
      if (!mounted) return;
      final priceList = (results[0] as List).map((e) => TicketPrice.fromJson(e as Map)).toList();
      final cap = CapacitySummary.fromJson(results[1] as Map);
      TicketPrice? selected = _isEdit ? null : (priceList.isNotEmpty ? priceList.first : null);
      if (widget.existing != null) {
        for (final p in priceList) {
          if (p.code == widget.existing!.ticketType) {
            selected = p;
            break;
          }
        }
      }
      setState(() {
        _prices = priceList;
        _type = selected;
        _cap = cap;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2024),
      lastDate: DateTime(2100),
    );
    if (d != null) setState(() => _date = d);
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate() || _type == null || _saving) return;
    if (_type!.price <= 0) {
      setState(() {
        _error = context.t(
          'سعر التذكرة مضبوط على 0. يرجى تحديث الأسعار في شيت Prices قبل تسجيل الحجز.',
          'Ticket price is 0. Update prices in the Prices sheet before creating bookings.',
        );
      });
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final api = AppScope.apiOf(context);
    try {
      if (_isEdit) {
        final res = await api.call('updateBooking', {
          'bookingId': widget.existing!.bookingId,
          'bookingDate': fmtDate(_date),
          'name': _name.text.trim(),
          'phone': _phone.text.trim(),
          'ticketType': _type!.code,
          'qty': _qtyV,
          'ticketFrom': int.parse(_from.text),
          'ticketTo': int.parse(_to.text),
          'tableNo': _table.text.trim(),
          'notes': _notes.text.trim(),
        }) as Map;
        if (!mounted) return;
        Navigator.of(context).pop(Booking.fromJson(res['booking'] as Map));
      } else {
        final res = await api.call('createBooking', {
          'requestId': _requestId,
          'bookingDate': fmtDate(_date),
          'name': _name.text.trim(),
          'phone': _phone.text.trim(),
          'ticketType': _type!.code,
          'qty': _qtyV,
          'ticketFrom': int.parse(_from.text),
          'ticketTo': int.parse(_to.text),
          'paid': _paidV,
          'receiptNo': _receipt.text.trim(),
          'tableNo': _table.text.trim(),
          'notes': _notes.text.trim(),
        }) as Map;
        if (!mounted) return;
        final b = Booking.fromJson(res['booking'] as Map);
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => BookingDetailScreen(initial: b)),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = e.message);
        if (e.code == 'CAPACITY_EXCEEDED') _loadInitialData();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _req(String? v) => (v == null || v.trim().isEmpty) ? context.t('مطلوب', 'Required') : null;
  String? _intReq(String? v) => (int.tryParse(v ?? '') == null || int.parse(v!) < 1) ? context.t('رقم غير صحيح', 'Invalid number') : null;

  @override
  Widget build(BuildContext context) {
    final digits = [FilteringTextInputFormatter.digitsOnly];
    final avail = _availableForThisBooking;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit
            ? context.t('تعديل حجز ${widget.existing!.bookingId}', 'Edit ${widget.existing!.bookingId}')
            : context.t('تسجيل حجز', 'New Booking')),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Form(
                    key: _form,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (avail != null)
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: avail == 0 ? Colors.red.withValues(alpha: 0.12) : cs.primaryContainer,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.event_seat, color: avail == 0 ? Colors.red : cs.onPrimaryContainer),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    context.t(
                                      'المقاعد المتاحة حالياً: $avail من ${_cap!.maxCapacity}',
                                      'Available seats: $avail of ${_cap!.maxCapacity}',
                                    ),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: avail == 0 ? Colors.red.shade800 : cs.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (_error != null) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: cs.errorContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(_error!, style: TextStyle(color: cs.onErrorContainer)),
                          ),
                        ],
                        InkWell(
                          onTap: _pickDate,
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: context.t('تاريخ الحجز', 'Booking Date'),
                              prefixIcon: const Icon(Icons.event),
                            ),
                            child: Text(fmtDate(_date)),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _name,
                          maxLength: 80,
                          validator: _req,
                          decoration: InputDecoration(
                            labelText: context.t('الاسم', 'Guest Name'),
                            prefixIcon: const Icon(Icons.person),
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _phone,
                          maxLength: 15,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                          validator: (v) {
                            final n = (v ?? '').replaceAll(RegExp(r'[^0-9]'), '').length;
                            return (n < 8 || n > 15) ? context.t('رقم تليفون غير صحيح', 'Invalid phone number') : null;
                          },
                          decoration: InputDecoration(
                            labelText: context.t('رقم التليفون', 'Phone Number'),
                            prefixIcon: const Icon(Icons.phone),
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<TicketPrice>(
                          initialValue: _type,
                          decoration: InputDecoration(
                            labelText: context.t('نوع التذكرة', 'Ticket Type'),
                            prefixIcon: const Icon(Icons.confirmation_number),
                          ),
                          items: _prices
                              .map((p) => DropdownMenuItem(
                                    value: p,
                                    child: Text('${p.label} - ${fmtMoney(p.price)} ${context.t('ج.م', 'EGP')}'),
                                  ))
                              .toList(),
                          onChanged: (v) => setState(() => _type = v),
                          validator: (v) {
                            if (v == null) return context.t('مطلوب', 'Required');
                            if (v.price <= 0) {
                              return context.t('سعر هذا النوع غير مضبوط (0)', 'Price is not configured (0)');
                            }
                            return null;
                          },
                        ),
                        if (_type != null && _type!.price <= 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              context.t(
                                'لا يمكن حفظ حجز بسعر 0 — حدّث الأسعار في شيت Prices أولاً',
                                'Cannot save a zero-price booking — update Prices sheet first',
                              ),
                              style: TextStyle(color: cs.error, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _qty,
                          keyboardType: TextInputType.number,
                          inputFormatters: digits,
                          validator: (v) {
                            final e = _intReq(v);
                            if (e != null) return e;
                            final q = int.parse(v!);
                            if (avail != null && q > avail) {
                              return context.t('السعة المتاحة $avail فقط', 'Only $avail seats available');
                            }
                            return null;
                          },
                          decoration: InputDecoration(
                            labelText: context.t('العدد', 'Guests Count'),
                            prefixIcon: const Icon(Icons.groups),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _from,
                                keyboardType: TextInputType.number,
                                inputFormatters: digits,
                                validator: _intReq,
                                decoration: InputDecoration(labelText: context.t('رقم التذاكر من', 'Ticket From')),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextFormField(
                                controller: _to,
                                keyboardType: TextInputType.number,
                                inputFormatters: digits,
                                validator: (v) {
                                  final e = _intReq(v);
                                  if (e != null) return e;
                                  final f = int.tryParse(_from.text);
                                  if (f != null && int.parse(v!) - f + 1 != _qtyV) {
                                    return context.t('لا يطابق العدد', 'Does not match count');
                                  }
                                  return null;
                                },
                                decoration: InputDecoration(labelText: context.t('إلى', 'To')),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Card(
                          color: cs.surfaceContainerHighest,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(context.t('الإجمالي', 'Total')),
                                Text('${fmtMoney(_total)} ${context.t('ج.م', 'EGP')}',
                                    style: Theme.of(context).textTheme.titleMedium),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (!_isEdit) ...[
                          TextFormField(
                            controller: _paid,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
                            validator: (v) => _paidV > _total ? context.t('أكبر من الإجمالي', 'Exceeds total') : null,
                            decoration: InputDecoration(
                              labelText: context.t('المدفوع', 'Paid Amount'),
                              prefixIcon: const Icon(Icons.payments),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        InputDecorator(
                          decoration: InputDecoration(
                            labelText: context.t('المتبقي', 'Remaining'),
                            prefixIcon: const Icon(Icons.account_balance_wallet),
                          ),
                          child: Text('${fmtMoney(_remaining < 0 ? 0 : _remaining)} ${context.t('ج.م', 'EGP')}'),
                        ),
                        if (_isEdit && _total < _paidV)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              context.t('الإجمالي الجديد أقل من المدفوع (${fmtMoney(_paidV)})',
                                  'New total is less than paid (${fmtMoney(_paidV)})'),
                              style: TextStyle(color: cs.error, fontSize: 12),
                            ),
                          ),
                        if (!_isEdit) ...[
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: _receipt,
                            maxLength: 40,
                            validator: (v) => (_paidV > 0 && (v ?? '').trim().isEmpty)
                                ? context.t('مطلوب عند وجود مدفوع', 'Required when paid > 0')
                                : null,
                            decoration: InputDecoration(
                              labelText: context.t('رقم إيصال الدفع', 'Receipt No.'),
                              prefixIcon: const Icon(Icons.receipt_long),
                              counterText: '',
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _table,
                          maxLength: 20,
                          decoration: InputDecoration(
                            labelText: context.t('رقم الطاولة (Table)', 'Table No.'),
                            prefixIcon: const Icon(Icons.table_restaurant),
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _notes,
                          maxLines: 3,
                          maxLength: 500,
                          decoration: InputDecoration(
                            labelText: context.t('ملاحظات', 'Notes'),
                            prefixIcon: const Icon(Icons.notes),
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            onPressed: _saving ? null : _submit,
                            icon: _saving
                                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.check),
                            label: Text(_isEdit
                                ? context.t('حفظ التعديلات', 'Save Changes')
                                : context.t('حفظ الحجز وتوليد الكود', 'Save & Generate QR')),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
