import 'dart:math';

/// 收到一条消息后怎么处理，见 [RoomLog.receive]
enum ReceivedMessage {
  /// 没见过的消息，照常处理
  show,

  /// 本机重启前自己发的消息，别的设备补发回来了，按自己发的样子显示
  mine,

  /// 已经有了：几台设备都补发了同一条，或者本机发的消息又被传了回来。不再显示
  duplicate,
}

/// 聊天室的消息记录：本机发的消息，加上别的设备发来的文字和文件，按收发顺序排列。
///
/// 设备新加入、重开速享后再连进来、掉线后又连上时，把记录补发给它，之前的消息它都能看到。
/// 每台设备都记一份，只要聊天室里还有一台设备一直开着，记录就不会丢。记录只在内存里，不存到磁盘。
///
/// 每条消息带一个 msgId（网页端早就在用这个字段），几台设备补发同一条时，收到的设备按它去重。
/// 2.3.2 及以前的版本发的消息没有 msgId，照常显示，但不记下来，也不转给别的设备。
class RoomLog {
  RoomLog(this.messages);

  /// 记录本身，就是 ChatController.messageCache
  final List<Map<String, dynamic>> messages;

  final Set<String> _seen = {};

  static final Random _random = Random.secure();

  /// 别的设备发来的消息里，要记下来转给其他设备的类型。文件夹靠界面列表的下标拼起来，
  /// 只由发出的设备自己补发；剪贴板是即时同步，不算聊天内容
  static const Set<String> relayedTypes = {'text', 'file'};

  static String newId() {
    return List.generate(8, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// 本机发出 [message]：打上 msgId，除剪贴板以外都记下来。返回的就是 [message] 本身
  Map<String, dynamic> send(Map<String, dynamic> message) {
    final String id = message['msgId'] ??= newId();
    _seen.add(id);
    // 补发剪贴板会把新设备的剪贴板改成旧内容
    if (message['msgType'] != 'clip') {
      messages.add(message);
    }
    return message;
  }

  /// 收到 [message]，[myId] 是本机的设备 id
  ReceivedMessage receive(Map<String, dynamic> message, String myId) {
    final Object? id = message['msgId'];
    if (id is! String) {
      return ReceivedMessage.show;
    }
    if (!_seen.add(id)) {
      return ReceivedMessage.duplicate;
    }
    if (relayedTypes.contains(message['msgType']) && message['deviceType'] != 'browser') {
      messages.add(message);
    }
    return message['deviceId'] == myId ? ReceivedMessage.mine : ReceivedMessage.show;
  }

  /// 收到的 [message] 最后没显示出来（文件的发送者连不上）：当作没收到过，也不转给别的设备。
  /// 发送者回来后自己补发这一条时还能显示
  void forget(Map<String, dynamic> message) {
    final Object? id = message['msgId'];
    if (id is! String) {
      return;
    }
    _seen.remove(id);
    messages.removeWhere((m) => m['msgId'] == id);
  }

  /// 要补发给一台设备的消息。[full] 为 true 时补发全部记录，对方能按 msgId 去重；
  /// 对方是旧版本时只补发本机 [myId] 自己发的，和旧版本的做法一样
  List<Map<String, dynamic>> replay({required bool full, required String myId}) {
    if (full) {
      return List.of(messages);
    }
    return [
      for (final Map<String, dynamic> message in messages)
        if (message['deviceId'] == myId) message,
    ];
  }
}
