import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'package:speed_share/utils/file_util.dart';
import 'package:speed_share/widgets/ui_kit.dart';

/// 客户端下载和浏览器上传共用同一组操作。
class ReceivedFileActions extends StatelessWidget {
  const ReceivedFileActions({super.key, required this.path, required this.onDownload, this.link});

  final String? path;
  final VoidCallback onDownload;
  final String? link;

  @override
  Widget build(BuildContext context) {
    final localPath = path;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          UiButton(
            label: localPath == null ? '下载' : '打开',
            icon: localPath == null ? Icons.download_rounded : Icons.open_in_new_rounded,
            variant: UiButtonVariant.soft,
            dense: true,
            height: 34,
            onPressed: localPath == null ? onDownload : () => FileUtil.openFile(localPath),
          ),
          if (localPath != null && GetPlatform.isDesktop)
            UiButton(
              label: '在文件夹中打开',
              icon: Icons.folder_open_rounded,
              dense: true,
              height: 34,
              onPressed: () => FileUtil.showInFolder(localPath),
            ),
          if (link != null)
            UiButton(label: '复制链接', icon: Icons.link_rounded, dense: true, height: 34, onPressed: () => uiCopy(link!)),
        ],
      ),
    );
  }
}
