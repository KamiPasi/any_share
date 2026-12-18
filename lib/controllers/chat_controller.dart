import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' hide Router;
import 'package:file_selector/file_selector.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:get/get.dart' hide Response;
import 'package:global_repository/global_repository.dart';

import 'package:speed_share/common/common.dart';
import 'package:speed_share/generated/l10n.dart';
import 'package:speed_share/models/models.dart';
import 'package:speed_share/modules/message_item/message_item.dart';
import 'package:speed_share/utils/utils.dart' hide FileUtil;
import 'package:speed_share/services/services.dart';
import 'controllers.dart';

// TODO: Need Display how much device connected to the chat window's bottom
class ChatController extends GetxController with WidgetsBindingObserver {
  // 列表的滑动控制器
  // scroll view controller
  ScrollController scrollController = ScrollController();
  late final DeviceController deviceController = Get.find();
  late final SettingController settingController = Get.find();

  // TODO: Bad code
  Map<String?, int> dirItemMap = {};
  Map<String?, DirMessage> dirMsgMap = {};
  List<Map<String, dynamic>> cache = [];
  Map<String, XFile> webFileSendCache = {};

  /// 聊天室的消息记录：本机发的消息，加上别的设备发来的文字和文件。
  /// 设备新加入、重开后再连进来、掉线后又连上时补发给它，见 [RoomLog]
  final List<Map<String, dynamic>> messageCache = [];
  late final RoomLog roomLog = RoomLog(messageCache);
  // 给网页端用的，浏览器轮询 /message 从这里取
  final WebMessageHub webHub = WebMessageHub();
  // 输入框用到的焦点
  List<Widget?> backup = [];

  // 用来展示的消息列表
  // message list for display
  // TODO: Convert to List<Widget>
  List<Widget?> messageItems = [];

  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    ChatService.messageHandler = receiveMessage;
    if (GetPlatform.isWeb) {
      // Broswer do not have message server, so we need to simulate the message server by polling
      String urlPrefix = url;
      // remove end slash
      if (urlPrefix.endsWith('/')) {
        urlPrefix = urlPrefix.substring(0, urlPrefix.length - 1);
      }
      // if (!kReleaseMode) {
      //   urlPrefix = 'http://127.0.0.1:12000';
      // }
      Uri uri = Uri.parse(urlPrefix);
      int port = uri.port;
      Device device = Device(
        deviceController.uniqueKey,
        deviceName: deviceController.deviceName,
        deviceType: deviceController.deviceType,
        url: 'http://${uri.host}',
        messagePort: port,
      );
      deviceController.onDeviceConnect(device);
      sendJoinMessageByUrl('http://${uri.host}:$port');
      update();
      Timer.periodic(const Duration(milliseconds: 300), (timer) async {
        try {
          String webUrl = '$urlPrefix${ServerRoutes.message}';
          Response res = await Dio().get(webUrl);
          Map<String, dynamic> data = jsonDecode(res.data);
          MessageBaseInfo info = MessageBaseInfo.resolveMessage(data);
          handleMessage(info, messageItems);
        } catch (_) {}
      });
      return;
    }
  }

  // 通知web浏览器开始上传文件
  // Notify web browser to start upload file
  // TODO: Test on v2.4
  Future<void> notifyBrowserUploadFile(String? hash) async {
    final NotifyMessage notifyMessage = NotifyMessage(
      hash: hash,
      addrs: deviceController.addrs,
      // 浏览器把文件传到聊天服务的 /file_upload，端口要用聊天服务的，不是文件服务的
      port: ChatService.port,
    );
    webHub.notify(notifyMessage.toJson());
  }

  // TODO: Reimplement this
  Future<void> uploadFileForWeb(XFile xFile, String urlPrefix) async {
    try {
      String base64Name = base64Encode(utf8.encode(xFile.name));
      Log.w(base64Name);
      Response response2 = await Dio().post(
        '$urlPrefix${ServerRoutes.uploadFile}',
        data: xFile.openRead(),
        onSendProgress: (count, total) {
          Log.v('count:$count total:$total pro:${count / total}');
        },
        options: Options(headers: {Headers.contentLengthHeader: await xFile.length(), HttpHeaders.contentTypeHeader: ContentType.binary.toString(), 'filename': base64Name, 'blob': xFile.path}),
      );
      Log.w(response2);
    } catch (e) {
      Log.e('Upload file error : $e');
    }
  }

  /// 收到别的设备或浏览器发来的消息
  Future<void> receiveMessage(Map<String, dynamic> data) async {
    Log.i('handleMessage :$data');
    MessageBaseInfo info = MessageBaseInfo.resolveMessage(data);
    final ReceivedMessage received = roomLog.receive(data, deviceController.uniqueKey);
    if (received == ReceivedMessage.duplicate) {
      return;
    }
    if (received == ReceivedMessage.mine) {
      _showRestoredMessage(info, data);
      return;
    }
    // 浏览器发来的消息也记进网页端的消息里，刷新网页、换个浏览器都还能看到。
    // 存原始数据，网页端用里面的 msgId 去重
    if (info.deviceType == DeviceType.browser && info is! JoinMessage) {
      webHub.add(data);
    }
    // 补发的历史消息一来就是一串，不振动
    await handleMessage(
      info,
      messageItems,
      quiet: data['history'] == true,
      onDropped: () => roomLog.forget(data),
    );
  }

  /// 本机重开前自己发的消息，别的设备补发回来了，照自己发的样子显示
  void _showRestoredMessage(MessageBaseInfo info, Map<String, dynamic> data) {
    final Widget? item = MessageItemFactory.getMessageItem(info, true);
    if (item == null) {
      return;
    }
    webHub.add(data);
    messageItems.add(item);
    scrollController.scrollToEnd();
    update();
  }

  void sendMessage(MessageBaseInfo info) {
    info.deviceType = deviceController.deviceType;
    info.deviceId = deviceController.uniqueKey;
    final Map<String, dynamic> message = roomLog.send(info.toJson());
    webHub.add(message);
    deviceController.sendToAll(message);
  }

  // 发送文本消息
  // Send text message
  void sendTextMessage(String content) {
    TextMessage info = TextMessage(content: content, deviceName: deviceController.deviceName);
    sendMessage(info);
    messageItems.add(MessageItemFactory.getMessageItem(info, true));
    scrollController.scrollToEnd();
    update();
  }

  // 基于一个文件路径发送消息
  // send a file message base file path
  // TODO: 如果是一次性发出多个文件，消息列表没必要全分隔开
  Future<void> sendFileMessageByPath(String filePath) async {
    final size = await File(filePath).length();
    final route = await FileService.addFile(filePath);
    final FileMessage sendFileInfo = FileMessage(
      // 沿用未编码的消息格式，路径与文件服务实际注册的路由保持一致。
      filePath: '/${Uri.decodeComponent(route)}',
      fileName: p.basename(filePath),
      fileSize: FileUtil.formatBytes(size),
      addrs: deviceController.addrs,
      port: FileService.port,
      deviceName: deviceController.deviceName,
    );
    // 发送消息
    sendMessage(sendFileInfo);
    // 将消息添加到本地列表
    messageItems.add(MessageItemFactory.getMessageItem(sendFileInfo, true));
    scrollController.scrollToEnd();
    update();
  }

  Future<void> sendFileMessageByXFiles(List<XFile> files) async {
    if (GetPlatform.isWeb) {
      for (XFile xFile in files) {
        Log.w('-' * 10);
        Log.w('xFile.path -> ${xFile.path}');
        Log.w('xFile.name -> ${xFile.name}');
        Log.w('xFile.length -> ${await xFile.length()}');
        Log.w('-' * 10);
        String hash = shortHash(xFile);
        webFileSendCache[hash] = xFile;
        final BrowserFileMessage sendFileInfo = BrowserFileMessage(
          // 用来客户端显示
          fileName: xFile.name,
          hash: hash,
          fileSize: FileUtil.formatBytes(await xFile.length()),
          deviceName: deviceController.deviceName,
          blob: xFile.path,
        );
        // 发送消息
        // socket.send(sendFileInfo.toString());
        sendMessage(sendFileInfo);
        // 将消息添加到本地列表
        messageItems.add(MessageItemFactory.getMessageItem(sendFileInfo, true));
        scrollController.scrollToEnd();
        update();
      }
    } else {
      for (XFile xFile in files) {
        await sendFileMessageByPath(xFile.path);
      }
    }
  }

  Future<void> sendDirMessageByPath(String dirPath) async {
    Directory dir = Directory(dirPath);
    String dirName = p.basename(dirPath);
    DirMessage dirMessage = DirMessage(
      dirName: dirName,
      fullSize: 0,
      deviceName: deviceController.deviceName,
      addrs: deviceController.addrs,
      port: FileService.port,
    );
    // 发送消息
    sendMessage(dirMessage);
    // 将消息添加到本地列表
    messageItems.add(MessageItemFactory.getMessageItem(dirMessage, true));
    scrollController.scrollToEnd();
    update();
    // TODO 这个功能难用
    // 传相同的文件，得到的文件大小是不一样的
    dir.list(recursive: true).listen((event) async {
      FileSystemEntity entity = event;
      String suffix = '';
      int size = 0;
      if (entity is Directory) {
        suffix = '/';
      } else if (entity is File) {
        size = await entity.length();
        FileService.addFile(entity.path);
      }
      DirPartMessage dirPartMessage = DirPartMessage(path: event.path + suffix, size: size, partOf: dirName);
      sendMessage(dirPartMessage);
      // Log.i(dirPartMessage);
    });
  }

  /// 给 [url] 发连接消息。[reply] 表示这是对别的设备连接消息的回复，对方收到后不会再回
  Future<void> sendJoinMessageByUrl(String url, {bool reply = false}) async {
    Log.i('sendJoinMessage : $url reply:$reply');
    JoinMessage message = JoinMessage();
    message.deviceName = deviceController.deviceName;
    message.deviceId = deviceController.uniqueKey;
    message.addrs = deviceController.addrs;
    message.deviceType = deviceController.deviceType;
    message.filePort = FileService.port;
    message.messagePort = ChatService.port;
    message.sessionId = deviceController.sessionId;
    message.reply = reply;
    bool allFail = true;
    try {
      Response res = await DioClient.post(
        '$url/',
        data: message.toJson(),
      );
      Log.i('sendJoinMessage result : ${res.data}');
      allFail = false;
    } on DioException catch (_) {}
    if (allFail) {
      Log.e('sendJoinMessage all fail');
    }
  }

  /// 把 [messages]（不传就是全部记录）按顺序补发给 [device]。补发的消息带上 history 标记，
  /// 对方收到不振动
  Future<void> sendHistoryMessages(Device device, [List<Map<String, dynamic>>? messages]) async {
    // 一条发完再发下一条，对方按原来的顺序显示
    for (Map<String, dynamic> data in messages ?? List.of(messageCache)) {
      // 对方连不上就停下，免得每条都白等一遍超时。没发完的，下次检测到它在线时重新补发
      if (!await deviceController.send({...data, 'history': true}, device)) {
        break;
      }
    }
  }

  /// 把聊天室的记录补发给 [device]。新版本的设备（连接消息带 sessionId）能按 msgId 去重，补发全部记录；
  /// 旧版本只补发本机自己发的。要补发的消息在调用时就取好，之后新发的消息走 sendToAll
  Future<void> replayHistory(Device device) {
    return sendHistoryMessages(device, roomLog.replay(full: device.sessionId != null, myId: deviceController.uniqueKey));
  }

  /// 处理收到的消息。[quiet] 为 true 时不振动，补发的历史消息用；
  /// 文件的发送者连不上、消息没显示出来时调用 [onDropped]
  Future<void> handleMessage(
    MessageBaseInfo info,
    List<Widget?> children, {
    bool quiet = false,
    VoidCallback? onDropped,
  }) async {
    if (info.deviceId == deviceController.uniqueKey) {
      return;
    }
    Log.i('CHatMessage:');
    prettyPrintJson(info.toJson());
    switch (info.runtimeType) {
      // 剪切板消息
      case ClipboardMessage:
        if (!settingController.clipboardShareSetting.value) {
          return;
        }
        ClipboardMessage clipboardMessage = info as ClipboardMessage;
        Clipboard.setData(ClipboardData(text: clipboardMessage.content ?? ''));
        // TODO: 需要重新实现剪切板重复复制的问题
        showToast('${clipboardMessage.deviceName}的剪切板已复制');
        break;
      // 设备加入消息
      case JoinMessage:
        JoinMessage joinMessage = info as JoinMessage;
        // 浏览器连不回去，它在不在线看它有没有来取消息（DeviceController.onBrowserPoll）
        if (info.deviceType == DeviceType.browser || info.deviceId == null) {
          return;
        }
        Log.i('current uniqueKey -> ${deviceController.uniqueKey}');
        // 这个不带端口，主要是为了筛选IP
        String? urlPrefix = await getCorrectUrlWithAddressAndPort(joinMessage.addrs ?? [], joinMessage.messagePort);
        Log.i('计算结果:$urlPrefix');
        if (urlPrefix == null) {
          return;
        }
        final JoinRegistration registration = deviceController.registerJoin(joinMessage, urlPrefix);
        // 新加入、重开过的设备补发记录；新版本的设备掉线后又连进来（没重开）也补发，
        // 掉线期间的消息它没收到，重复的它会按 msgId 去掉。
        // 要补发的消息和登记同时取好，中间不能 await：登记之后新发的消息会经 sendToAll 直接发给它，
        // 晚一步取的话，这些消息又会被补发一遍，对方收到两条
        final bool full = joinMessage.sessionId != null;
        final List<Map<String, dynamic>>? history = registration.needsHistory || (full && registration.wasOffline)
            ? roomLog.replay(full: full, myId: deviceController.uniqueKey)
            : null;
        // 对方发来的不是回复（它刚启动、刚发现本机，或者手动连过来），都要回一条，它才会把本机加进设备列表。
        // 以前只在本机觉得还没回过时才回：对方重启得快，或者重启前的端口还被占着，本机察觉不到，
        // 就再也不回了，对方一直连不上
        if (joinMessage.reply != true) {
          await sendJoinMessageByUrl('$urlPrefix:${joinMessage.messagePort}', reply: true);
        }
        // 先回连接消息再补发，对方先知道本机是谁
        if (history != null) {
          await sendHistoryMessages(registration.device, history);
        }
        return;
      case FileMessage:
        FileMessage fileMessage = info as FileMessage;
        // 文件消息，需要先计算出正确的下载地址
        // File Message need to calculate the correct download url first
        // 对方刚连上时补发的文件消息可能比它的连接消息先处理完，这时列表里还没有对方，就直接探测消息里的地址
        final int index = deviceController.connectDevice.indexWhere((element) => element.id == fileMessage.deviceId);
        String? urlPrefix = index >= 0 ? deviceController.connectDevice[index].url : null;
        urlPrefix ??= await getCorrectUrlWithAddressAndPort(fileMessage.addrs ?? [], fileMessage.port);
        if (urlPrefix == null) {
          Log.w('No reachable address for file message ${fileMessage.fileName}');
          onDropped?.call();
          return;
        }
        fileMessage.url = '$urlPrefix:${fileMessage.port}';
        Log.i('fileMessage url -> ${fileMessage.url}');
        break;
      case DirMessage:
        // TODO: Reimplement this, the current implementation is too hacky
        DirMessage dirMessage = info as DirMessage;
        // 保存文件夹消息所在的index
        dirItemMap[dirMessage.dirName] = children.length;
        dirMsgMap[dirMessage.dirName] = info;
        String? url = await getCorrectUrlWithAddressAndPort(dirMessage.addrs!, dirMessage.port);
        dirMessage.urlPrifix = '$url:${dirMessage.port}';
        Log.w('dirItemMap -> $dirItemMap');
        break;
      case DirPartMessage:
        DirPartMessage dirPartMessage = info as DirPartMessage;
        if (dirPartMessage.stat == 'complete') {
          Log.i('完成发送');
          dirMsgMap[dirPartMessage.partOf]!.canDownload = true;
          children[dirItemMap[dirPartMessage.partOf]!] = MessageItemFactory.getMessageItem(dirMsgMap[dirPartMessage.partOf], false);
          update();
        } else {
          // 下面这行是不断重置文件夹的大小
          dirMsgMap[dirPartMessage.partOf]!.fullSize = dirMsgMap[dirPartMessage.partOf]!.fullSize! + (dirPartMessage.size ?? 0);
          dirMsgMap[dirPartMessage.partOf]!.paths!.add(dirPartMessage.path);
          children[dirItemMap[dirPartMessage.partOf]!] = MessageItemFactory.getMessageItem(dirMsgMap[dirPartMessage.partOf], false);
          update();
        }
        return;
      case NotifyMessage:
        NotifyMessage notifyMessage = info as NotifyMessage;
        if (GetPlatform.isWeb) {
          if (webFileSendCache.containsKey(notifyMessage.hash)) {
            Log.e(info);
            String? url = await getCorrectUrlWithAddressAndPort(notifyMessage.addrs!, notifyMessage.port);
            Log.d('uploadFileForWeb url -> $url:${notifyMessage.port}');
            if (url != null) {
              uploadFileForWeb(webFileSendCache[notifyMessage.hash]!, '$url:${notifyMessage.port}');
            } else {
              showToast(l10n.noIPFound);
            }
          }
        }
        return;
      default:
    }
    // 往聊天列表中添加一条消息
    Widget? item = MessageItemFactory.getMessageItem(info, false);
    Log.w(info);
    if (item != null) {
      children.add(item);
      // 自动滑动，振动，更新UI
      scrollController.scrollToEnd();
      if (!quiet) {
        vibrate();
      }
      update();
    }
  }

  // TODO: Reimplement this
  void restoreList() {
    backup.clear();
    update();
  }

  // TODO: reimplement this
  void changeListToDevice(Device device) {
    backup.clear();
    for (Map map in cache) {
      MessageBaseInfo? info = MessageBaseInfo.resolveMessage(map as Map<String, dynamic>);
      if (info is JoinMessage) {
        continue;
      }
      if (info.deviceType == device.deviceType) {
        handleMessage(info, backup);
      }
    }
  }

  @override
  void onClose() {
    Log.e('chat controller dispose');
    scrollController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    switch (state) {
      case AppLifecycleState.resumed:
        // 刷新本地ip列表
        Get.find<LanAddressController>().refreshAddresses();
        deviceController.addrs = await DeviceController.localAddress();
        break;
      default:
    }
    // Log.v('didChangeAppLifecycleState : $state');
  }
}

void prettyPrintJson(Object? json) {
  const encoder = JsonEncoder.withIndent('  ');
  Log.i(encoder.convert(json));
}

Future<String?> ping(String url) async {
  Completer<String?> lock = Completer();
  CancelToken cancelToken = CancelToken();
  Response response;
  Future.delayed(const Duration(milliseconds: 3000), () {
    if (!lock.isCompleted) {
      cancelToken.cancel();
    }
  });
  try {
    response = await DioClient.get(
      '$url${ServerRoutes.ping}',
      cancelToken: cancelToken,
    );
    if (!lock.isCompleted) {
      lock.complete(response.data);
    }
    Log.i('$url${ServerRoutes.ping} response ${response.data}');
  } catch (e) {
    if (!lock.isCompleted) {
      lock.complete(null);
    }
  }
  return await lock.future;
}

// Get correct url with address list and port, if no url is correct, return null
// 得到正确的url地址，拿到地址列表和端口，如果没有正确的 url，返回 null
Future<String?> getCorrectUrlWithAddressAndPort(
  List<String?> addresses,
  int? port,
) async {
  for (String? address in addresses) {
    String? token = await ping('http://$address:$port');
    if (token != null) {
      return 'http://$address';
    }
  }
  return null;
}
