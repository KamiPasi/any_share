import 'package:speed_share/common/device.dart';
import 'package:speed_share/common/device_type.dart';

/// 登记一台发来连接消息的设备的结果
class JoinRegistration {
  const JoinRegistration(this.device, {required this.isNew, required this.restarted, this.wasOffline = false});

  /// 设备列表里这台设备的记录
  final Device device;

  /// 之前列表里没有它
  final bool isNew;

  /// 之前有它的记录，但它重启过，重启前的消息它那边都没了
  final bool restarted;

  /// 之前有它的记录，但已经掉线了。没重启的话，掉线期间的消息它没收到
  final bool wasOffline;

  /// 要不要把本机发过的消息补发给它。设备第一次连进来时会收到其他设备之前发过的消息，
  /// 重启后再连进来也一样
  bool get needsHistory => isNew || restarted;
}

/// 收到 [id] 发来的连接消息、确认 [url]:[messagePort] 连得上之后，更新设备列表 [devices]。
///
/// 同一个 id 只留一条记录，地址和端口以最新的连接消息为准：对方重启后可能换了端口，
/// 旧端口上已经没人应答了。
JoinRegistration registerJoinedDevice(
  List<Device> devices, {
  required String id,
  required String url,
  required int? messagePort,
  String? deviceName,
  DeviceType? deviceType,
  String? sessionId,
}) {
  // 同一个地址和端口上只会有一台设备，别的 id 占着这个地址的记录是过时的：比如对方卸载重装、
  // 清了数据，id 变了。留着它的话 ping 这个地址照样通，列表里会有两台同名设备都显示在线，
  // 每条消息也会发两遍
  devices.removeWhere(
    (device) =>
        device.id != id &&
        device.deviceType != DeviceType.browser &&
        device.url == url &&
        device.messagePort == messagePort,
  );
  final int index = devices.indexWhere((device) => device.id == id);
  if (index < 0) {
    final Device device = Device(
      id,
      deviceName: deviceName,
      deviceType: deviceType,
      url: url,
      messagePort: messagePort,
    )..sessionId = sessionId;
    devices.add(device);
    return JoinRegistration(device, isNew: true, restarted: false);
  }
  final Device device = devices[index];
  final bool wasOffline = !device.isAlive;
  final bool restarted;
  if (sessionId != null) {
    restarted = sessionId != device.sessionId;
  } else {
    // 旧版本不带 sessionId：它之前已经掉线，或者换了端口（原来的端口还被占着），都是重启过
    restarted = !device.isAlive || device.messagePort != messagePort;
  }
  device
    ..deviceName = deviceName ?? device.deviceName
    ..deviceType = deviceType ?? device.deviceType
    ..url = url
    ..messagePort = messagePort
    ..sessionId = sessionId
    ..isAlive = true;
  return JoinRegistration(device, isNew: false, restarted: restarted, wasOffline: wasOffline);
}
