import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../core/api_client.dart';
import '../core/app_scope.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/utils.dart';

/// Gate QR scanner (Web over HTTPS & Android).
/// One scan = one atomic call inside Apps Script LockService.
class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});
  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> with WidgetsBindingObserver {
  late MobileScannerController _ctrl;
  int _scannerEpoch = 0;
  bool _busy = false;
  bool _torchOn = false;
  bool _sheetOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctrl = _createController();
  }

  MobileScannerController _createController() => MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
        formats: const [BarcodeFormat.qrCode],
      );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_busy || _sheetOpen) return;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (_ctrl.value.isRunning) {
        _ctrl.stop().catchError((_) {});
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_ctrl.value.isInitialized &&
          !_ctrl.value.isRunning &&
          _ctrl.value.error == null) {
        _ctrl.start().catchError((_) {});
      }
    }
  }

  Future<void> _retryCamera() async {
    final old = _ctrl;
    setState(() {
      _scannerEpoch += 1;
      _torchOn = false;
      _ctrl = _createController();
    });
    await old.dispose();
  }

  Future<void> _onDetect(BarcodeCapture cap) async {
    if (_busy || _sheetOpen || cap.barcodes.isEmpty) return;
    final raw = cap.barcodes.first.rawValue;
    if (raw == null || raw.isEmpty || raw.length > 200) return;

    setState(() => _busy = true);
    final api = AppScope.apiOf(context);
    final errTitle = context.t('خطأ', 'Error');
    try {
      await _ctrl.stop();
    } catch (_) {}

    try {
      final res = await api.call('scan', {'token': raw}) as Map;
      if (mounted) await _showResult(res);
    } on ApiException catch (e) {
      if (mounted) await _showMessage(errTitle, e.message, Colors.orange);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        try {
          await _ctrl.start();
        } catch (_) {}
      }
    }
  }

  Future<void> _toggleTorch() async {
    if (kIsWeb) return;
    try {
      await _ctrl.toggleTorch();
      if (mounted) setState(() => _torchOn = !_torchOn);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.t('الفلاش غير متاح على هذا الجهاز', 'Flashlight unavailable'))),
        );
      }
    }
  }

  Future<void> _switchCamera() async {
    if (_busy) return;
    try {
      await _ctrl.switchCamera();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.t('لا توجد كاميرا أخرى متاحة', 'No other camera available'))),
        );
      }
    }
  }

  Future<void> _openManualVerify() async {
    _sheetOpen = true;
    try {
      await _ctrl.stop();
    } catch (_) {}
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ManualVerifySheet(onCheckedIn: _showResult),
    );
    _sheetOpen = false;
    if (mounted && !_busy) {
      try {
        await _ctrl.start();
      } catch (_) {}
    }
  }

  Future<void> _showMessage(String title, String body, Color color, {String? warningBanner}) => showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: color.withValues(alpha: 0.12),
          title: Text(title, style: TextStyle(color: color, fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (warningBanner != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.2),
                    border: Border.all(color: Colors.orange),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    warningBanner,
                    style: TextStyle(color: Colors.orange.shade900, fontWeight: FontWeight.bold),
                  ),
                ),
              Text(body),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.t('مسح التالي', 'Scan Next')),
            ),
          ],
        ),
      );

  Future<void> _showResult(Map res) {
    final status = '${res['status']}';
    final b = res['booking'] == null ? null : Booking.fromJson(res['booking'] as Map);
    final cur = context.t('ج.م', 'EGP');
    final details = b == null
        ? ''
        : '${context.t('رقم الحجز', 'Booking')}: ${b.bookingId}\n'
            '${context.t('الاسم', 'Name')}: ${b.name}\n'
            '${context.t('العدد', 'Guests')}: ${b.qty}\n'
            '${context.t('النوع', 'Type')}: ${b.ticketTypeLabel}\n'
            '${context.t('الطاولة', 'Table')}: ${b.tableNo.isEmpty ? '-' : b.tableNo}\n'
            '${context.t('التذاكر', 'Tickets')}: ${b.ticketFrom} - ${b.ticketTo}\n'
            '${context.t('حالة الدفع', 'Payment')}: ${b.remaining > 0 ? context.t('متبقي ${fmtMoney(b.remaining)} $cur', 'Unpaid (${fmtMoney(b.remaining)} $cur)') : context.t('مسدد بالكامل', 'Fully Paid')}';

    switch (status) {
      case 'ENTERED':
        final warn = res['unpaidWarning'] == true
            ? context.t(
                'تنبيه: يوجد مبلغ متبقي ${fmtMoney(b?.remaining ?? 0)} $cur لم يُسدد',
                'Warning: Remaining balance ${fmtMoney(b?.remaining ?? 0)} $cur unpaid',
              )
            : null;
        return _showMessage(context.t('تم الدخول ✔', 'Checked In ✔'), details, Colors.green, warningBanner: warn);
      case 'UNPAID_BLOCKED':
        return _showMessage(
          context.t('ممنوع الدخول — غير مسدد', 'Entry Blocked — Unpaid Balance'),
          details,
          Colors.red,
        );
      case 'ALREADY_SCANNED':
        return _showMessage(
          context.t('تم مسح هذا الكود من قبل', 'Already Scanned'),
          '$details\n\n${context.t('وقت الدخول', 'Entered at')}: ${fmtTs('${res['scannedAt']}')}\n${context.t('بواسطة', 'By')}: ${res['scannedBy']}',
          Colors.red,
        );
      case 'CANCELLED':
        return _showMessage(context.t('حجز ملغي', 'Cancelled Booking'), details, Colors.red);
      default:
        return _showMessage(
          context.t('كود غير صالح', 'Invalid QR Code'),
          context.t('هذا الكود غير موجود في النظام', 'This QR code is not recognized'),
          Colors.red,
        );
    }
  }

  String _cameraErrorMessage(BuildContext ctx, MobileScannerException err) {
    switch (err.errorCode) {
      case MobileScannerErrorCode.permissionDenied:
        return ctx.t(
          kIsWeb
              ? 'تم رفض صلاحية الكاميرا. اسمح للمتصفح بالوصول للكاميرا من إعدادات الموقع بجانب الرابط ثم اضغط "إعادة المحاولة"، أو استخدم التحقق اليدوي.'
              : 'تم رفض صلاحية الكاميرا. اسمح للتطبيق بالوصول للكاميرا من إعدادات الجهاز ثم اضغط "إعادة المحاولة"، أو استخدم التحقق اليدوي.',
          kIsWeb
              ? 'Camera permission denied. Allow camera access in browser site settings, then tap Retry, or use Manual Verification.'
              : 'Camera permission denied. Allow camera permission in device settings, then tap Retry, or use Manual Verification.',
        );
      case MobileScannerErrorCode.unsupported:
        return ctx.t(
          kIsWeb
              ? 'تعذر فتح الكاميرا عبر المتصفح. تأكد من فتح النظام عبر رابط HTTPS آمن ومن وجود كاميرا متصلة، أو استخدم التحقق اليدوي.'
              : 'الكاميرا غير مدعومة أو غير متاحة على هذا الجهاز. استخدم التحقق اليدوي.',
          kIsWeb
              ? 'Browser camera unavailable. Ensure the site is opened over HTTPS and a camera is available, or use Manual Verification.'
              : 'Camera unsupported or unavailable on this device. Use Manual Verification.',
        );
      default:
        return ctx.t(
          'تعذر تشغيل الكاميرا (${err.errorCode.name}). يمكنك إعادة المحاولة أو استخدام التحقق اليدوي.',
          'Failed to start camera (${err.errorCode.name}). You can retry or use Manual Verification.',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.t('مسح الكود', 'Gate Scanner')),
        actions: [
          if (!kIsWeb)
            IconButton(
              tooltip: context.t('الفلاش', 'Flashlight'),
              icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off),
              onPressed: _toggleTorch,
            ),
          IconButton(
            tooltip: context.t('تبديل الكاميرا', 'Switch Camera'),
            icon: const Icon(Icons.cameraswitch),
            onPressed: _switchCamera,
          ),
          IconButton(
            tooltip: context.t('بحث يدوي', 'Manual Verify'),
            icon: const Icon(Icons.search),
            onPressed: _openManualVerify,
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            key: ValueKey(_scannerEpoch),
            controller: _ctrl,
            onDetect: _onDetect,
            placeholderBuilder: (ctx, _) => ColoredBox(
              color: Colors.black,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: Colors.white),
                    const SizedBox(height: 16),
                    Text(
                      ctx.t('جاري تشغيل الكاميرا وطلب الصلاحية...', 'Starting camera & requesting permission...'),
                      style: const TextStyle(color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
            errorBuilder: (ctx, err, _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.videocam_off, size: 56, color: Colors.red),
                      const SizedBox(height: 12),
                      Text(
                        _cameraErrorMessage(ctx, err),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _retryCamera,
                            icon: const Icon(Icons.refresh),
                            label: Text(ctx.t('إعادة المحاولة', 'Retry Camera')),
                          ),
                          FilledButton.icon(
                            onPressed: _openManualVerify,
                            icon: const Icon(Icons.search),
                            label: Text(ctx.t('تحقق يدوي برقم الحجز / الهاتف', 'Manual Verification')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 250,
                height: 250,
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white, width: 3),
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 24,
            left: 24,
            right: 24,
            child: Center(
              child: FilledButton.tonalIcon(
                onPressed: _openManualVerify,
                icon: const Icon(Icons.pin),
                label: Text(context.t('تحقق يدوي (بدون كاميرا)', 'Manual Lookup Fallback')),
              ),
            ),
          ),
          if (_busy) const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}

class _ManualVerifySheet extends StatefulWidget {
  const _ManualVerifySheet({required this.onCheckedIn});
  final Future<void> Function(Map res) onCheckedIn;
  @override
  State<_ManualVerifySheet> createState() => _ManualVerifySheetState();
}

class _ManualVerifySheetState extends State<_ManualVerifySheet> {
  final _query = TextEditingController();
  bool _loading = false;
  String? _error;
  List<Booking> _matches = [];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _query.text.trim();
    if (q.length < 2) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await AppScope.apiOf(context).call('manualVerify', {'query': q}) as Map;
      if (mounted) {
        setState(() {
          _matches = ((res['matches'] as List?) ?? const []).map((e) => Booking.fromJson(e as Map)).toList();
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _checkIn(Booking b) async {
    setState(() => _loading = true);
    try {
      final res = await AppScope.apiOf(context).call('manualVerify', {
        'query': b.bookingId,
        'bookingId': b.bookingId,
        'confirm': true,
      }) as Map;
      if (mounted) {
        Navigator.pop(context);
        await widget.onCheckedIn(res);
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
          Text(context.t('تحقق يدوي عند البوابة', 'Manual Gate Verification'),
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _query,
                  decoration: InputDecoration(
                    hintText: context.t('رقم الحجز (B-0001) أو التليفون', 'Booking ID (B-0001) or phone'),
                  ),
                  onSubmitted: (_) => _search(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: _loading ? null : _search, child: Text(context.t('بحث', 'Search'))),
            ],
          ),
          if (_loading) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: _matches.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(context.t('ابحث برقم الحجز أو رقم الهاتف', 'Search by Booking ID or phone')),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: _matches.length,
                    itemBuilder: (_, i) {
                      final b = _matches[i];
                      return ListTile(
                        title: Text('${b.name} (${b.bookingId})'),
                        subtitle: Text(
                          '${b.qty} ${b.ticketTypeLabel} • ${context.t('طاولة', 'Table')}: ${b.tableNo.isEmpty ? '-' : b.tableNo} • '
                          '${context.t('متبقي', 'Rem.')}: ${fmtMoney(b.remaining)}',
                        ),
                        trailing: b.isCancelled
                            ? Chip(label: Text(context.t('ملغي', 'Cancelled')))
                            : (b.isEntered
                                ? Chip(label: Text(context.t('دخل', 'Entered')))
                                : FilledButton(
                                    onPressed: _loading ? null : () => _checkIn(b),
                                    child: Text(context.t('دخول', 'Check In')),
                                  )),
                      );
                    },
                  ),
          ),
        ],
        ),
      ),
    );
  }
}
