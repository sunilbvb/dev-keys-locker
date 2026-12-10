import 'dart:io';

import 'package:dkl_cli/dkl_cli.dart';

Future<void> main(List<String> arguments) async {
  final runner = DklCliRunner();
  final exitCodeResult = await runner.run(arguments);
  exit(exitCodeResult);
}
