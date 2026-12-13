import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart' hide FileUtil;

import 'package:speed_share/common/assets.dart';
import 'package:speed_share/common/config.dart';
import 'package:speed_share/common/extensions/file_type_ext.dart';
import 'package:speed_share/utils/file_util.dart';

Widget getIconByExt(String path, BuildContext context, {VoidCallback? onTap}) {
  final $ = context.$;
  Widget? child;

  if (path.isVideoFile) {
    child = SvgPicture.asset(
      SvgAssets.video,
      width: $(36),
      height: $(36),
      package: Config.package,
    );
  } else if (path.isDocumentFile) {
    child = SvgPicture.asset(
      SvgAssets.doc,
      width: $(36),
      height: $(36),
      package: Config.package,
    );
  } else if (path.isArchiveFile) {
    child = SvgPicture.asset(
      SvgAssets.zip,
      width: $(36),
      height: $(36),
      package: Config.package,
    );
  } else if (path.isAudioFile) {
    child = SvgPicture.asset(
      SvgAssets.audio,
      width: $(36),
      height: $(36),
      package: Config.package,
    );
  } else if (path.isApkFile) {
    if (GetPlatform.isDesktop) {
      return const Icon(Icons.adb);
    }
    // TODO: Reimplement me, get icon from apk file
    // String filePath = Uri.parse(path).path;
    // child = Image.network(
    //   'http://127.0.0.1:${(AppChannel()).getPort()}/icon?path=$filePath',
    //   gaplessPlayback: true,
    //   width: $(36),
    //   height: $(36),
    //   fit: BoxFit.cover,
    //   errorBuilder: (_, __, ___) {
    //     return const SizedBox();
    //   },
    // );
  } else if (path.isImageFile) {
    return Hero(
      tag: path,
      child: GestureDetector(
        onTap: onTap ?? () => FileUtil.openFile(path),
        child: Image(
          image: ResizeImage(
            path.startsWith('http') ? NetworkImage(path) : FileImage(File(path)),
            width: 100,
          ),
          width: $(36),
          height: $(36),
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Icon(Icons.image_outlined, size: $(36)),
        ),
      ),
    );
  }

  child ??= SvgPicture.asset(
    SvgAssets.file,
    width: $(36),
    height: $(36),
    package: Config.package,
  );
  return GestureDetector(
    onTap: onTap ?? () => FileUtil.openFile(path),
    child: child,
  );
}
