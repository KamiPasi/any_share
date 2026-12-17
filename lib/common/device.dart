import 'device_type.dart';

class Device {
  Device(
    this.id, {
    this.deviceType,
    this.deviceName,
    this.url,
    this.messagePort,
  });
  String? id;
  DeviceType? deviceType;
  String? deviceName;
  // url prefix
  String? url;
  int? messagePort;
  bool isAlive = true;

  /// 浏览器最近一次来取消息的时间，浏览器靠它判断在不在线
  DateTime? lastSeen;

  /// 对方这次启动的标识，来自它的连接消息（JoinMessage.sessionId），旧版本没有。
  /// 对方再发来的连接消息里这个变了，说明它重启过，重启前的消息它那边都没了。
  String? sessionId;

  /// 聊天服务的地址和端口，一个地址和端口上只会有一台设备
  String get endpoint => '$url:$messagePort';

  @override
  int get hashCode => id.hashCode;

  @override
  bool operator ==(Object other) {
    if (other is Device) {
      return id == other.id;
    }
    return false;
  }

  @override
  String toString() {
    return 'id:$id deviceType:$deviceType deviceName:$deviceName address:$url';
  }
}
