import 'package:flutter/material.dart';
import '../core/i18n.dart';
import '../core/models.dart';

class CapacityCard extends StatelessWidget {
  const CapacityCard({
    super.key,
    required this.capacity,
    this.loading = false,
    this.error,
    this.onRefresh,
  });

  final CapacitySummary? capacity;
  final bool loading;
  final String? error;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cap = capacity;
    final pct = cap == null ? 0.0 : (cap.occupancyPercent / 100).clamp(0.0, 1.0);
    final barColor = pct >= 0.9 ? Colors.red.shade700 : (pct >= 0.7 ? Colors.orange.shade700 : Colors.green.shade700);

    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.event_seat, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.t('سعة الحفل الإجمالية', 'Total Event Capacity'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                if (loading)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                else if (onRefresh != null)
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 20),
                    tooltip: context.t('تحديث السعة', 'Refresh capacity'),
                    onPressed: onRefresh,
                  ),
              ],
            ),
            if (error != null && cap == null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(error!, style: TextStyle(color: cs.error)),
              )
            else if (cap != null) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: pct,
                  minHeight: 12,
                  backgroundColor: cs.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation<Color>(barColor),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceAround,
                children: [
                  _metric(context, context.t('السعة الكلية', 'Max Capacity'), '${cap.maxCapacity}', cs.onSurface),
                  _metric(context, context.t('المحجوز', 'Booked'), '${cap.totalBooked}', cs.primary),
                  _metric(
                    context,
                    context.t('المتبقي', 'Remaining'),
                    '${cap.remainingCapacity}',
                    cap.remainingCapacity == 0 ? Colors.red.shade700 : Colors.green.shade700,
                  ),
                  _metric(context, context.t('نسبة الإشغال', 'Occupancy'), '${cap.occupancyPercent.toStringAsFixed(1)}%', barColor),
                ],
              ),
              if (cap.byType.isNotEmpty) ...[
                const Divider(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: cap.byType
                      .map((t) => Chip(
                            avatar: const Icon(Icons.confirmation_number, size: 16),
                            label: Text('${t.label}: ${t.booked}'),
                          ))
                      .toList(),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _metric(BuildContext context, String label, String val, Color color) => Container(
        constraints: const BoxConstraints(minWidth: 96),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        ),
        child: Column(
          children: [
            Text(val, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold, color: color)),
            const SizedBox(height: 2),
            Text(label, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      );
}
