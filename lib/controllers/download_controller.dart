import 'dart:async';

import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart';
import 'package:path/path.dart';

import 'package:speed_share/common/common.dart';
import 'package:speed_share/services/dio_service.dart';
import 'package:speed_share/utils/utils.dart' hide FileUtil;
import 'controllers.dart';

class DownloadInfo {
  double progress = 0;
  String? speed = '0';
  int count = 0;

  /// 只在文件写入完成后记录，包含分类目录和同名文件的实际后缀。
  String? path;
}

// TODO:Compare with file_manager's DonwloadController
class DownloadController extends GetxController {
  /// key是url，value是进度
  Map<String?, DownloadInfo> progress = {};
  final Map<String, Future<String?>> _pending = {};
  SettingController settingController = Get.find();

  double getProgress(String? url) => progress[url]?.progress ?? 0;

  DownloadInfo getInfo(String? url) => progress[url] ?? DownloadInfo();

  // 计算网速
  Future<Timer> computeNetSpeed(DownloadInfo info) async {
    int tmpCount = 0;
    // todo 没释放
    Timer timer;
    timer = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      int diff = info.count - tmpCount;
      tmpCount = info.count;
      // Log.e('diff -> $diff');
      // 乘以2是因为半秒测的一次
      info.speed = FileUtil.formatBytes(diff * 2);
      Log.e('网速 -> ${info.speed}');
    });
    return timer;
  }

  // 点击图片时复用已完成或正在进行的下载，避免和自动下载重复写入。
  Future<String?> downloadFile(String url, String? dir) {
    final path = progress[url]?.path;
    if (path != null) return Future.value(path);
    return _pending.putIfAbsent(url, () => _download(url, dir));
  }

  Future<String?> _download(String url, String? dir) async {
    final info = DownloadInfo();
    progress[url] = info;
    final timer = await computeNetSpeed(info);
    try {
      final destination = destinationPath(url, dir);
      late final String savePath;
      await DioClient.download(
        '$url?download=true',
        // 收到成功响应再创建文件，网络请求失败时不会留下空文件。
        (_) async {
          savePath = (await createReceivedFile(destination)).path;
          return savePath;
        },
        onReceiveProgress: (count, total) {
          info.count = count;
          if (total > 0) info.progress = (count / total).clamp(0.0, 0.99);
          update();
        },
      );
      info.path = savePath;
      info.progress = 1.0;
      return savePath;
    } catch (e) {
      progress.remove(url);
      showToast(e.toString());
      return null;
    } finally {
      _pending.remove(url);
      timer.cancel();
      update();
    }
  }

  String destinationPath(String url, String? dir) {
    if (dir == null || dir.isEmpty) throw StateError('请先设置下载目录');
    final name = Uri.parse(url).pathSegments.last;
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/') || name.contains('\\') || isAbsolute(name)) {
      throw const FormatException('无效的文件名');
    }
    final folder = settingController.enableFileClassify ? join(dir, name.fileTypeLabel) : dir;
    return join(folder, name);
  }
}
