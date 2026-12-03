import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const _channel = MethodChannel('com.tibarose.nye/files');

Future<String?> saveFileBytes({
  required String fileName,
  required String ext,
  required Uint8List bytes,
  required String mimeType,
}) async {
  final dir = await getApplicationDocumentsDirectory();
  final file = File('${dir.path}${Platform.pathSeparator}$fileName.$ext');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<bool> shareTicketPng({
  required Uint8List pngBytes,
  required String fileName,
  required String text,
}) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}${Platform.pathSeparator}$fileName.png');
  await file.writeAsBytes(pngBytes, flush: true);
  final res = await _channel.invokeMethod<bool>('shareImage', {
    'path': file.path,
    'text': text,
    'mimeType': 'image/png',
  });
  return res ?? false;
}
