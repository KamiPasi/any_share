import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart' hide Response;
import 'package:url_launcher/url_launcher_string.dart';
import 'package:global_repository/global_repository.dart';

import 'package:speed_share/modules/widget/icon.dart';
import 'package:speed_share/common/common.dart';
import 'package:speed_share/controllers/controllers.dart';
import 'package:speed_share/services/services.dart';
import 'package:speed_share/models/models.dart';
import 'package:speed_share/themes/app_ui.dart';
import 'package:speed_share/utils/file_util.dart' as local;
import 'package:speed_share/widgets/ui_kit.dart';
import 'received_file_actions.dart';

class FileItem extends StatefulWidget {
  /// 消息model
  final FileMessage? info;

  /// 是否是本机发送的消息
  final bool? sendByUser;

  const FileItem({
    Key? key,
    this.info,
    this.sendByUser,
  }) : super(key: key);
  @override
  State createState() => _FileItemState();
}

class _FileItemState extends State<FileItem> {
  SettingController settingController = Get.find();
  DownloadController downloadController = Get.find();

  @override
  void initState() {
    super.initState();
    // 开启自动下载，且是来自其他设备的消息
    if (!GetPlatform.isWeb && canAutoDownload()) {
      downloadController.downloadFile(url, settingController.savePath);
    }
  }

  bool canAutoDownload() {
    if (widget.sendByUser!) {
      return false;
    }
    if (downloadController.progress.containsKey(url)) return false;
    if (!settingController.enableAutoDownloadSetting.value) return false;
    final file = File(downloadController.destinationPath(url, settingController.savePath));
    return !file.existsSync() || widget.info!.fileSize != FileUtil.formatBytes(file.lengthSync());
  }

  String get url {
    final base = widget.sendByUser! ? 'http://127.0.0.1:${FileService.port}' : widget.info!.url!;
    // 消息里的路径还没有编码，文件名中的 #、% 也应该是路径的一部分。
    return Uri.parse(base).replace(pathSegments: widget.info!.filePath!.split('/')).toString();
  }

  Future<void> openImage() async {
    final path = await downloadController.downloadFile(url, settingController.savePath);
    if (mounted && path != null) await local.FileUtil.openFile(path);
  }

  Future<void> download() async {
    if (GetPlatform.isWeb) {
      Log.e('web download $url');
      await canLaunchUrlString(url) ? await launchUrlString('$url?download=true') : throw 'Could not launch $url';
      return;
    }
    if (GetPlatform.isDesktop) {
      await downloadController.downloadFile(url, settingController.savePath);
    } else {
      Directory dataDir = Directory('/sdcard/SpeedShare');
      if (!dataDir.existsSync()) {
        dataDir.createSync();
      }
      await downloadController.downloadFile(
        url,
        '/sdcard/SpeedShare',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool mine = widget.sendByUser!;
    return Row(
      mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
      children: [
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: UiBubble(
              sendByUser: mine,
              padding: const EdgeInsets.all(12),
              child: mine || GetPlatform.isWeb
                  ? body(context)
                  : GetBuilder<DownloadController>(
                      filter: (controller) => controller.getProgress(url),
                      builder: (_) => body(context),
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget body(BuildContext context) {
    final bool mine = widget.sendByUser!;
    // 展示下载进度
    final bool showProgress = !mine && !GetPlatform.isWeb;
    final path = showProgress ? downloadController.progress[url]?.path : null;
    final openOnDesktop = showProgress && GetPlatform.isDesktop;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            UiFileBadge(
              highlighted: mine,
              child: getIconByExt(
                path ?? url,
                context,
                onTap: openOnDesktop && path == null && url.isImageFile ? openImage : null,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.info!.fileName!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppUi.text, height: 1.35),
                  ),
                  const SizedBox(height: 2),
                  if (showProgress)
                    downloadStatus()
                  else
                    Text(
                      widget.info!.fileSize ?? '',
                      style: const TextStyle(fontSize: 12, color: AppUi.textSecondary),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (showProgress) downloadProgress(),
        if (!mine) ReceivedFileActions(path: path, onDownload: download, link: url),
      ],
    );
  }

  Widget downloadStatus() {
    final DownloadInfo info = downloadController.getInfo(url);
    final double progress = info.progress;
    final String size = widget.info!.fileSize ?? '';
    if (progress >= 1.0) {
      return Row(
        children: [
          const Icon(Icons.check_rounded, size: 14, color: AppUi.onlineText),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              '已下载 · $size',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppUi.onlineText),
            ),
          ),
        ],
      );
    }
    if (progress > 0) {
      return Text(
        '${FileUtil.formatBytes(info.count)} / $size · ${info.speed}/s',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: AppUi.textSecondary),
      );
    }
    return Text(
      size,
      style: const TextStyle(fontSize: 12, color: AppUi.textSecondary),
    );
  }

  Widget downloadProgress() {
    final double progress = downloadController.getProgress(url);
    if (progress <= 0 || progress >= 1.0) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: LinearProgressIndicator(
          value: progress,
          minHeight: 4,
          backgroundColor: AppUi.segment,
          color: AppUi.accent,
        ),
      ),
    );
  }
}
