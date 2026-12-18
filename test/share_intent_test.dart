import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart' show RuntimeEnvir;
import 'package:path/path.dart' as p;
import 'package:settings/settings.dart' as settings;
import 'package:speed_share/common/common.dart';
import 'package:speed_share/controllers/controllers.dart';
import 'package:speed_share/models/models.dart';
import 'package:speed_share/services/file_service.dart';
import 'package:speed_share/services/share_intent_service.dart';

/// 假的 MainActivity：回应 take_shares，也能像它一样调用 Dart 这边的方法
class _FakeActivity implements BinaryMessenger {
  static const MethodCodec codec = StandardMethodCodec();

  /// 冷启动时攒下、等 Dart 来取的分享
  List<Object?> pending = [];

  /// take_shares 出错时的错误信息
  String? takeError;

  /// Dart 调过的方法
  final List<String> calls = [];

  MessageHandler? _dartHandler;

  @override
  Future<ByteData?>? send(String channel, ByteData? message) async {
    final MethodCall call = codec.decodeMethodCall(message);
    calls.add(call.method);
    if (call.method != 'take_shares') {
      return null;
    }
    if (takeError != null) {
      return codec.encodeErrorEnvelope(code: 'error', message: takeError);
    }
    final List<Object?> shares = pending;
    pending = [];
    return codec.encodeSuccessEnvelope(shares);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) => _dartHandler = handler;

  @override
  Future<void> handlePlatformMessage(String channel, ByteData? data, PlatformMessageResponseCallback? callback) {
    throw UnimplementedError();
  }

  /// 像 MainActivity 那样调用 Dart 的 [method]，返回 Dart 的回复，没有实现这个方法时是 null
  Future<ByteData?> invoke(String method, [Object? arguments]) async {
    return _dartHandler!(codec.encodeMethodCall(MethodCall(method, arguments)));
  }
}

/// 用假的发送、在线设备数和提示组装 [ShareIntentService]
class _Harness {
  _Harness({
    this.online = 0,
    this.known = 0,
    this.deviceComesOnline = false,
    this.graceUntil,
    this.unreadable = const {},
  });

  int online;

  /// 设备列表里的设备数，在线的和显示离线的都算
  final int known;

  /// 等设备时有没有设备恢复在线，恢复了在线设备数变成 1
  final bool deviceComesOnline;
  final DateTime? graceUntil;

  /// 设了的话，等设备时一直等到它完成，完成的值是有没有设备恢复在线
  Completer<bool>? gate;

  /// 发送时读不出来的文件
  final Set<String> unreadable;

  final _FakeActivity activity = _FakeActivity();
  final List<String> files = [];
  final List<String> texts = [];
  final List<String> tips = [];
  final List<Duration> waits = [];

  /// 等设备和发送的先后
  final List<String> events = [];

  late final ShareIntentService service = ShareIntentService(
    sendFile: (path) async {
      if (unreadable.contains(path)) {
        throw FileSystemException('Cannot open file', path);
      }
      files.add(path);
      events.add('send $path');
    },
    sendText: (text) {
      texts.add(text);
      events.add('text $text');
    },
    onlineDevices: () => online,
    knownDevices: () => known,
    waitForDevice: (timeout) async {
      waits.add(timeout);
      events.add('wait');
      final bool comesOnline = await (gate?.future ?? Future.value(deviceComesOnline));
      if (comesOnline) {
        online = 1;
      }
      return comesOnline;
    },
    notify: tips.add,
    graceUntil: graceUntil,
    channel: MethodChannel(ShareIntentService.channelName, const StandardMethodCodec(), activity),
  );
}

/// 设备列表只有在线设备数，其他用不到
class _Devices extends GetxController implements DeviceController {
  int online = 0;

  @override
  int availableDevice() => online;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 另一台设备的聊天服务：/ping 回 pong，记下发过来的消息
class _Peer {
  late HttpServer _server;
  final List<Map<String, dynamic>> received = [];

  /// 为 false 时 /ping 回 503，像连不上一样，定时检测会一直当它离线
  bool answersPing = true;

  int get port => _server.port;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      if (request.uri.path == '/ping' && !answersPing) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        return;
      }
      if (request.method == 'POST') {
        received.add(jsonDecode(await utf8.decoder.bind(request).join()));
      }
      request.response.write(request.uri.path == '/ping' ? 'pong' : 'success');
      await request.response.close();
    });
  }

  Future<void> close() => _server.close(force: true);

  List<String?> get types => [for (final message in received) message['msgType']];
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
  test('读出 MainActivity 交过来的文件路径、读取失败个数和文字，忽略不认识的值', () {
    final SharedContent files = SharedContent.fromMap({
      'files': ['/cache/shared/1/a.jpg', 3, null, '/cache/shared/2/b.mp4'],
      'failed': 2,
    });
    expect(files.files, ['/cache/shared/1/a.jpg', '/cache/shared/2/b.mp4']);
    expect(files.failed, 2);
    expect(files.text, isNull);

    final SharedContent text = SharedContent.fromMap({'files': [], 'failed': 0, 'text': 'https://example.com'});
    expect(text.files, isEmpty);
    expect(text.failed, 0);
    expect(text.text, 'https://example.com');

    final SharedContent broken = SharedContent.fromMap({'files': 'x', 'failed': '1', 'text': 1});
    expect(broken.files, isEmpty);
    expect(broken.failed, 0);
    expect(broken.text, isNull);
  });

  group('发出分享的内容', () {
    test('有设备在线：按顺序发出文件，不提示', () async {
      final _Harness h = _Harness(online: 1, known: 1);
      await h.service.handle(const SharedContent(files: ['/a.jpg', '/b.jpg']));
      expect(h.files, ['/a.jpg', '/b.jpg']);
      expect(h.tips, isEmpty);
      expect(h.waits, isEmpty);
    });

    test('只分享了文字：当成文字消息发出去', () async {
      final _Harness h = _Harness(online: 1);
      await h.service.handle(const SharedContent(text: 'https://example.com/a'));
      expect(h.texts, ['https://example.com/a']);
      expect(h.files, isEmpty);
      expect(h.tips, isEmpty);
    });

    test('没有设备在线、列表里也没有设备：不等，照样交给聊天（进聊天记录），提示设备连上后会自动发过去', () async {
      final _Harness h = _Harness();
      await h.service.handle(const SharedContent(files: ['/a.jpg']));
      expect(h.files, ['/a.jpg']);
      expect(h.waits, isEmpty);
      expect(h.tips, [ShareIntentService.noDeviceTip]);
    });

    test('有设备但都显示离线（速享刚回到前台，还没检测到）：先等它们恢复在线再发，恢复了就不提示', () async {
      final _Harness h = _Harness(known: 1, deviceComesOnline: true);
      await h.service.handle(const SharedContent(files: ['/a.jpg']));
      expect(h.events, ['wait', 'send /a.jpg']);
      expect(h.waits, [ShareIntentService.defaultReconnectWait]);
      expect(h.tips, isEmpty);
    });

    test('有设备但都显示离线、等到时间也没恢复：照样发（进聊天记录），提示，不再多等', () async {
      final _Harness h = _Harness(known: 1);
      await h.service.handle(const SharedContent(files: ['/a.jpg']));
      expect(h.events, ['wait', 'send /a.jpg']);
      expect(h.waits, [ShareIntentService.defaultReconnectWait]);
      expect(h.tips, [ShareIntentService.noDeviceTip]);
    });

    test('刚启动时还没有设备在线：先等一等，等待期间设备连上了就不提示', () async {
      final _Harness h = _Harness(
        deviceComesOnline: true,
        graceUntil: DateTime.now().add(const Duration(seconds: 10)),
      );
      await h.service.handle(const SharedContent(files: ['/a.jpg']));
      expect(h.files, ['/a.jpg']);
      expect(h.tips, isEmpty);
      expect(h.waits.single, greaterThan(Duration.zero));
      expect(h.waits.single, lessThanOrEqualTo(const Duration(seconds: 10)));
    });

    test('刚启动时等到时间还没有设备在线，才提示', () async {
      final _Harness h = _Harness(graceUntil: DateTime.now().add(const Duration(seconds: 10)));
      await h.service.handle(const SharedContent(text: 'hello'));
      expect(h.texts, ['hello']);
      expect(h.waits, hasLength(1));
      expect(h.tips, [ShareIntentService.noDeviceTip]);
    });

    test('过了启动时的等待时间就不再等，直接提示', () async {
      final _Harness h = _Harness(graceUntil: DateTime.now().subtract(const Duration(seconds: 1)));
      await h.service.handle(const SharedContent(files: ['/a.jpg']));
      expect(h.waits, isEmpty);
      expect(h.tips, [ShareIntentService.noDeviceTip]);
    });

    test('部分文件读取失败：其余的照样发，提示失败的个数', () async {
      final _Harness h = _Harness(online: 1, unreadable: {'/gone.jpg'});
      await h.service.handle(const SharedContent(files: ['/a.jpg', '/gone.jpg', '/b.jpg'], failed: 1));
      expect(h.files, ['/a.jpg', '/b.jpg']);
      expect(h.tips, [ShareIntentService.partlyFailedTip(2)]);
    });

    test('有文件读取失败、也没有设备在线：一起提示', () async {
      final _Harness h = _Harness();
      await h.service.handle(const SharedContent(files: ['/a.jpg'], failed: 1));
      expect(h.tips, [ShareIntentService.noDevicePartlyFailedTip(1)]);
    });

    test('文件全都读取失败：提示没有发出去，不用等设备', () async {
      final _Harness h = _Harness(
        unreadable: {'/gone.jpg'},
        graceUntil: DateTime.now().add(const Duration(seconds: 10)),
      );
      await h.service.handle(const SharedContent(files: ['/gone.jpg'], failed: 2));
      expect(h.files, isEmpty);
      expect(h.waits, isEmpty);
      expect(h.tips, [ShareIntentService.readFailedTip]);
    });

    test('什么都没有（比如只有空白文字）：提示没有可以发送的内容', () async {
      final _Harness h = _Harness(online: 1);
      await h.service.handle(const SharedContent(text: '  '));
      expect(h.texts, isEmpty);
      expect(h.tips, [ShareIntentService.nothingToSendTip]);
    });
  });

  group('和 MainActivity 之间的调用', () {
    test('启动时取走冷启动攒下的分享并发出，之后的分享交过来直接发', () async {
      final _Harness h = _Harness(online: 1);
      h.activity.pending = [
        {'files': ['/cache/shared/1/a.jpg'], 'failed': 0},
        {'files': [], 'failed': 0, 'text': 'hello'},
      ];
      await h.service.start();
      expect(h.activity.calls, ['take_shares']);
      expect(h.files, ['/cache/shared/1/a.jpg']);
      expect(h.texts, ['hello']);

      final ByteData? reply = await h.activity.invoke('shared', {
        'files': ['/cache/shared/2/b.jpg'],
        'failed': 0,
      });
      expect(_FakeActivity.codec.decodeEnvelope(reply!), isNull);
      expect(h.files, ['/cache/shared/1/a.jpg', '/cache/shared/2/b.jpg']);
      expect(h.tips, isEmpty);
    });

    test('冷启动攒下的分享直接发，不先等设备', () async {
      final _Harness h = _Harness(known: 1, deviceComesOnline: true);
      h.activity.pending = [
        {'files': ['/cache/shared/1/a.jpg'], 'failed': 0},
      ];
      await h.service.start();
      expect(h.events, ['send /cache/shared/1/a.jpg']);
      expect(h.waits, isEmpty);
    });

    test('交过来的分享按顺序发：前一次还在等设备时，后一次排在后面；设备恢复在线后不再等', () async {
      final _Harness h = _Harness(known: 1)..gate = Completer<bool>();
      await h.service.start();
      final Future<ByteData?> first = h.activity.invoke('shared', {
        'files': ['/a.jpg'],
        'failed': 0,
      });
      final Future<ByteData?> second = h.activity.invoke('shared', {
        'files': [],
        'failed': 0,
        'text': 'hello',
      });
      await Future.delayed(const Duration(milliseconds: 50));
      expect(h.events, ['wait']);
      h.gate!.complete(true);
      await Future.wait([first, second]);
      expect(h.events, ['wait', 'send /a.jpg', 'text hello']);
      expect(h.tips, isEmpty);
    });

    test('clip_changed 不处理：不发消息也不提示，别的方法回「没有实现」', () async {
      final _Harness h = _Harness(online: 1);
      await h.service.start();
      final ByteData? clip = await h.activity.invoke('clip_changed', 'copied text');
      expect(_FakeActivity.codec.decodeEnvelope(clip!), isNull);
      expect(h.files, isEmpty);
      expect(h.texts, isEmpty);
      expect(h.tips, isEmpty);
      expect(await h.activity.invoke('send_file', '/a.jpg'), isNull);
      expect(h.files, isEmpty);
    });

    test('取冷启动的分享出错不影响启动，之后的分享照样处理', () async {
      final _Harness h = _Harness(online: 1);
      h.activity.takeError = 'boom';
      await h.service.start();
      await h.activity.invoke('shared', {
        'files': ['/a.jpg'],
        'failed': 0,
      });
      expect(h.files, ['/a.jpg']);
    });
  });

  group('waitForOnlineDevice', () {
    test('已经有设备在线就直接返回', () async {
      final _Devices devices = _Devices()..online = 1;
      expect(await waitForOnlineDevice(devices, const Duration(seconds: 5)), isTrue);
      expect(devices.listeners, 0);
    });

    test('等待期间有设备上线就返回，之后不再监听', () async {
      final _Devices devices = _Devices();
      final Future<bool> waiting = waitForOnlineDevice(devices, const Duration(seconds: 5));
      devices.update();
      devices.online = 1;
      devices.update();
      expect(await waiting.timeout(const Duration(seconds: 1)), isTrue);
      expect(devices.listeners, 0);
    });

    test('到时间还没有设备上线就返回 false，之后不再监听', () async {
      final _Devices devices = _Devices();
      expect(await waitForOnlineDevice(devices, const Duration(milliseconds: 50)), isFalse);
      expect(devices.listeners, 0);
    });
  });

  group('接上真实的聊天和设备控制器', () {
    late Directory temp;
    late DeviceController devices;
    late ChatController chat;
    late _Peer pc;
    late File photo;
    late List<String> tips;

    /// 电脑发来的连接消息。[session] 为 null 时是 2.3.2 及以前的版本，它们不带 sessionId
    JoinMessage join({String? session = 's1'}) {
      return JoinMessage()
        ..deviceId = 'pc'
        ..deviceName = 'PC'
        ..deviceType = DeviceType.windows
        ..addrs = ['127.0.0.1']
        ..messagePort = pc.port
        ..filePort = 13000
        ..sessionId = session;
    }

    /// 设备真的连不上时，[reconnectWait] 默认只等一小会儿，免得每个测试都等满 5 秒。[waits] 记下每次等了多久
    ShareIntentService service({
      DateTime? graceUntil,
      Duration reconnectWait = const Duration(milliseconds: 300),
      List<Duration>? waits,
    }) {
      return ShareIntentService(
        sendFile: chat.sendFileMessageByPath,
        sendText: chat.sendTextMessage,
        onlineDevices: devices.availableDevice,
        knownDevices: () => devices.connectDevice.length,
        waitForDevice: (timeout) {
          waits?.add(timeout);
          return waitForOnlineDevice(devices, timeout);
        },
        notify: tips.add,
        graceUntil: graceUntil,
        reconnectWait: reconnectWait,
      );
    }

    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('anyshare-share-');
      RuntimeEnvir.initEnvirWithPackageName(Config.packageName, appSupportDirectory: temp.path);
      await settings.initSettingStore(temp.path);
      await FileService.start(address: InternetAddress.loopbackIPv4);
      devices = DeviceController();
      await devices.init();
      Get.put(devices);
      chat = Get.put(ChatController());
      photo = File(p.join(temp.path, 'IMG_0001.jpg'))..writeAsBytesSync([1, 2, 3]);
    });
    tearDownAll(() async {
      Get.reset();
      await settings.box!.close();
    });
    setUp(() async {
      devices.connectDevice.clear();
      chat.messageCache.clear();
      chat.messageItems.clear();
      tips = [];
      pc = _Peer();
      await pc.start();
    });
    tearDown(() => pc.close());

    test('没有设备在线时分享：文件进聊天记录，之后第一次连上来的设备收到一次', () async {
      await service().handle(SharedContent(files: [photo.path]));
      expect(tips, [ShareIntentService.noDeviceTip]);
      expect(chat.messageItems, hasLength(1));
      expect(chat.messageCache.single['msgType'], 'file');
      expect(pc.received, isEmpty);

      await chat.handleMessage(join(), []);
      expect(pc.types, ['join', 'file']);
      expect(pc.received.last['fileName'], 'IMG_0001.jpg');
    });

    /// 电脑先连上，再掉线（连不上了，定时检测也当它离线），这时分享
    Future<void> shareWhilePcOffline() async {
      await chat.handleMessage(join(), []);
      pc.answersPing = false;
      // 等正在做的检测做完，免得它把电脑又标成在线
      await Future.delayed(const Duration(milliseconds: 100));
      devices.connectDevice.single.isAlive = false;
      devices.update();
      pc.received.clear();

      await service().handle(SharedContent(files: [photo.path]));
      expect(tips, [ShareIntentService.noDeviceTip]);
      expect(pc.received, isEmpty);
    }

    /// 电脑收到的分享文件消息的 msgId。定时检测也在跑，补发可能不止一次，电脑按 msgId 去重，只显示一条
    Set<Object?> sharedFileIds() => {
          for (final Map<String, dynamic> message in pc.received)
            if (message['msgType'] == 'file' && message['fileName'] == 'IMG_0001.jpg') message['msgId'],
        };

    test('在线过的设备掉线时分享：它重开速享再连上来时收到', () async {
      await shareWhilePcOffline();
      pc.answersPing = true;
      await chat.handleMessage(join(session: 's2'), []);
      expect(pc.types, contains('join'));
      expect(sharedFileIds(), hasLength(1));
    });

    test('在线过的设备掉线时分享：它没重开、又发连接消息连回来时收到', () async {
      await shareWhilePcOffline();
      pc.answersPing = true;
      await chat.handleMessage(join(), []);
      expect(pc.types, contains('join'));
      expect(sharedFileIds(), hasLength(1));
    });

    test('在线过的设备掉线时分享：定时检测发现它又在线时收到', () async {
      await shareWhilePcOffline();
      pc.answersPing = true;
      await devices.checkAlive(devices.connectDevice.single);
      expect(devices.availableDevice(), 1);
      await _eventually(() => sharedFileIds().isNotEmpty);
      await Future.delayed(const Duration(milliseconds: 300));
      expect(sharedFileIds(), hasLength(1));
    });

    /// 电脑其实连得上，速享这边却当它离线（速享在后台时系统不让它联网，定时检测连不上电脑），
    /// 这时从别的应用分享，速享回到前台。返回电脑收到的分享文件消息
    Future<List<Map<String, dynamic>>> shareWhilePcLooksOffline(JoinMessage pcJoin) async {
      await chat.handleMessage(pcJoin, []);
      // 聊天室里先有一条记录：新版本的电脑恢复在线时会补发它，分享的消息正好赶上补发
      chat.sendTextMessage('earlier');
      await _eventually(() => pc.types.contains('text'));
      devices.connectDevice.single.isAlive = false;
      devices.update();
      pc.received.clear();

      final List<Duration> waits = [];
      final Future<void> handling = service(
        reconnectWait: const Duration(seconds: 5),
        waits: waits,
      ).handle(SharedContent(files: [photo.path]));
      await _eventually(() => waits.isNotEmpty);
      await devices.checkAlive(devices.connectDevice.single);
      // 电脑一恢复在线就发，不用等满 5 秒
      await handling.timeout(const Duration(seconds: 3));
      await _eventually(() => sharedFileIds().isNotEmpty);
      await Future.delayed(const Duration(milliseconds: 300));
      expect(tips, isEmpty);
      return [
        for (final Map<String, dynamic> message in pc.received)
          if (message['msgType'] == 'file' && message['fileName'] == 'IMG_0001.jpg') message,
      ];
    }

    test('电脑其实在线、速享这边显示离线时分享：等检测到它在线再当场发，只收到一次，不提示', () async {
      final List<Map<String, dynamic>> shared = await shareWhilePcLooksOffline(join());
      expect(shared, hasLength(1));
      expect(shared.single['history'], isNull);
      // 之前那条作为补发又收到一次，电脑按 msgId 去重
      expect(pc.received.where((m) => m['msgType'] == 'text').single['history'], isTrue);
    });

    test('2.3.2 的电脑（不带 sessionId）其实在线、速享这边显示离线时分享：等它在线后当场发，它也收到', () async {
      final List<Map<String, dynamic>> shared = await shareWhilePcLooksOffline(join(session: null));
      expect(shared, hasLength(1));
      expect(shared.single['history'], isNull);
    });

    test('刚启动时分享、等待期间设备连上了：不提示，设备只收到一次', () async {
      final Future<void> handling = service(
        graceUntil: DateTime.now().add(const Duration(seconds: 10)),
      ).handle(SharedContent(files: [photo.path]));
      // 冷启动时先处理分享，设备过几秒才连上
      await _eventually(() => chat.messageCache.isNotEmpty);
      await chat.handleMessage(join(), []);
      // 设备一连上就不再等，不用等满 10 秒
      await handling.timeout(const Duration(seconds: 3));
      expect(tips, isEmpty);
      expect(pc.types, ['join', 'file']);
    });

    test('有设备在线时分享文件和文字：直接发过去，各一次', () async {
      await chat.handleMessage(join(), []);
      pc.received.clear();
      await service().handle(SharedContent(files: [photo.path]));
      await service().handle(const SharedContent(text: 'https://example.com/a'));
      await _eventually(() => pc.received.length >= 2);
      await Future.delayed(const Duration(milliseconds: 300));
      // 两条消息各自发请求，到达的先后不一定
      expect(pc.types, unorderedEquals(['file', 'text']));
      expect(pc.received.firstWhere((m) => m['msgType'] == 'file')['fileName'], 'IMG_0001.jpg');
      expect(pc.received.firstWhere((m) => m['msgType'] == 'text')['content'], 'https://example.com/a');
      expect(tips, isEmpty);
    });
  });
}
