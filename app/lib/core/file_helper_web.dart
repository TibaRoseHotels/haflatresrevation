import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

Future<String?> saveFileBytes({
  required String fileName,
  required String ext,
  required Uint8List bytes,
  required String mimeType,
}) async {
  final fullName = '$fileName.$ext';
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mimeType));
  final url = web.URL.createObjectURL(blob);
  final anchor = web.document.createElement('a') as web.HTMLAnchorElement
    ..href = url
    ..download = fullName
    ..style.display = 'none';
  web.document.body?.appendChild(anchor);
  anchor.click();
  anchor.remove();
  web.URL.revokeObjectURL(url);
  return fullName;
}

Future<bool> shareTicketPng({
  required Uint8List pngBytes,
  required String fileName,
  required String text,
}) async {
  await saveFileBytes(fileName: fileName, ext: 'png', bytes: pngBytes, mimeType: 'image/png');
  return true;
}
