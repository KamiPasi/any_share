import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:get/get.dart' hide Response;
import 'package:global_repository/global_repository.dart';

import 'package:speed_share/common/common.dart';
import 'package:speed_share/controllers/controllers.dart';
import 'package:speed_share/models/history.dart';
import 'package:speed_share/models/join_message.dart';
import 'package:speed_share/services/dio_service.dart';
import 'package:speed_share/utils/lan_address.dart';

// 用于管理设备连接的类
class DeviceController extends GetxController {
  DeviceController() {
    // return;
    // TODO
    if (GetPlatform.isWeb) {
      return;
    }
    // Log.i(RuntimeEnvir.filesPath);
    // Directory(RuntimeEnvir.filesPath).list().forEach((element) {
    //   Log.i(element);
    // });
    if (File(historyPath).existsSync()) {
      // 如果文件存在的话
      historys = HistoryMessages.fromJson(json.decode(File(historyPath).readAsStringSync()));
      JsonEncoder encoder = const JsonEncoder.withIndent('  ');
      String prettyprint = encoder.convert(historys);
      Log.i('history cache $prettyprint');
      historys.datas!.removeWhere((element) => element.url!.contains('null'));
      syncHistoryToLocal();
      List<HistoryMessage> newHistorys = [];
      // for (History history in historys.datas!) {
      //   History exist=newHistorys.firstWhere((element) => element.url=)
      // }
      // 向历史连接的设备发送连接消息
      Future.delayed(const Duration(milliseconds: 2000), () {
        historys.datas!.forEach(
          ((element) {
            // TODO
            chatController.sendJoinMessageByUrl(element.url!);
          }),
        );
      });
    }
    checkConnectStat();
    // TODO 开启定时器
    // 检测链接设备是否互通
  }

  late final ChatController chatController = Get.find();

  String deviceName = '';
  String uniqueKey = '';
  late final DeviceType deviceType;
  late List<String> addrs;

  /// 本次启动的标识，每次启动都不一样，放在连接消息里。别的设备看到它变了，就知道本机重启过、
  /// 之前的消息都没了，会把它们发过的消息补发过来
  final String sessionId = _newSessionId();

  static String _newSessionId() {
    final int random = Random().nextInt(0x7fffffff);
    return '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${random.toRadixString(36)}';
  }

  Future<void> init() async {
    uniqueKey = await UniqueUtil.getUniqueKey();
    deviceName = await UniqueUtil.getDevicesId();
    Log.v('deviceId -> $deviceName', 'DeviceService');
    Log.v('uniqueKey -> $uniqueKey', 'DeviceService');
    if (GetPlatform.isAndroid) {
      deviceType = DeviceType.android;
    } else if (GetPlatform.isIOS) {
      deviceType = DeviceType.ios;
    } else if (GetPlatform.isMacOS) {
      deviceType = DeviceType.mac;
    } else if (GetPlatform.isWindows) {
      deviceType = DeviceType.windows;
    } else if (GetPlatform.isLinux) {
      deviceType = DeviceType.linux;
    } else {
      deviceType = DeviceType.unknown;
    }
    addrs = await localAddress();
  }

  /// 发给其他设备的本机地址列表。对方会按顺序逐个探测，连不上的地址每个要等几秒，
  /// 所以局域网 IPv4 地址排在前面，用户在二维码里选的那个排第一
  static Future<List<String>> localAddress() async {
    final List<LanAddress> lan = await lanAddresses();
    final int preferred = preferredLanAddressIndex(lan);
    List<String> address = [
      if (preferred >= 0) lan[preferred].ip,
      for (int i = 0; i < lan.length; i++)
        if (i != preferred) lan[i].ip,
    ];
    final List<NetworkInterface> interfaces = await NetworkInterface.list(type: InternetAddressType.any);
    for (final NetworkInterface netInterface in interfaces) {
      for (final InternetAddress netAddress in netInterface.addresses) {
        if (!address.contains(netAddress.address)) {
          address.add(netAddress.address);
        }
      }
    }
    return address;
  }

  /// 浏览器多久没来取消息就算离线、多久之后从列表里去掉
  static const Duration browserOfflineAfter = Duration(seconds: 10);
  static const Duration browserRemoveAfter = Duration(minutes: 2);

  /// 检测设备在不在线时，连接最多等多久，连不上就算离线，见 [probeChatServer]
  @visibleForTesting
  Duration connectTimeout = const Duration(seconds: 5);

  /// 连上之后最多等多久回应，等不到就不改在线状态，下一轮再试。手机上的速享在后台被冻结时，
  /// 每次检测的连接都会排在它的队列里，等久一点少占几个位置
  @visibleForTesting
  Duration responseTimeout = const Duration(seconds: 30);

  /// 正在 ping 的设备。上一次还没结果就不再发，免得每 2 秒堆一个请求
  final Set<Device> _pinging = {};

  /// 有消息没送到的设备，下次检测到它在线时补发记录，见 [send]
  final Set<Device> _missed = {};

  /// 正在补发记录的设备，同一台设备同时只补发一份
  final Set<Device> _replaying = {};

  void checkConnectStat() {
    Timer.periodic(const Duration(seconds: 2), (timer) {
      // 期间可能有设备加进来或者被删掉，所以遍历一份拷贝
      for (Device device in List.of(connectDevice)) {
        if (device.deviceType == DeviceType.browser) {
          // 浏览器没有服务器可以 ping，按它最近一次来取消息的时间算在不在线
          final Duration idle = DateTime.now().difference(device.lastSeen ?? DateTime(2000));
          if (idle > browserRemoveAfter) {
            connectDevice.remove(device);
            update();
          } else if (device.isAlive != idle < browserOfflineAfter) {
            device.isAlive = idle < browserOfflineAfter;
            update();
          }
          continue;
        }
        _checkAlive(device);
      }
    });
  }

  @visibleForTesting
  Future<void> checkAlive(Device device) => _checkAlive(device);

  Future<void> _checkAlive(Device device) async {
    if (!_pinging.add(device)) {
      return;
    }
    try {
      final String endpoint = device.endpoint;
      final bool? alive = await probeChatServer(endpoint, connectTimeout: connectTimeout, responseTimeout: responseTimeout);
      // 连上了却没回应，不改在线状态，原因见 [probeChatServer]
      if (alive == null) {
        return;
      }
      // ping 期间对方重新连进来、换了地址或端口，这次的结果就不算数了
      if (device.endpoint != endpoint) {
        return;
      }
      final bool cameBack = alive && !device.isAlive;
      if (device.isAlive != alive) {
        device.isAlive = alive;
        update();
      }
      // 掉线后又连上了（它没重开，不会再发连接消息过来），或者之前有消息没送到：把记录补发给它。
      // 新版本的设备能按 msgId 去重，补发全部记录；旧版本不能去重，不补发
      if (alive && device.sessionId != null && (cameBack || _missed.contains(device))) {
        _replay(device);
      }
    } finally {
      _pinging.remove(device);
    }
  }

  /// 把聊天室的记录补发给 [device]，同一台设备同时只补发一份。
  /// 补发途中发送失败的话，[send] 会再记下来，下次检测到它在线时重新补发
  void _replay(Device device) {
    if (!_replaying.add(device)) {
      return;
    }
    _missed.remove(device);
    chatController.replayHistory(device).whenComplete(() => _replaying.remove(device));
  }

  String historyPath = GetPlatform.isWeb ? '' : '${RuntimeEnvir.filesPath}/history';
  HistoryMessages historys = HistoryMessages(datas: []);
  List<Device> connectDevice = [];
  int availableDevice() {
    int count = 0;
    for (Device device in connectDevice) {
      if (device.isAlive) {
        count++;
      }
    }
    return count;
  }

  /// 返回正常连接的设备
  List<Device> availableDevices() {
    List<Device> devices = [];
    for (Device device in connectDevice) {
      if (device.isAlive) {
        devices.add(device);
      }
    }
    return devices;
  }

  /// 收到别的设备的连接消息、确认 [url] 连得上之后登记它，见 [registerJoinedDevice]
  JoinRegistration registerJoin(JoinMessage message, String url) {
    final JoinRegistration registration = registerJoinedDevice(
      connectDevice,
      id: message.deviceId!,
      url: url,
      messagePort: message.messagePort,
      deviceName: message.deviceName,
      deviceType: message.deviceType,
      sessionId: message.sessionId,
    );
    if (!GetPlatform.isWeb) {
      appendHistory(message.deviceName, registration.device.endpoint, message.deviceId);
    }
    Log.i('registerJoin -> ${registration.device} new:${registration.isNew} restarted:${registration.restarted}');
    update();
    return registration;
  }

  void onDeviceConnect(Device device) {
    if (!connectDevice.contains(device)) {
      // 第一次连接该设备
      connectDevice.add(device);
      // 浏览器下次不会在同一个地址等着被连，不记进历史
      if (!GetPlatform.isWeb && device.deviceType != DeviceType.browser) {
        appendHistory(device.deviceName, '${device.url}:${device.messagePort}', device.id);
      }
      Log.i('device : $device');
    }
    update();
  }

  /// 浏览器每次来取消息时调用，第一次来就加进设备列表
  void onBrowserPoll(String id, String name, String address) {
    final int index = connectDevice.indexWhere((device) => device.id == id);
    if (index >= 0) {
      final Device device = connectDevice[index];
      device.lastSeen = DateTime.now();
      if (!device.isAlive) {
        device.isAlive = true;
        update();
      }
      return;
    }
    final Device device = Device(
      id,
      deviceName: name,
      deviceType: DeviceType.browser,
      url: 'http://$address',
    );
    device.lastSeen = DateTime.now();
    onDeviceConnect(device);
  }

  void appendHistory(String? name, String url, String? id) {
    HistoryMessage history = HistoryMessage(
      deviceName: name,
      url: url,
      id: id,
    );
    if (!historys.datas!.contains(history)) {
      // 不包含才添加这行历史
      historys.datas!.add(history);
    } else {
      HistoryMessage exist = historys.datas!.firstWhere((element) => element.id == history.id);
      // 每次收到连接消息都会走到这里，地址没变就不用重写文件
      if (exist.url == url) {
        return;
      }
      exist.url = url;
    }
    syncHistoryToLocal();
  }

  void onDeviceClose(String? id) {
    connectDevice.removeWhere((device) => device.id == id);
    update();
  }

  void syncHistoryToLocal() {
    File(historyPath).writeAsString(historys.toString());
  }

  void clear() {
    connectDevice.clear();
    update();
  }

  // void addHistory(String url) {
  //   historys.datas.add(History());
  //   history.add(url);
  //   'history'.set = jsonEncode(history);
  // }

  void sendToAll(Map<String, dynamic> data) async {
    // 一个地址和端口上只会有一台设备，万一列表里有重复的记录，也只发一遍，免得对方收到两条
    final Set<String> sent = {};
    for (Device device in availableDevices()) {
      // 浏览器自己来取消息，不能往它那儿发
      if (device.deviceType == DeviceType.browser) {
        continue;
      }
      if (!sent.add(device.endpoint)) {
        continue;
      }
      send(data, device);
    }
  }

  /// 把 [data] 发给 [device]，发出去了返回 true。
  ///
  /// 发不出去时，新版本的设备记下「有消息没送到」，下次检测到它在线时把记录补发给它（见 [_checkAlive]）。
  /// 对方在后台被系统冻结时就会这样：连接能建立，消息却等不到回应，超时以后就丢了；
  /// 而检测只看到「连上了没回应」，一直当它在线，不会因为它恢复了就补发。
  /// 旧版本不能去重，不补发
  Future<bool> send(Map<String, dynamic> data, Device device) async {
    final String endpoint = device.endpoint;
    try {
      await DioClient.post(endpoint, data: data);
      return true;
    } catch (e) {
      Log.e('send mesage to ${device.url} error : $e');
      // 发送期间对方重新连进来、换了地址或端口的，连接消息那边会补发
      if (device.sessionId != null && device.endpoint == endpoint) {
        _missed.add(device);
      }
      return false;
    }
  }

  /// 判断一个IP是否已经被连接了
  /// 发送连接消息的时候需要的
  bool ipIsConnect(String ip) {
    for (Device device in availableDevices()) {
      Uri? uri = Uri.tryParse(device.url!);
      if (uri?.host == ip) {
        return true;
      }
    }
    return false;
  }

  /// 清除历史
  void clearHistory() {
    historys.datas?.clear();
    update();
    syncHistoryToLocal();
  }
}

/// 检测 [endpoint]（如 http://192.168.1.5:12000）上的聊天服务还在不在。
///
/// - 回了 /ping：在线，返回 true
/// - [connectTimeout] 内连不上（端口没开、地址不通）或者回了错误：离线，返回 false
/// - 连上了但 [responseTimeout] 内没回应：说不准，返回 null。手机上的速享退到后台一分钟左右
///   会被系统冻结，这时系统照样接受连接，但不处理请求。不能因此就当它离线：
///   它回到前台后还会一直在线，不会再发连接消息。冻结期间发不出去的消息，
///   由 [DeviceController.send] 记下，等它恢复后补发记录
Future<bool?> probeChatServer(
  String endpoint, {
  Duration connectTimeout = const Duration(seconds: 5),
  Duration responseTimeout = const Duration(seconds: 30),
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = connectTimeout;
  try {
    final HttpClientRequest request;
    try {
      request = await client.getUrl(Uri.parse('$endpoint/ping'));
    } catch (_) {
      return false;
    }
    try {
      final HttpClientResponse response = await request.close().timeout(responseTimeout);
      return response.statusCode == HttpStatus.ok;
    } on TimeoutException {
      return null;
    } catch (_) {
      return false;
    }
  } finally {
    client.close(force: true);
  }
}
