import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

typedef FileDropDisposer = void Function();

Future<({String name, String content})?> pickEnvFile() async {
  final completer = Completer<({String name, String content})?>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = '.env,.env.*,text/plain';

  late JSFunction changeListener;
  changeListener = ((web.Event _) async {
    input.removeEventListener('change', changeListener);
    final files = input.files;
    if (files == null || files.length == 0) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final file = files.item(0);
    if (file == null) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final jsText = await file.text().toDart;
    if (!completer.isCompleted) {
      completer.complete((name: file.name, content: jsText.toDart));
    }
  }).toJS;

  input.addEventListener('change', changeListener);
  input.click();
  return completer.future;
}

FileDropDisposer registerWindowEnvDrop({
  required void Function(String fileName, String content) onFile,
  required void Function(bool dragging) onDragState,
}) {
  final onDragOver = ((web.DragEvent event) {
    event.preventDefault();
    onDragState(true);
  }).toJS;

  final onDragLeave = ((web.DragEvent event) {
    event.preventDefault();
    onDragState(false);
  }).toJS;

  final onDrop = ((web.DragEvent event) async {
    event.preventDefault();
    onDragState(false);
    final files = event.dataTransfer?.files;
    if (files == null || files.length == 0) return;
    final file = files.item(0);
    if (file == null) return;
    final jsText = await file.text().toDart;
    onFile(file.name, jsText.toDart);
  }).toJS;

  web.window.addEventListener('dragover', onDragOver);
  web.window.addEventListener('dragleave', onDragLeave);
  web.window.addEventListener('drop', onDrop);

  return () {
    web.window.removeEventListener('dragover', onDragOver);
    web.window.removeEventListener('dragleave', onDragLeave);
    web.window.removeEventListener('drop', onDrop);
  };
}
