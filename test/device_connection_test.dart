import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart' show RuntimeEnvir;
import 'package:settings/settings.dart' as settings;
import 'package:speed_share/common/common.dart';
import 'package:speed_share/controllers/controllers.dart';
import 'package:speed_share/models/models.dart';
import 'package:speed_share/services/dio_service.dart';

const _phoneUrl = 'http://192.168.1.5';

Device _device(String id, {String url = _phoneUrl, int port = 12000, DeviceType type = DeviceType.android, String? session}) {
  return Device(id, deviceType: type, deviceName: 'SM-F9660', url: url, messagePort: port)..sessionId = session;
}

/// 另一台设备的聊天服务：/ping 回 pong，记下发过来的消息
class _Peer {
  late HttpServer _server;
  final List<Map<String, dynamic>> received = [];

  /// 收到 POST、回应之前调用
  void Function(Map<String, dynamic> message)? onPost;

  /// 为 true 时假装在后台被冻结：照样接受连接，但不回应 /ping 和消息，收到的消息也不记
  bool hold = false;
  final List<HttpRequest> _held = [];

  int get port => _server.port;

  /// 从冻结中恢复：还在等的 /ping 照常回 pong，冻结期间的消息丢掉
  void release() {
    hold = false;
    for (final HttpRequest request in _held) {
      if (request.uri.path == '/ping') {
        request.response.write('pong');
        request.response.close().catchError((_) {});
      }
    }
    _held.clear();
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      if (hold) {
        _held.add(request);
        return;
      }
      if (request.method == 'POST') {
        final Map<String, dynamic> message = jsonDecode(await utf8.decoder.bind(request).join());
        received.add(message);
        onPost?.call(message);
      }
      request.response.write(request.uri.path == '/ping' ? 'pong' : 'success');
      await request.response.close();
    });
  }

  Future<void> close() => _server.close(force: true);

  List<String?> get types => [for (final message in received) message['msgType']];
}

/// 只接受连接、从不应答的端口，测试结束时关掉
Future<ServerSocket> _silentServer() async {
  final ServerSocket server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final List<Socket> held = [];
  server.listen(held.add);
  addTearDown(() async {
    for (final Socket socket in held) {
      socket.destroy();
    }
    await server.close();
  });
  return server;
}

Future<void> _eventually(bool Function() condition) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      fail('timed out');
    }
    await Future.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('registerJoinedDevice', () {
    test('第一次连进来：登记，补发消息', () {
      final devices = <Device>[];
      final r = registerJoinedDevice(devices, id: 'a', url: _phoneUrl, messagePort: 12000, deviceName: 'SM-F9660', deviceType: DeviceType.android, sessionId: 's1');
      expect(devices, [r.device]);
      expect(r.device.sessionId, 's1');
      expect(r.isNew, isTrue);
      expect(r.needsHistory, isTrue);
    });

    test('同一次启动又发来连接消息：不重复登记，也不再补发', () {
      final device = _device('a', session: 's1');
      final devices = [device];
      final r = registerJoinedDevice(devices, id: 'a', url: _phoneUrl, messagePort: 12000, sessionId: 's1');
      expect(devices, [device]);
      expect(r.device, same(device));
      expect(r.needsHistory, isFalse);
    });

    test('重启后换了端口：同一条记录改用新地址和端口，补发消息', () {
      // 安卓上按返回键退出再打开，原来的 12000 还被占着，新的服务开在 12001；本机还以为它在线
      final device = _device('a', session: 's1');
      final devices = [device];
      final r = registerJoinedDevice(devices, id: 'a', url: 'http://192.168.1.6', messagePort: 12001, sessionId: 's2');
      expect(devices, [device]);
      expect(device.endpoint, 'http://192.168.1.6:12001');
      expect(device.sessionId, 's2');
      expect(r.restarted, isTrue);
      expect(r.needsHistory, isTrue);
    });

    test('掉线的记录收到连接消息后恢复在线', () {
      final device = _device('a', session: 's1')..isAlive = false;
      final r = registerJoinedDevice([device], id: 'a', url: _phoneUrl, messagePort: 12000, sessionId: 's1');
      expect(device.isAlive, isTrue);
      // 同一次启动，不算重启，但掉线期间的消息它没收到
      expect(r.restarted, isFalse);
      expect(r.wasOffline, isTrue);
    });

    test('卸载重装后 id 变了：同一地址和端口上的旧记录删掉', () {
      final devices = [_device('old', session: 's1'), _device('pc', url: 'http://192.168.1.2', type: DeviceType.windows)];
      final r = registerJoinedDevice(devices, id: 'new', url: _phoneUrl, messagePort: 12000, sessionId: 's2');
      expect(devices.map((d) => d.id), ['pc', 'new']);
      expect(r.isNew, isTrue);
    });

    test('同一地址不同端口的设备、同一地址的浏览器都保留', () {
      final other = _device('other', port: 12001);
      final browser = Device('ip:192.168.1.5', deviceType: DeviceType.browser, url: _phoneUrl);
      final devices = [other, browser];
      registerJoinedDevice(devices, id: 'a', url: _phoneUrl, messagePort: 12000, sessionId: 's1');
      expect(devices.map((d) => d.id), ['other', 'ip:192.168.1.5', 'a']);
    });

    test('旧版本不带 sessionId：掉过线或者换了端口才算重启', () {
      final device = _device('a');
      final devices = [device];
      expect(registerJoinedDevice(devices, id: 'a', url: _phoneUrl, messagePort: 12000).needsHistory, isFalse);
      device.isAlive = false;
      expect(registerJoinedDevice(devices, id: 'a', url: _phoneUrl, messagePort: 12000).needsHistory, isTrue);
      expect(registerJoinedDevice(devices, id: 'a', url: _phoneUrl, messagePort: 12001).needsHistory, isTrue);
      expect(devices, hasLength(1));
    });
  });

  test('连接消息带上 sessionId 和 reply，旧版本发来的也能解析', () {
    final message = JoinMessage()
      ..deviceId = 'a'
      ..messagePort = 12000
      ..sessionId = 's1'
      ..reply = true;
    final parsed = MessageBaseInfo.resolveMessage(jsonDecode(jsonEncode(message.toJson()))) as JoinMessage;
    expect(parsed.sessionId, 's1');
    expect(parsed.reply, isTrue);
    // 2.3.2 及以前的版本发的连接消息
    final old = MessageBaseInfo.resolveMessage({
      'msgType': 'join',
      'deviceName': 'SM-F9660',
      'deviceId': 'b',
      'deviceType': 'android',
      'addrs': ['192.168.1.5'],
      'messagePort': 12000,
      'filePort': 13000,
    }) as JoinMessage;
    expect(old.sessionId, isNull);
    expect(old.reply, isNull);
  });

  group('probeChatServer', () {
    Future<bool?> probe(int port) {
      return probeChatServer('http://127.0.0.1:$port', connectTimeout: const Duration(seconds: 1), responseTimeout: const Duration(seconds: 1));
    }

    test('回了 /ping 算在线', () async {
      final _Peer peer = _Peer();
      await peer.start();
      addTearDown(peer.close);
      expect(await probe(peer.port), isTrue);
    });

    test('端口没开算离线', () async {
      final ServerSocket closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final int port = closed.port;
      await closed.close();
      expect(await probe(port), isFalse);
    });

    test('连得上但没人应答时说不准，到时间就返回', () async {
      // 手机上的速享在后台被系统冻结，或者 FlutterEngine 销毁后进程还在：连接建得上，请求一直没有回应
      final ServerSocket silent = await _silentServer();
      final Stopwatch watch = Stopwatch()..start();
      expect(await probe(silent.port), isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    });
  });

  group('收到连接消息', () {
    late Directory temp;
    late DeviceController devices;
    late ChatController chat;
    late _Peer phone;

    JoinMessage join({String id = 'phone', String? session = 's1', bool? reply, int? port}) {
      return JoinMessage()
        ..deviceId = id
        ..deviceName = 'SM-F9660'
        ..deviceType = DeviceType.android
        ..addrs = ['127.0.0.1']
        ..messagePort = port ?? phone.port
        ..filePort = 13000
        ..sessionId = session
        ..reply = reply;
    }

    Map<String, dynamic> text(String content) {
      return (TextMessage(content: content, deviceName: 'windows')
            ..deviceId = devices.uniqueKey
            ..deviceType = DeviceType.windows)
          .toJson();
    }

    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('anyshare-join-');
      RuntimeEnvir.initEnvirWithPackageName(Config.packageName, appSupportDirectory: temp.path);
      await settings.initSettingStore(temp.path);
      devices = DeviceController();
      await devices.init();
      Get.put(devices);
      chat = Get.put(ChatController());
    });
    tearDownAll(() async {
      Get.reset();
      await settings.box!.close();
    });
    setUp(() async {
      devices.connectDevice.clear();
      chat.messageCache.clear();
      phone = _Peer();
      await phone.start();
    });
    tearDown(() => phone.close());

    test('连得上却不应答的设备（手机在后台被冻结）保持原来的在线状态，连不上的才算离线', () async {
      devices.responseTimeout = const Duration(milliseconds: 500);
      addTearDown(() => devices.responseTimeout = const Duration(seconds: 30));
      final ServerSocket silent = await _silentServer();
      final ServerSocket closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final int closedPort = closed.port;
      await closed.close();
      // 不放进设备列表，免得定时检测同时在跑
      final Device frozen = _device('frozen', url: 'http://127.0.0.1', port: silent.port);
      final Device gone = _device('gone', url: 'http://127.0.0.1', port: closedPort);
      final Device back = _device('back', url: 'http://127.0.0.1', port: phone.port)..isAlive = false;
      await devices.checkAlive(frozen);
      await devices.checkAlive(gone);
      await devices.checkAlive(back);
      expect(frozen.isAlive, isTrue);
      expect(gone.isAlive, isFalse);
      expect(back.isAlive, isTrue);
    });

    test('对方重启后再连进来，本机还以为它在线，照样回复并补发消息', () async {
      chat.messageCache.add(text('之前的消息'));
      await chat.handleMessage(join(session: 's1'), []);
      expect(phone.types, ['join', 'text']);
      expect(phone.received.first['reply'], isTrue);
      expect(phone.received.first['sessionId'], devices.sessionId);
      phone.received.clear();

      // 同一次启动又发了一遍（比如又收到了广播）：回复，不再补发
      await chat.handleMessage(join(session: 's1'), []);
      expect(phone.types, ['join']);
      phone.received.clear();

      // 对方重启得快，本机的 ping 没察觉，记录还是在线的。以前这时不再回复，对方就一直连不上
      expect(devices.connectDevice.single.isAlive, isTrue);
      await chat.handleMessage(join(session: 's2'), []);
      expect(phone.types, ['join', 'text']);
      expect(phone.received.last['content'], '之前的消息');
      expect(devices.connectDevice, hasLength(1));
      phone.received.clear();

      // 对方的回复不再回，免得来回发个不停
      await chat.handleMessage(join(session: 's2', reply: true), []);
      expect(phone.received, isEmpty);
    });

    test('对方刚连上、本机还没开始补发时正好发了新消息：新消息只发一遍', () async {
      chat.messageCache.add(text('之前的消息'));
      phone.onPost = (message) {
        // 本机回复了连接消息、还没开始补发，这时用户发了一条新消息
        if (message['msgType'] == 'join' && message['reply'] == true) {
          chat.sendMessage(TextMessage(content: '同时发的新消息', deviceName: 'windows'));
        }
      };
      await chat.handleMessage(join(session: 's1'), []);
      List<String?> contents() => [for (final message in phone.received) message['content']];
      await _eventually(() => contents().contains('同时发的新消息'));
      // sendToAll 不等发完，多等一会儿，确认没有第二条
      await Future.delayed(const Duration(milliseconds: 300));
      expect(contents().where((content) => content == '同时发的新消息'), hasLength(1));
      expect(contents().where((content) => content == '之前的消息'), hasLength(1));
    });

    /// 别的设备 [from] 发来的一条文字消息，带 msgId
    Map<String, dynamic> theirs(String content, {String from = 'tablet'}) {
      return {
        'msgType': 'text',
        'deviceName': from,
        'deviceId': from,
        'deviceType': 'android',
        'content': content,
        'msgId': RoomLog.newId(),
      };
    }

    test('新加入的设备收到聊天室的全部记录，包括它重开前发的；旧版本只收到本机发的', () async {
      chat.roomLog.send(text('电脑发的'));
      chat.roomLog.receive(theirs('平板发的'), devices.uniqueKey);
      chat.roomLog.receive(theirs('手机重开前发的', from: 'phone'), devices.uniqueKey);
      chat.roomLog.send(TextMessage(content: '复制的内容', deviceName: 'windows').toJson()..['msgType'] = 'clip');

      await chat.handleMessage(join(session: 's1'), []);
      expect(phone.types, ['join', 'text', 'text', 'text']);
      expect([for (final m in phone.received.skip(1)) m['content']], ['电脑发的', '平板发的', '手机重开前发的']);
      expect(phone.received.skip(1).every((m) => m['history'] == true && m['msgId'] is String), isTrue);

      // 2.3.2 不认 msgId，去不了重：只补发本机自己发的，和以前一样
      final _Peer old = _Peer();
      await old.start();
      addTearDown(old.close);
      await chat.handleMessage(join(id: 'old', session: null, port: old.port), []);
      expect(old.types, ['join', 'text']);
      expect(old.received.last['content'], '电脑发的');
    });

    test('新版本的设备掉线后又连上（没重开）：把记录补发给它，旧版本不补发', () async {
      chat.roomLog.send(text('掉线期间发的'));
      // 定时检测发现它又在线了
      final Device back = _device('phone', url: 'http://127.0.0.1', port: phone.port, session: 's1')..isAlive = false;
      await devices.checkAlive(back);
      expect(back.isAlive, isTrue);
      await _eventually(() => phone.types.contains('text'));
      expect(phone.received.single['content'], '掉线期间发的');

      // 它又发来连接消息（同一次启动），之前记录是离线的，也补发
      await chat.handleMessage(join(session: 's2'), []);
      phone.received.clear();
      devices.connectDevice.single.isAlive = false;
      await chat.handleMessage(join(session: 's2'), []);
      expect(phone.types, ['join', 'text']);

      // 旧版本不补发
      final _Peer old = _Peer();
      await old.start();
      addTearDown(old.close);
      final Device oldBack = _device('old', url: 'http://127.0.0.1', port: old.port)..isAlive = false;
      await devices.checkAlive(oldBack);
      expect(oldBack.isAlive, isTrue);
      await Future.delayed(const Duration(milliseconds: 300));
      expect(old.received, isEmpty);
    });

    test('补发回来的消息只显示一次，本机重开前发的按自己发的显示', () async {
      final int before = chat.messageItems.length;
      final Map<String, dynamic> fromTablet = theirs('平板发的')..['history'] = true;
      chat.receiveMessage(fromTablet);
      expect(chat.messageItems.length, before + 1);
      expect(chat.messageCache, contains(fromTablet));
      // 另一台设备也补发了这一条
      chat.receiveMessage(Map.of(fromTablet));
      expect(chat.messageItems.length, before + 1);

      final Map<String, dynamic> mine = theirs('本机重开前发的', from: devices.uniqueKey)..['history'] = true;
      chat.receiveMessage(mine);
      expect(chat.messageItems.length, before + 2);
      expect(chat.messageCache, contains(mine));
      chat.receiveMessage(Map.of(mine));
      expect(chat.messageItems.length, before + 2);
    });

    test('发文件的设备连不上时不显示，也不算收到过：它回来后自己补发的那一份照样显示', () async {
      final ServerSocket closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final int closedPort = closed.port;
      await closed.close();
      final Map<String, dynamic> file = {
        'msgType': 'file',
        'deviceName': 'tablet',
        'deviceId': 'tablet',
        'deviceType': 'android',
        'fileName': 'a.txt',
        'filePath': '/a.txt',
        'fileSize': '3 B',
        'addrs': ['127.0.0.1'],
        'port': closedPort,
        'msgId': RoomLog.newId(),
        'history': true,
      };
      bool logged() => chat.messageCache.any((m) => m['msgId'] == file['msgId']);
      final int before = chat.messageItems.length;
      // 电脑转来平板发的文件，平板这会儿连不上
      await chat.receiveMessage(file);
      expect(chat.messageItems.length, before);
      expect(logged(), isFalse);

      // 平板回来了，自己补发这一条
      await chat.receiveMessage({...file, 'port': phone.port});
      expect(chat.messageItems.length, before + 1);
      expect(logged(), isTrue);
    });

    /// 发消息、检测都等 300 毫秒就算超时
    void shortTimeouts() {
      final Duration? receiveTimeout = DioClient.options.receiveTimeout;
      DioClient.options.receiveTimeout = const Duration(milliseconds: 300);
      devices.responseTimeout = const Duration(milliseconds: 300);
      addTearDown(() {
        DioClient.options.receiveTimeout = receiveTimeout;
        devices.responseTimeout = const Duration(seconds: 30);
      });
    }

    test('对方在后台被冻结时发的消息没送到：它恢复后检测到在线就补发记录，旧版本不补发', () async {
      shortTimeouts();
      final _Peer old = _Peer();
      await old.start();
      addTearDown(old.close);
      final Device frozen = _device('phone', url: 'http://127.0.0.1', port: phone.port, session: 's1');
      final Device oldFrozen = _device('old', url: 'http://127.0.0.1', port: old.port);
      devices.connectDevice.addAll([frozen, oldFrozen]);
      phone.hold = true;
      old.hold = true;

      chat.sendMessage(TextMessage(content: '冻结时发的', deviceName: 'windows'));
      // 等发送超时
      await Future.delayed(const Duration(milliseconds: 1500));
      // 检测只看到连上了没回应，照样当它在线
      expect(frozen.isAlive, isTrue);
      expect(oldFrozen.isAlive, isTrue);

      phone.release();
      old.release();
      await devices.checkAlive(frozen);
      await devices.checkAlive(oldFrozen);
      await _eventually(() => phone.types.contains('text'));
      expect(phone.received.single['content'], '冻结时发的');
      expect(phone.received.single['history'], isTrue);
      // 旧版本不能去重，不补发
      await Future.delayed(const Duration(milliseconds: 500));
      expect(old.received, isEmpty);
    });

    test('补发记录时对方没回应：停下，它恢复后重新补发', () async {
      shortTimeouts();
      chat.roomLog.send(text('第一条'));
      chat.roomLog.send(text('第二条'));
      final Device frozen = _device('phone', url: 'http://127.0.0.1', port: phone.port, session: 's1');
      devices.connectDevice.add(frozen);
      phone.hold = true;
      await chat.replayHistory(frozen);
      expect(phone.received, isEmpty);

      phone.release();
      await devices.checkAlive(frozen);
      await _eventually(() => phone.received.length >= 2);
      expect([for (final m in phone.received) m['content']], ['第一条', '第二条']);
    });

    test('对方换了端口重新连进来，之后的消息发到新端口', () async {
      await chat.handleMessage(join(session: 's1'), []);
      final _Peer reopened = _Peer();
      await reopened.start();
      await chat.handleMessage(join(session: 's2', port: reopened.port), []);
      expect(devices.connectDevice.single.messagePort, reopened.port);
      phone.received.clear();
      reopened.received.clear();
      devices.sendToAll(text('新消息'));
      await _eventually(() => reopened.received.isNotEmpty);
      expect(reopened.types, ['text']);
      expect(phone.received, isEmpty);
      await reopened.close();
    });

    test('对方卸载重装后 id 变了：列表里只剩一台，每条消息只发一遍', () async {
      await chat.handleMessage(join(id: 'old', session: 's1'), []);
      await chat.handleMessage(join(id: 'new', session: 's2'), []);
      expect(devices.connectDevice.map((d) => d.id), ['new']);
      phone.received.clear();
      devices.sendToAll(text('只发一遍'));
      await _eventually(() => phone.received.isNotEmpty);
      await Future.delayed(const Duration(milliseconds: 300));
      expect(phone.types, ['text']);
    });

    test('列表里万一有同一地址的两条记录，也只发一遍', () async {
      devices.connectDevice.addAll([
        _device('a', url: 'http://127.0.0.1', port: phone.port),
        _device('b', url: 'http://127.0.0.1', port: phone.port),
      ]);
      devices.sendToAll(text('只发一遍'));
      await _eventually(() => phone.received.isNotEmpty);
      await Future.delayed(const Duration(milliseconds: 300));
      expect(phone.types, ['text']);
    });
  });
}
