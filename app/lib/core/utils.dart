String fmtDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String fmtMoney(num v) => v % 1 == 0 ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

/// ISO timestamp from the server -> "2026-12-31 22:15"
String fmtTs(String s) {
  if (s.isEmpty) return '';
  final parts = s.replaceFirst('T', ' ').split(':');
  return parts.length >= 2 ? parts.take(2).join(':') : s;
}

/// Egyptian local number (01xxxxxxxxx) -> international digits for wa.me
String waNumber(String phone) {
  var d = phone.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.startsWith('00')) d = d.substring(2);
  if (d.startsWith('0') && d.length == 11) d = '20${d.substring(1)}';
  return d;
}

/// Escape CSV cells against spreadsheet formula injection and RFC-4180 quoting.
String csvCell(dynamic raw) {
  var s = '${raw ?? ''}'.replaceAll('\r', ' ').replaceAll('\n', ' ');
  if (s.isNotEmpty && RegExp(r'^[=+\-@\t]').hasMatch(s)) {
    s = "'$s";
  }
  final escaped = s.replaceAll('"', '""');
  return '"$escaped"';
}
