import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart' show showToast;
import 'package:open_file/open_file.dart';
import 'package:path/path.dart' as p;
import 'package:signale/signale.dart';
import 'package:file_manager/file_manager.dart' as file_manager;
import 'package:url_launcher/url_launcher.dart';

import 'package:speed_share/modules/preview/image_preview.dart';
import 'package:speed_share/modules/preview/video_preview.dart';
import 'package:speed_share/common/extensions/file_type_ext.dart';

class FileUtil {
  static Future<void> openFile(String path) async {
    if (GetPlatform.isDesktop && p.isAbsolute(path)) {
      await _openLocal(path);
    } else if (path.isImageFile) {
      Get.to(
        () => PreviewImage(
          path: path,
          tag: path,
        ),
      );
    } else if (path.isVideoFile) {
      Get.to(
        () => VideoPreview(
          url: path,
        ),
      );
    } else {
      await OpenFile.open(path);
    }
  }

  static Future<void> showInFolder(String path) => _openLocal(path, reveal: true);

  static Future<void> _openLocal(String path, {bool reveal = false}) async {
    final file = File(p.normalize(path));
    try {
      if (!await file.exists()) {
        showToast('文件已移动或删除');
        return;
      }
      if (reveal && Platform.isWindows) {
        await Process.start('explorer.exe', ['/select,', file.path], mode: ProcessStartMode.detached);
        return;
      }
      if (reveal && Platform.isMacOS) {
        final result = await Process.run('/usr/bin/open', ['-R', file.path]);
        if (result.exitCode == 0) return;
      }
      if (reveal) {
        if (await launchUrl(file.parent.uri, mode: LaunchMode.externalApplication)) return;
      } else {
        final result = await OpenFile.open(file.path);
        if (result.type == ResultType.done) return;
      }
    } catch (e) {
      Log.e('打开文件或文件夹失败：$e');
    }
    showToast(reveal ? '无法打开文件所在的文件夹' : '无法打开文件，请检查系统默认应用');
  }
}

/// 选择文件路径
Future<List<String?>> getFilesPathsForAndroid(bool useSystemPicker) async {
  List<String> filePaths = [];
  if (!useSystemPicker) {
    filePaths = (await file_manager.FileManager.selectFile());
  } else {
    // java.lang.OutOfMemoryError: Failed to allocate a 1073741840 byte allocation with 12582912 free bytes and 252MB until OOM, target footprint 16184304, growth limit 268435456
    // at dev.flutter.packages.file_selector_android.FileSelectorApiImpl.toFileResponse(FileSelectorApiImpl.java:352)
    // at dev.flutter.packages.file_selector_android.FileSelectorApiImpl$2.onResult(FileSelectorApiImpl.java:181)
    // at dev.flutter.packages.file_selector_android.FileSelectorApiImpl$4.onActivityResult(FileSelectorApiImpl.java:306)
    // final List<XFile> files = await openFiles();
    // return files.map((e) => e.path).toList();
    FilePickerResult? result = await FilePicker.pickFiles(
      allowMultiple: true,
      onFileLoading: (p0) {
        Log.i('file picker loading -> $p0');
      },
    );

    if (result != null) {
      filePaths = result.paths.map((e) => e!).toList();
    } else {
      // User canceled the picker
    }
  }
  return filePaths;
}
