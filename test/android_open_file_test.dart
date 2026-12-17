import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:global_repository/global_repository.dart' show ViewMetric;
import 'package:path/path.dart' as p;
import 'package:speed_share/utils/file_util.dart';

const _done = '{"type":0,"message":"done"}';
const _noApp = '{"type":-1,"message":"No APP found to open this file。"}';
const _denied = '{"type":-3,"message":"Permission denied: android.permission.REQUEST_INSTALL_PACKAGES"}';

void main() {
  late Directory temp;
  late List<String?> openedTypes;
  late List<List> permissionRequests;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('anyshare-open-');
    openedTypes = [];
    permissionRequests = [];
  });
  tearDown(() => temp.delete(recursive: true));

  /// 依次返回 [results]，记录每次打开时指定的类型；[grant] 为安装未知应用权限的申请结果。
  Future<void> open(WidgetTester tester, String path, List<String> results, {bool grant = true}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('open_file'), (call) async {
      openedTypes.add(call.arguments['type']);
      return results[openedTypes.length - 1];
    });
    messenger.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/permissions/methods'), (call) async {
      expect(call.method, 'requestPermissions');
      final permissions = call.arguments as List;
      permissionRequests.add(permissions);
      return {for (final permission in permissions) permission: grant ? 1 : 0};
    });
    await tester.pumpWidget(
      ViewMetric(uiWidth: 400, screenWidth: 400, child: const MaterialApp(home: Scaffold())),
    );
    await tester.runAsync(() => FileUtil.openOnAndroid(path));
    await tester.pump();
    await tester.pump();
  }

  Future<void> finishToast(WidgetTester tester) => tester.pump(const Duration(seconds: 5));

  testWidgets('没有应用认领的文件改用“打开方式”，用户选了应用就不提示', (tester) async {
    final file = File(p.join(temp.path, '资料.zip'))..writeAsBytesSync([1]);
    await open(tester, file.path, [_noApp, _done]);
    expect(openedTypes, [null, '*/*']);
    expect(find.textContaining('没有可以打开'), findsNothing);
  });

  testWidgets('“打开方式”里也没有应用时，提示文件的保存位置', (tester) async {
    final file = File(p.join(temp.path, '资料.zip'))..writeAsBytesSync([1]);
    await open(tester, file.path, [_noApp, _noApp]);
    expect(openedTypes, [null, '*/*']);
    expect(find.text('没有可以打开此文件的应用，文件保存在 ${file.path}'), findsOneWidget);
    await finishToast(tester);
  });

  testWidgets('安装包先申请“安装未知应用”权限，允许后重新打开', (tester) async {
    final file = File(p.join(temp.path, '速享.apk'))..writeAsBytesSync([1]);
    await open(tester, file.path, [_denied, _done]);
    expect(permissionRequests, [
      [24],
    ]);
    expect(openedTypes, [null, null]);
    expect(find.textContaining('安装未知应用'), findsNothing);
  });

  testWidgets('不允许安装未知应用时，提示原因且不再打开', (tester) async {
    final file = File(p.join(temp.path, '速享.apk'))..writeAsBytesSync([1]);
    await open(tester, file.path, [_denied], grant: false);
    expect(openedTypes, [null]);
    expect(find.text('需要允许速享安装未知应用，才能安装此安装包'), findsOneWidget);
    await finishToast(tester);
  });

  testWidgets('文件已被删除时直接提示，不交给其他应用', (tester) async {
    await open(tester, p.join(temp.path, '不存在.pdf'), [_done]);
    expect(openedTypes, isEmpty);
    expect(find.text('文件已移动或删除'), findsOneWidget);
    await finishToast(tester);
  });
}
