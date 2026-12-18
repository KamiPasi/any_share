import 'package:flutter_test/flutter_test.dart';
import 'package:speed_share/controllers/room_log.dart';

const String _me = 'pc';

Map<String, dynamic> _message(String content, {String from = 'phone', String type = 'text', String deviceType = 'android', String? id}) {
  return {
    'msgType': type,
    'deviceName': from,
    'deviceId': from,
    'deviceType': deviceType,
    'content': content,
    if (id != null) 'msgId': id,
  };
}

void main() {
  test('本机发的消息打上 msgId 记下来，剪贴板不记', () {
    final log = RoomLog([]);
    final sent = log.send(_message('你好', from: _me, deviceType: 'windows'));
    expect(sent['msgId'], isA<String>());
    expect((sent['msgId'] as String).length, 16);
    log.send(_message('复制的内容', from: _me, type: 'clip', deviceType: 'windows'));
    expect(log.messages, [sent]);
    // 本机发的消息被别的设备传回来，不再显示
    expect(log.receive(Map.of(sent), _me), ReceivedMessage.duplicate);
  });

  test('几台设备补发同一条消息，只显示一次', () {
    final log = RoomLog([]);
    final message = _message('平板发的', from: 'tablet', id: 'm1');
    expect(log.receive(message, _me), ReceivedMessage.show);
    expect(log.receive(Map.of(message), _me), ReceivedMessage.duplicate);
    expect(log.messages, [message]);
  });

  test('本机重开前发的消息被补发回来，按自己发的显示，也记下来', () {
    final log = RoomLog([]);
    final message = _message('重开前发的', from: _me, deviceType: 'windows', id: 'm2');
    expect(log.receive(message, _me), ReceivedMessage.mine);
    expect(log.messages, [message]);
  });

  test('旧版本的消息没有 msgId：照常显示，不记下来', () {
    final log = RoomLog([]);
    expect(log.receive(_message('旧版本发的'), _me), ReceivedMessage.show);
    expect(log.receive(_message('旧版本发的'), _me), ReceivedMessage.show);
    expect(log.messages, isEmpty);
  });

  test('浏览器的消息、别的设备的文件夹和剪贴板不记下来，但照样去重', () {
    final log = RoomLog([]);
    for (final message in [
      _message('网页发的', from: 'browser1', deviceType: 'browser', id: 'b1'),
      _message('', type: 'dir', id: 'd1'),
      _message('', type: 'dirPart', id: 'd2'),
      _message('剪贴板', type: 'clip', id: 'c1'),
    ]) {
      expect(log.receive(message, _me), ReceivedMessage.show);
      expect(log.receive(Map.of(message), _me), ReceivedMessage.duplicate);
    }
    expect(log.messages, isEmpty);
    // 别的设备的文件照样记
    final file = _message('', type: 'file', id: 'f1');
    expect(log.receive(file, _me), ReceivedMessage.show);
    expect(log.messages, [file]);
  });

  test('没显示出来的消息忘掉：之后再收到这一条还能显示，也不转给别的设备', () {
    final log = RoomLog([]);
    final file = _message('', type: 'file', id: 'f2');
    expect(log.receive(file, _me), ReceivedMessage.show);
    log.forget(file);
    expect(log.messages, isEmpty);
    expect(log.receive(Map.of(file), _me), ReceivedMessage.show);
    expect(log.messages, hasLength(1));
    // 没有 msgId 的不受影响
    log.forget(_message('旧版本发的'));
    expect(log.messages, hasLength(1));
  });

  test('补发：新版本给全部记录，旧版本只给本机发的', () {
    final log = RoomLog([]);
    final mine = log.send(_message('电脑发的', from: _me, deviceType: 'windows'));
    final theirs = _message('手机发的', id: 'm3');
    log.receive(theirs, _me);
    final dir = log.send(_message('', from: _me, type: 'dir', deviceType: 'windows'));
    expect(log.replay(full: true, myId: _me), [mine, theirs, dir]);
    expect(log.replay(full: false, myId: _me), [mine, dir]);
    // 取出来的是一份拷贝，之后再记的消息不会混进去
    final snapshot = log.replay(full: true, myId: _me);
    log.send(_message('之后发的', from: _me, deviceType: 'windows'));
    expect(snapshot, hasLength(3));
  });
}
