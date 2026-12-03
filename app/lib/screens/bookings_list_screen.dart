import 'dart:async';
import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/utils.dart';
import 'booking_detail_screen.dart';
import 'booking_form_screen.dart';

class BookingsListScreen extends StatefulWidget {
  const BookingsListScreen({super.key});
  @override
  State<BookingsListScreen> createState() => _BookingsListScreenState();
}

class _BookingsListScreenState extends State<BookingsListScreen> {
  final _searchCtrl = TextEditingController();
  List<Booking> _items = [];
  bool _loading = true, _loadingMore = false, _hasMore = false;
  int _total = 0, _seq = 0;
  String? _error;
  String _status = '';
  String _paymentStatus = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({required bool reset}) async {
    final mySeq = ++_seq;
    final offset = reset ? 0 : _items.length;
    setState(() {
      if (reset) {
        _loading = true;
      } else {
        _loadingMore = true;
      }
      _error = null;
    });
    try {
      final res = await AppScope.apiOf(context).call('listBookings', {
        'q': _searchCtrl.text.trim(),
        'status': _status,
        'paymentStatus': _paymentStatus,
        'paginated': true,
        'offset': offset,
        'limit': 50,
      }) as Map;
      if (!mounted || mySeq != _seq) return;
      final list = (res['items'] as List).map((e) => Booking.fromJson(e as Map)).toList();
      setState(() {
        _items = reset ? list : [..._items, ...list];
        _total = (res['total'] as num?)?.toInt() ?? _items.length;
        _hasMore = res['hasMore'] == true;
      });
    } on ApiException catch (e) {
      if (mounted && mySeq == _seq) setState(() => _error = e.message);
    } finally {
      if (mounted && mySeq == _seq) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('${context.t('الحجوزات', 'Bookings')} ($_total)'),
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: context.t('حجز جديد', 'New Booking'),
        onPressed: () async {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BookingFormScreen()));
          if (mounted) _load(reset: true);
        },
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: context.t(
                  'بحث بالاسم / التليفون / رقم الحجز / الإيصال / الطاولة',
                  'Search name / phone / booking ID / receipt / table',
                ),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchCtrl.clear();
                          _load(reset: true);
                        },
                      ),
              ),
              onChanged: (_) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 450), () => _load(reset: true));
              },
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                _chip(context.t('الكل', 'All'), _status == '' && _paymentStatus == '', () {
                  setState(() {
                    _status = '';
                    _paymentStatus = '';
                  });
                  _load(reset: true);
                }),
                _chip(context.t('نشط', 'Active'), _status == 'active', () {
                  setState(() => _status = _status == 'active' ? '' : 'active');
                  _load(reset: true);
                }),
                _chip(context.t('دخلوا', 'Checked In'), _status == 'entered', () {
                  setState(() => _status = _status == 'entered' ? '' : 'entered');
                  _load(reset: true);
                }),
                _chip(context.t('لم يدخلوا', 'Pending Entry'), _status == 'pending_entry', () {
                  setState(() => _status = _status == 'pending_entry' ? '' : 'pending_entry');
                  _load(reset: true);
                }),
                _chip(context.t('ملغي', 'Cancelled'), _status == 'cancelled', () {
                  setState(() => _status = _status == 'cancelled' ? '' : 'cancelled');
                  _load(reset: true);
                }),
                _chip(context.t('متبقي دفع', 'Unpaid'), _paymentStatus == 'unpaid', () {
                  setState(() => _paymentStatus = _paymentStatus == 'unpaid' ? '' : 'unpaid');
                  _load(reset: true);
                }),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _load(reset: true),
              child: !_loading && _items.isEmpty
                  ? ListView(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(40),
                          child: Center(child: Text(context.t('لا توجد حجوزات مطابقة', 'No matching bookings found'))),
                        ),
                      ],
                    )
                  : ListView.separated(
                      itemCount: _items.length + (_hasMore ? 1 : 0),
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        if (i == _items.length) {
                          return Padding(
                            padding: const EdgeInsets.all(12),
                            child: Center(
                              child: OutlinedButton(
                                onPressed: _loadingMore ? null : () => _load(reset: false),
                                child: _loadingMore
                                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                                    : Text(context.t('عرض المزيد', 'Load More')),
                              ),
                            ),
                          );
                        }
                        final b = _items[i];
                        return ListTile(
                          title: Text('${b.name}  •  ${b.qty} ${b.ticketTypeLabel}'),
                          subtitle: Text(
                            '${b.bookingId}  •  ${b.phone}  •  ${context.t('متبقي', 'Rem.')} ${fmtMoney(b.remaining)}',
                          ),
                          leading: Icon(
                            b.isCancelled
                                ? Icons.cancel
                                : (b.isEntered ? Icons.check_circle : Icons.confirmation_number),
                            color: b.isCancelled ? Colors.red : (b.isEntered ? Colors.green : null),
                          ),
                          trailing: b.tableNo.isEmpty ? null : Chip(label: Text(b.tableNo)),
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(builder: (_) => BookingDetailScreen(bookingId: b.bookingId)),
                            );
                            if (mounted) _load(reset: true);
                          },
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: FilterChip(label: Text(label), selected: selected, onSelected: (_) => onTap()),
      );
}
