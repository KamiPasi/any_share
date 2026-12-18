import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart' show showToast;
import 'package:signale/signale.dart';

import 'package:speed_share/controllers/controllers.dart';

/// 一次「分享到速享」的内容，由 MainActivity 交过来，文件已经复制到了缓存目录
class SharedContent {
  const SharedContent({this.files = const [], this.text, this.failed = 0});

  /// MainActivity 交过来的是 {files: [路径...], failed: 没能复制的文件个数, text: 只分享文字时的文字}
  factory SharedContent.fromMap(Map<Object?, Object?> map) {
    final Object? files = map['files'];
    final Object? text = map['text'];
    final Object? failed = map['failed'];
    return SharedContent(
      files: [
        if (files is List)
          for (final Object? file in files)
            if (file is String) file,
      ],
      text: text is String ? text : null,
      failed: failed is int ? failed : 0,
    );
  }

  /// 复制好的文件路径
  final List<String> files;

  /// 只分享了文字（比如在浏览器里分享链接）时的文字
  final String? text;

  /// 读不出来、没能复制的文件个数
  final int failed;
}

typedef _Outcome = ({int sent, int failed});

/// 安卓上从别的应用「分享到速享」的文件和文字，按聊天窗口里发文件、发文字的流程发给在线的设备。
///
/// MainActivity 把分享进来的文件复制到缓存目录后交过来。冷启动时这边还没准备好，
/// MainActivity 先存着，等 [start] 来取；之后的分享直接交过来
class ShareIntentService {
  ShareIntentService({
    required this.sendFile,
    required this.sendText,
    required this.onlineDevices,
    required this.waitForDevice,
    required this.notify,
    this.graceUntil,
    this.channel = const MethodChannel(channelName),
  });

  /// 用应用里的聊天和设备控制器
  factory ShareIntentService.forApp() {
    final ChatController chat = Get.find();
    final DeviceController devices = Get.find();
    return ShareIntentService(
      sendFile: chat.sendFileMessageByPath,
      sendText: chat.sendTextMessage,
      onlineDevices: devices.availableDevice,
      waitForDevice: (timeout) => waitForOnlineDevice(devices, timeout),
      notify: (message) {
        showToast(message, duration: const Duration(seconds: 3));
        // 提示要等下一帧才显示，界面没在变化时不会有下一帧
        WidgetsBinding.instance.scheduleFrame();
      },
      graceUntil: DateTime.now().add(startupGrace),
    );
  }

  static const String channelName = 'send_channel';

  /// 刚启动时设备之间要过几秒才连上，这段时间里没有设备在线先不提示，见 [graceUntil]
  static const Duration startupGrace = Duration(seconds: 10);

  /// 分享的内容进了聊天室的记录，速享开着时，之后新加入、重开速享后再连进来、掉线后又连上的设备
  /// 都会收到补发（见 RoomLog）。只有 2.3.2 及以前的设备掉线后靠定时检测恢复在线时收不到
  static const String noDeviceTip = '还没有设备在线，设备连上后会自动发过去';
  static const String readFailedTip = '分享的文件读取失败，没有发出去';
  static const String nothingToSendTip = '没有可以发送的内容';
  static String partlyFailedTip(int count) => '有 $count 个文件读取失败，没有发出去';
  static String noDevicePartlyFailedTip(int count) => '$noDeviceTip；另外有 $count 个文件读取失败';

  final MethodChannel channel;

  /// 发一个文件，和聊天窗口里选择文件后发送一样
  final Future<void> Function(String path) sendFile;

  /// 发一条文字消息
  final void Function(String text) sendText;

  /// 在线的设备数
  final int Function() onlineDevices;

  /// 等到有设备在线返回 true，最多等 timeout
  final Future<bool> Function(Duration timeout) waitForDevice;

  /// 给用户的提示
  final void Function(String message) notify;

  /// 在这之前没有设备在线时，先等到这个时候再决定要不要提示。
  /// 分享的内容这时已经进了聊天记录，刚启动时连上来的设备都是第一次连上，会随聊天记录收到
  final DateTime? graceUntil;

  /// 开始接收分享，先取走 MainActivity 冷启动时攒下的。
  /// 返回时攒下的内容都已经发出（没有设备在线时进了聊天记录），没有设备在线的提示可能还在等
  Future<void> start() async {
    channel.setMethodCallHandler(_onMethodCall);
    try {
      final List<Object?> pending = await channel.invokeListMethod<Object?>('take_shares') ?? const [];
      for (final Object? share in pending) {
        if (share is Map) {
          final _Outcome outcome = await _send(SharedContent.fromMap(share));
          unawaited(_report(outcome));
        }
      }
    } catch (e, s) {
      Log.e('Take shares failed: $e\n$s');
    }
  }

  /// 发出一次分享的内容，出了问题或者没有设备在线时提示
  Future<void> handle(SharedContent share) async {
    await _report(await _send(share));
  }

  Future<Object?> _onMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'shared':
        final Object? arguments = call.arguments;
        if (arguments is Map) {
          final _Outcome outcome = await _send(SharedContent.fromMap(arguments));
          unawaited(_report(outcome));
        }
        return null;
      case 'clip_changed':
        // 手机上复制的文字自动发给其他设备：2.3.0 换新界面后就没接上，这次不恢复。
        // 直接接回去会绕过「剪贴板共享」开关，也没有防止两台设备来回发的保护
        return null;
    }
    throw MissingPluginException('$channelName has no method ${call.method}');
  }

  Future<_Outcome> _send(SharedContent share) async {
    int sent = 0;
    int failed = share.failed;
    for (final String path in share.files) {
      try {
        await sendFile(path);
        sent++;
      } catch (e, s) {
        failed++;
        Log.e('Send shared file $path failed: $e\n$s');
      }
    }
    final String? text = share.text;
    if (text != null && text.trim().isNotEmpty) {
      try {
        sendText(text);
        sent++;
      } catch (e, s) {
        failed++;
        Log.e('Send shared text failed: $e\n$s');
      }
    }
    return (sent: sent, failed: failed);
  }

  Future<void> _report(_Outcome outcome) async {
    try {
      if (outcome.sent == 0) {
        notify(outcome.failed > 0 ? readFailedTip : nothingToSendTip);
        return;
      }
      if (!await _hasOnlineDevice()) {
        notify(outcome.failed > 0 ? noDevicePartlyFailedTip(outcome.failed) : noDeviceTip);
      } else if (outcome.failed > 0) {
        notify(partlyFailedTip(outcome.failed));
      }
    } catch (e, s) {
      Log.e('Report share failed: $e\n$s');
    }
  }

  /// 有没有设备在线。还没到 [graceUntil] 就等一等：冷启动时设备要过几秒才连上
  Future<bool> _hasOnlineDevice() async {
    if (onlineDevices() > 0) {
      return true;
    }
    final DateTime? until = graceUntil;
    if (until == null) {
      return false;
    }
    final Duration remaining = until.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      return false;
    }
    return waitForDevice(remaining);
  }
}

/// 等到 [devices] 里有设备在线返回 true，最多等 [timeout]
Future<bool> waitForOnlineDevice(DeviceController devices, Duration timeout) async {
  if (devices.availableDevice() > 0) {
    return true;
  }
  final Completer<bool> online = Completer();
  // update() 会同步逐个调用监听者，不能在回调里注销，等回调返回后在 finally 里注销
  final void Function() removeListener = devices.addListener(() {
    if (!online.isCompleted && devices.availableDevice() > 0) {
      online.complete(true);
    }
  });
  final Timer timer = Timer(timeout, () {
    if (!online.isCompleted) {
      online.complete(false);
    }
  });
  try {
    return await online.future;
  } finally {
    timer.cancel();
    removeListener();
  }
}
