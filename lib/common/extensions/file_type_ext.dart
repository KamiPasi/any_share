import 'package:path/path.dart' as p;

extension FileTypeExt on String {
  static const imageExtensions = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif', 'avif', 'tif', 'tiff', 'ico', 'svg', 'apng'];
  static const videoExtensions = ['mp4', 'm4v', 'mov', 'mkv', 'avi', 'webm', 'flv', 'wmv', 'rmvb', 'mpg', 'mpeg', '3gp'];

  String get _extension => p.extension(this).toLowerCase().replaceFirst('.', '');

  bool get isAudioFile {
    return endsWith('.mp3') || endsWith('.flac');
  }

  bool get isVideoFile {
    return videoExtensions.contains(_extension);
  }

  bool get isApkFile {
    return endsWith('.apk');
  }

  bool get isImageFile {
    return imageExtensions.contains(_extension);
  }

  bool get isDocumentFile {
    return toLowerCase().endsWith('.doc') || endsWith('.docx') || endsWith('.ppt') || endsWith('.pptx') || endsWith('.pdf') || endsWith('.xls') || endsWith('.xlsx');
  }

  bool get isTextFile {
    return toLowerCase().endsWith('.txt') || endsWith('.md');
  }

  bool get isArchiveFile {
    return endsWith('.zip') || endsWith('.7z') || endsWith('.rar');
  }

  String get fileTypeLabel {
    if (isAudioFile) return '音乐';
    if (isVideoFile) return '视频';
    if (isImageFile) return '图片';
    if (isDocumentFile) return '文档';
    if (isArchiveFile) return '压缩包';
    if (isApkFile) return '安装包';
    return '未知';
  }
}
