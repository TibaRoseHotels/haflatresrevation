import 'dart:typed_data';
import 'file_helper_stub.dart'
    if (dart.library.js_interop) 'file_helper_web.dart'
    if (dart.library.io) 'file_helper_io.dart' as impl;

Future<String?> saveFileBytes({
  required String fileName,
  required String ext,
  required Uint8List bytes,
  required String mimeType,
}) =>
    impl.saveFileBytes(fileName: fileName, ext: ext, bytes: bytes, mimeType: mimeType);

Future<bool> shareTicketPng({
  required Uint8List pngBytes,
  required String fileName,
  required String text,
}) =>
    impl.shareTicketPng(pngBytes: pngBytes, fileName: fileName, text: text);
