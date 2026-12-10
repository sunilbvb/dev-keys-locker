typedef FileDropDisposer = void Function();

Future<({String name, String content})?> pickEnvFile() async => null;

FileDropDisposer registerWindowEnvDrop({
  required void Function(String fileName, String content) onFile,
  required void Function(bool dragging) onDragState,
}) {
  return () {};
}
