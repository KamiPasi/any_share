import 'package:json_annotation/json_annotation.dart';
import 'message_base_info.dart';
part 'join_message.g.dart';

@JsonSerializable()
class JoinMessage extends MessageBaseInfo {
  JoinMessage({
    super.msgType = 'join',
  });

  List<String?>? addrs;
  int? messagePort;
  int? filePort;

  /// 发送方这次启动的标识，每次启动都不一样（DeviceController.sessionId）。
  /// 收到的设备据此判断发送方是不是重启过，重启过就把自己发过的消息补发给它。旧版本不带。
  String? sessionId;

  /// 是不是对别的设备连接消息的回复。收到不是回复的连接消息都要回一条，对方才会把本机加进
  /// 它的设备列表；收到回复就不再回，免得两边来回发个不停。旧版本不带，按不是回复处理。
  bool? reply;

  factory JoinMessage.fromJson(Map<String, dynamic> json) => _$JoinMessageFromJson(json);

  @override
  Map<String, dynamic> toJson() => _$JoinMessageToJson(this);
}
