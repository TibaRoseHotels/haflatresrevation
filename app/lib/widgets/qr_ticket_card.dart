import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../core/config.dart';
import '../core/i18n.dart';
import '../core/models.dart';

/// Shareable ticket image. Shows logo, hotel, event, booking ref, guest name, count and table.
/// The QR payload (token) is encoded in the QR only and is never printed as text.
class QrTicketCard extends StatelessWidget {
  const QrTicketCard({super.key, required this.booking});
  final Booking booking;

  static const _gold = Color(0xFFD4AF37);
  static const _dark = Color(0xFF14110A);

  @override
  Widget build(BuildContext context) {
    final isAr = context.isAr;
    final hotel = isAr ? AppConfig.hotelNameAr : AppConfig.hotelNameEn;
    final event = isAr ? AppConfig.eventNameAr : AppConfig.eventNameEn;
    final ticketRange = '${booking.ticketFrom} - ${booking.ticketTo}';

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Directionality(
        textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
        child: Container(
          width: 340,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF2A2210), _dark],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: _gold, width: 2),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                'assets/logo.png',
                height: 68,
                errorBuilder: (_, __, ___) => const Icon(Icons.hotel, size: 54, color: _gold),
              ),
              const SizedBox(height: 8),
              Text(
                hotel,
                textAlign: TextAlign.center,
                style: const TextStyle(color: _gold, fontSize: 19, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(event, style: const TextStyle(color: Colors.white, fontSize: 16)),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                child: QrImageView(
                  data: booking.qrToken ?? '',
                  size: 210,
                  backgroundColor: Colors.white,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                booking.name,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                isAr
                    ? 'العدد: ${booking.qty}  •  ${booking.ticketTypeLabel}'
                    : 'Guests: ${booking.qty}  •  ${booking.ticketTypeLabel}',
                style: const TextStyle(color: _gold, fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                alignment: WrapAlignment.center,
                children: [
                  Text(
                    isAr ? 'حجز: ${booking.bookingId}' : 'Ref: ${booking.bookingId}',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  if (booking.tableNo.isNotEmpty)
                    Text(
                      isAr ? 'طاولة: ${booking.tableNo}' : 'Table: ${booking.tableNo}',
                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(
                      '#$ticketRange',
                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
