import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:global_repository/global_repository.dart' show ViewMetric;
import 'package:path/path.dart' as p;
import 'package:responsive_framework/responsive_framework.dart';
import 'package:settings/settings.dart' as settings;
import 'package:speed_share/common/common.dart';
import 'package:speed_share/controllers/controllers.dart';
import 'package:speed_share/generated/app_localizations.dart';
import 'package:speed_share/models/models.dart';
import 'package:speed_share/modules/message_item/broswer_file_item.dart';
import 'package:speed_share/modules/message_item/file_item.dart';
import 'package:speed_share/modules/share_chat_window.dart';
import 'package:speed_share/services/chat_service.dart';
import 'package:speed_share/services/file_service.dart';

class _Devices extends GetxController implements DeviceController {
  @override
  int availableDevice() => 1;
  @override
  String get deviceName => 'desktop';
  @override
  String get uniqueKey => 'test';
  @override
  DeviceType get deviceType => DeviceType.windows;
  @override
  List<String> get addrs => ['127.0.0.1'];
  @override
  void sendToAll(Map<String, dynamic> data) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PickerChat extends ChatController {
  final selections = <List<String>>[];

  @override
  Future<void> sendFileMessageByXFiles(List<XFile> files) async {
    selections.add(files.map((file) => file.path).toList());
  }
}

class _LocalHttp extends HttpOverrides {}

Widget _app(Widget child) => GetMaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: ResponsiveBreakpoints.builder(
    breakpoints: const [Breakpoint(start: 0, end: double.infinity, name: DESKTOP)],
    child: ViewMetric(uiWidth: 800, screenWidth: 800, child: Material(child: child)),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late DownloadController downloads;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('anyshare-');
    await settings.initSettingStore(temp.path);
    await FileService.start(address: InternetAddress.loopbackIPv4);
  });
  tearDownAll(() async {
    await FileService.dispose();
    await settings.box!.close();
    await temp.delete(recursive: true);
  });
  setUp(() {
    Get.put<DeviceController>(_Devices());
    Get.put(SettingController()..savePath = temp.path);
    downloads = Get.put(DownloadController());
  });
  tearDown(() => Get.reset());

  testWidgets('图片和视频按扩展名多选，文件不限类型，取消不发送', (tester) async {
    final chat = _PickerChat();
    Get.put<ChatController>(chat);
    final filters = <List>[];
    var selection = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/file_selector'),
      (call) async {
        expect(call.arguments['multiple'], isTrue);
        filters.add(call.arguments['acceptedTypeGroups']);
        return selection;
      },
    );
    await tester.pumpWidget(_app(const ShareChatV2()));
    Future<void> pick(String label, List<String> paths) async {
      selection = paths;
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await pick('图片', ['a.JPG', 'b.png']);
    await pick('视频', ['c.MOV', 'd.mp4']);
    await pick('文件', ['e.txt']);
    await pick('图片', []);
    expect(filters[0].single['extensions'], containsAll(['jpg', 'png']));
    expect(filters[1].single['extensions'], containsAll(['mov', 'mp4']));
    expect(filters[2], isEmpty);
    expect(chat.selections, [
      ['a.JPG', 'b.png'],
      ['c.MOV', 'd.mp4'],
      ['e.txt'],
    ]);
  });

  test('本机传输保留原文件名和内容，重复点击只下载一次，失败可重试', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final chat = Get.put(ChatController());
      final files = [
        File(p.join(temp.path, '图片 #1 100%.JPG'))..writeAsBytesSync([1, 2, 3]),
        File(p.join(temp.path, '视频 (2).MP4'))..writeAsBytesSync([4, 5, 6]),
      ];
      final base = 'http://127.0.0.1:${FileService.port}';
      final url = '$base/${FileService.urlFor(files.first.path)}';
      expect(await downloads.downloadFile(url, temp.path), isNull);
      await chat.sendFileMessageByXFiles(files.map((f) => XFile(f.path)).toList());
      expect(chat.messageCache.map((m) => m['fileName']), files.map((f) => p.basename(f.path)));
      for (final file in files) {
        final link = '$base/${FileService.urlFor(file.path)}';
        final result = downloads.downloadFile(link, temp.path);
        expect(downloads.downloadFile(link, temp.path), same(result));
        expect(downloads.progress[link]!.path, isNull);
        final saved = await result;
        expect(saved, isNotNull);
        expect(p.basename(saved!), contains('(1)'));
        expect(File(saved).readAsBytesSync(), file.readAsBytesSync());
        expect(downloads.progress[link]!.path, saved);
        expect(downloads.getProgress(link), 1);
        expect(await downloads.downloadFile(link, temp.path), saved);
      }
    }, _LocalHttp());
  });

  test('同时接收两份同名文件时，各自保留正确的内容和路径', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final links = <String>[];
      for (final value in ['a', 'b']) {
        final file = File(p.join(temp.path, value, '同名.txt'));
        await file.create(recursive: true);
        await file.writeAsString(value);
        final route = await FileService.addFile(file.path);
        links.add('http://127.0.0.1:${FileService.port}/$route');
      }
      final paths = await Future.wait(links.map((link) => downloads.downloadFile(link, temp.path)));
      expect(paths.toSet(), hasLength(2));
      expect(paths.map((path) => File(path!).readAsStringSync()), ['a', 'b']);
      expect(links.map((link) => downloads.getInfo(link).path), paths);
    }, _LocalHttp());
  });

  test('浏览器上传完成后按消息标识记录实际保存路径', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      await ChatService.start(address: InternetAddress.loopbackIPv4);
      addTearDown(ChatService.dispose);
      final client = HttpClient();
      addTearDown(client.close);
      const name = '网页上传 #1.png';
      const key = 'web-456';
      final original = File('web/favicon.png').readAsBytesSync();
      File(p.join(temp.path, name)).writeAsStringSync('existing');
      final request = await client.post('127.0.0.1', ChatService.port!, ServerRoutes.uploadFile);
      request.headers.set('filename', base64Encode(utf8.encode(name)));
      request.headers.set('blob', key);
      request.contentLength = original.length;
      request.add(original);
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 200);
      final saved = downloads.getInfo(key);
      expect(saved.progress, 1);
      expect(saved.path, p.join(temp.path, '网页上传 #1(1).png'));
      expect(File(saved.path!).readAsBytesSync(), original);
      expect(File(p.join(temp.path, name)).readAsStringSync(), 'existing');
    }, _LocalHttp());
  });

  testWidgets('点击未下载的图片时先按分类保存，再用系统应用打开', (tester) async {
    final chat = Get.put(ChatController());
    Get.find<SettingController>().enableFileClassify = true;
    const name = '新照片 #2 50%.PNG';
    final original = File('web/favicon.png').copySync(p.join(temp.path, name));
    await tester.runAsync(() => chat.sendFileMessageByPath(original.path));
    final message = FileMessage.fromJson(chat.messageCache.single)..url = 'http://127.0.0.1:${FileService.port}';
    late Completer<String> opened;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('open_file'), (call) async {
      opened.complete(call.arguments['file_path']);
      return '{"type":0,"message":"done"}';
    });
    await tester.pumpWidget(_app(FileItem(sendByUser: false, info: message)));
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('在文件夹中打开'), findsNothing);
    await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        opened = Completer<String>();
        await tester.tap(find.byType(Image));
        final path = await opened.future.timeout(const Duration(seconds: 5));
        expect(path, p.join(temp.path, '图片', name));
        expect(File(path).readAsBytesSync(), original.readAsBytesSync());
        await precacheImage(ResizeImage(FileImage(File(path)), width: 100), tester.element(find.byType(FileItem)));
      }, _LocalHttp()),
    );
    await tester.pump();
    expect(find.text('打开'), findsOneWidget);
    expect(find.text('在文件夹中打开'), findsOneWidget);
  });

  for (final browser in [false, true]) {
    testWidgets('${browser ? "浏览器" : "客户端"}来图写完后用实际保存路径打开，并显示文件夹按钮', (tester) async {
      Get.put(ChatController());
      const name = '合照 #1.JPG';
      const base = 'http://127.0.0.1:13000';
      final key = browser ? 'web-123' : '$base/${Uri.encodeComponent(name)}';
      final saved = p.join(temp.path, '合照 #1(${browser ? 2 : 1}).JPG');
      File('web/favicon.png').copySync(saved);
      final info = DownloadInfo()..progress = 0.5;
      downloads.progress[key] = info;
      final opened = <String>[];
      late Completer<void> launch;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('open_file'), (call) async {
        opened.add(call.arguments['file_path']);
        launch.complete();
        return '{"type":0,"message":"done"}';
      });
      await tester.pumpWidget(
        _app(
          Center(
            child: SizedBox(
              width: 240,
              child: browser
                  ? BroswerFileItem(
                      sendByUser: false,
                      info: BrowserFileMessage(fileName: name, blob: key),
                    )
                  : FileItem(
                      sendByUser: false,
                      info: FileMessage(fileName: name, filePath: '/$name')..url = base,
                    ),
            ),
          ),
        ),
      );
      expect(find.text('在文件夹中打开'), findsNothing);
      await tester.runAsync(
        () =>
            precacheImage(ResizeImage(FileImage(File(saved)), width: 100), tester.element(find.byType(Material).first)),
      );
      info
        ..progress = 1
        ..path = saved;
      downloads.update();
      await tester.pump();
      expect(find.text('在文件夹中打开'), findsOneWidget);
      expect(find.text('复制链接'), browser ? findsNothing : findsOneWidget);
      for (final target in [find.text('打开'), find.byType(Image)]) {
        await tester.runAsync(() async {
          launch = Completer<void>();
          await tester.tap(target);
          await launch.future.timeout(const Duration(seconds: 3));
        });
        await tester.pump();
      }
      expect(opened, [saved, saved]);
    });
  }
}
