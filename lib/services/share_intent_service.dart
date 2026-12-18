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
    required this.knownDevices,
    required this.waitForDevice,
    required this.notify,
    this.graceUntil,
    this.reconnectWait = defaultReconnectWait,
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
      knownDevices: () => devices.connectDevice.length,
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

  /// 有设备但都显示离线时，发之前最多等它们恢复在线这么久，原因见 [handle]。
  /// 检测每 2 秒一轮，速享回到前台时还没结束的那一轮，最多再过几秒才有结果
  static const Duration defaultReconnectWait = Duration(seconds: 5);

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

  /// 设备列表里的设备数，在线的和显示离线的都算
  final int Function() knownDevices;

  /// 等到有设备在线返回 true，最多等 timeout
  final Future<bool> Function(Duration timeout) waitForDevice;

  /// 给用户的提示
  final void Function(String message) notify;

  /// 在这之前没有设备在线时，先等到这个时候再决定要不要提示。
  /// 分享的内容这时已经进了聊天记录，刚启动时连上来的设备都是第一次连上，会随聊天记录收到
  final DateTime? graceUntil;

  /// 有设备但都显示离线时，发之前最多等它们恢复在线这么久，见 [handle]
  final Duration reconnectWait;

  /// 前面的分享都处理完的时候。分享按交过来的顺序一次一次地发，前一次还在等设备时，后一次排在后面
  Future<void> _previous = Future<void>.value();

  /// 开始接收分享，先取走 MainActivity 冷启动时攒下的。
  /// 返回时攒下的内容都已经发出（没有设备在线时进了聊天记录），没有设备在线的提示可能还在等
  Future<void> start() async {
    channel.setMethodCallHandler(_onMethodCall);
    try {
      final List<Object?> pending = await channel.invokeListMethod<Object?>('take_shares') ?? const [];
      for (final Object? share in pending) {
        if (share is Map) {
          // 刚启动时设备都还没连上来，不用等，连上来的都是第一次连上，会随聊天记录收到
          final _Outcome outcome = await _inTurn(() => _send(SharedContent.fromMap(share)));
          unawaited(_report(outcome));
        }
      }
    } catch (e, s) {
      Log.e('Take shares failed: $e\n$s');
    }
  }

  /// 发出速享开着时交过来的一次分享，出了问题或者没有设备在线时提示。
  ///
  /// 从别的应用分享过来时，速享往往在后台待了一会儿。新版本的安卓，应用退到后台几秒后系统就不让它联网
  /// （Android 16 模拟器上实测），定时检测连不上设备，把它们都标成了离线；
  /// 速享回到前台后，要等下一轮检测才知道设备其实在线。
  /// 这时直接发，内容只进聊天记录，等设备恢复在线才作为补发收到，2.3.2 及以前的设备还收不到补发。
  /// 所以有设备但都显示离线时，先等它们恢复在线（最多 [reconnectWait]）再发
  Future<void> handle(SharedContent share) async {
    await _report(await _sendLive(share));
  }

  Future<_Outcome> _sendLive(SharedContent share) {
    return _inTurn(() async {
      if (onlineDevices() == 0 && knownDevices() > 0) {
        await waitForDevice(reconnectWait);
      }
      return _send(share);
    });
  }

  /// 等前面的分享处理完再做 [task]
  Future<T> _inTurn<T>(Future<T> Function() task) {
    final Future<T> result = _previous.then((_) => task());
    // 前一次出错不影响后面的，错误由等着 result 的地方处理
    _previous = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Object?> _onMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'shared':
        final Object? arguments = call.arguments;
        if (arguments is Map) {
          final _Outcome outcome = await _sendLive(SharedContent.fromMap(arguments));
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
