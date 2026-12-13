import 'dart:io';
import 'package:path/path.dart';

/// 直接独占创建文件，避免两份同名附件同时通过存在性检查，写到同一个路径。
Future<File> createReceivedFile(String savePath) async {
  final folder = dirname(savePath);
  final stem = basenameWithoutExtension(savePath);
  final ext = extension(savePath);
  await Directory(folder).create(recursive: true);
  for (var count = 0; ; count++) {
    final path = count == 0 ? savePath : join(folder, '$stem($count)$ext');
    try {
      return await File(path).create(exclusive: true);
    } on PathExistsException {
      continue;
    }
  }
}
