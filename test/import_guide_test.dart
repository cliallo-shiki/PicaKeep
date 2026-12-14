/// 导入指引页（`ImportGuidePage`）的可见路径与执行分支测试。
///
/// 覆盖四条路径：原项目·无已下载 / 原项目·有已下载 / venera·仅数据 /
/// venera·连同目录，以及常见的降级与拦截分支。

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:picakeep/foundation/user_data_transfer.dart';
import 'package:picakeep/foundation/user_data_transfer_venera.dart';
import 'package:picakeep/foundation/venera_import_marker.dart';
import 'package:picakeep/foundation/venera_import_matcher.dart';
import 'package:picakeep/foundation/venera_import_staging.dart';
import 'package:picakeep/pages/settings/import_guide_page.dart';

const _openKey = ValueKey('guide-test-open');
const _nextKey = ValueKey('guide-next');
const _finishKey = ValueKey('guide-finish');

const _welcomeTitle = '把你在别处积累的数据搬进来';
const _kindTitle = '你要导入哪种数据？';
const _packageTitle = '选择数据包';
const _hasDownloadsTitle = '你有原来 app 或本 app 以前需要导入的已下载漫画吗？';
const _modeTitle = '要连同 venera 的下载目录一起接过来吗？';
const _sourceTitle = 'venera 的下载根在哪里？';
const _targetTitle = '本应用的下载目录设哪里？';

VeneraPackage _emptyPackage() => const VeneraPackage(
      folders: <VeneraFolder>[],
      histories: <VeneraHistoryRow>[],
      imageFavorites: <VeneraImageFavoriteRow>[],
      cookieBytes: null,
      sourceData: <String, Uint8List>{},
      sourceKeys: <String>[],
      warnings: <String>[],
    );

Widget _host(ImportGuidePage page, {double textScale = 1}) {
  return MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
      ),
      child: child!,
    ),
    home: Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => ElevatedButton(
            key: _openKey,
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(builder: (_) => page),
            ),
            child: const Text('打开引导'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _open(
  WidgetTester tester,
  ImportGuidePage page, {
  double textScale = 1,
}) async {
  await tester.pumpWidget(_host(page, textScale: textScale));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_openKey));
  await tester.pumpAndSettle();
}

Future<void> _advance(WidgetTester tester) async {
  final next = find.byKey(_nextKey);
  if (next.evaluate().isNotEmpty) {
    await tester.tap(next);
  } else {
    await tester.tap(find.byKey(_finishKey));
  }
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('原项目·无已下载：0→1→2→3→8→9，执行并 pop 回宿主', (tester) async {
    var imported = '';
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async =>
            kind == ImportPackageKind.originalProject
                ? '/tmp/old.picadata'
                : '/tmp/v.venera',
        importOriginalProject: (path) async {
          imported = path;
          return const UserDataTransferResult(
            ok: true,
            message: '全部完成',
            details: <String>['设置已写入', '历史合并 3 条'],
          );
        },
      ),
    );

    expect(find.text(_welcomeTitle), findsOneWidget);
    await _advance(tester);
    expect(find.text(_kindTitle), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(_nextKey)).onPressed,
      isNull,
      reason: '未选类型不能继续',
    );

    await _tap(tester, 'import-guide-kind-original');
    await _advance(tester);
    expect(find.text(_packageTitle), findsOneWidget);
    await _tap(tester, 'import-guide-pick-package');
    expect(find.text('old.picadata'), findsOneWidget);

    await _advance(tester);
    expect(find.text(_hasDownloadsTitle), findsOneWidget);
    expect(find.text('去设置本应用下载目录'), findsNothing);
    await _tap(tester, 'import-guide-has-downloads-no');

    await _advance(tester);
    expect(find.text('导入完成'), findsOneWidget);
    expect(find.text('全部完成'), findsOneWidget);
    expect(find.text('设置已写入'), findsOneWidget);
    expect(find.text('历史合并 3 条'), findsOneWidget);
    expect(imported, '/tmp/old.picadata');

    await _tap(tester, 'import-guide-result-finish');
    expect(find.byKey(_openKey), findsOneWidget, reason: '完成后回宿主');
    expect(tester.takeException(), isNull);
  });

  testWidgets('原项目·有已下载：0→1→2→3→4，第 4 步出现目录引导按钮', (tester) async {
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/old.picadata',
        importOriginalProject: (_) async =>
            const UserDataTransferResult(ok: false, message: '失败'),
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-original');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-has-downloads-yes');

    // 选「有」后路径从 4 步变 5 步：当前仍在「是否有已下载」步，按钮回到继续。
    expect(find.byKey(_nextKey), findsOneWidget);
    await _advance(tester);
    expect(
      find.byKey(const ValueKey('import-guide-open-download-guide')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('venera·仅数据：0→1→2→5→8→9，不显示覆盖统计', (tester) async {
    var veneraImported = '';
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/v.venera',
        readPackageBytes: (path) async => Uint8List(0),
        decodeVenera: (bytes) async => _emptyPackage(),
        importVeneraPackage: (path) async {
          veneraImported = path;
          return const UserDataTransferResult(
            ok: true,
            message: '包内数据已写入',
            details: <String>['收藏 2 个'],
          );
        },
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-venera');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);

    expect(find.text(_modeTitle), findsOneWidget);
    expect(find.byKey(_finishKey), findsOneWidget);
    // 骨架最后一步的按钮不受 canAdvance 控制：未选模式时点它会被拦在原地。
    await tester.tap(find.byKey(_finishKey));
    await tester.pumpAndSettle();
    expect(find.text('请先选择导入模式'), findsOneWidget);
    expect(find.text(_modeTitle), findsOneWidget, reason: '仍在模式步，未进入执行');
    await _tap(tester, 'import-guide-mode-data-only');

    await _advance(tester);
    expect(find.text('导入完成'), findsOneWidget);
    expect(find.text('包内数据已写入'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('import-guide-result-covered')),
      findsNothing,
      reason: '仅数据分支不生成暂存库，不显示覆盖统计',
    );
    expect(veneraImported, '/tmp/v.venera');
    expect(tester.takeException(), isNull);
  });

  testWidgets('venera·连同目录：0→1→2→5→6→7→8→9，统计与应用目录都生效',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    String? appliedTarget;
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/v.venera',
        pickDirectory: (context, {
          required String title,
          String? initialPath,
        }) async =>
            title.contains('venera') ? '/tmp/venera-root' : '/tmp/app-root',
        readPackageBytes: (path) async => Uint8List(0),
        decodeVenera: (bytes) async => _emptyPackage(),
        importVeneraPackage: (path) async =>
            const UserDataTransferResult(ok: true, message: '包内数据已写入'),
        buildVeneraStaging: ({
          required String rootPath,
          required Map<String, VeneraCoveredItem> coverageIndex,
          void Function(int done, int total)? onProgress,
        }) async {
          onProgress?.call(0, 3);
          onProgress?.call(3, 3);
          return const VeneraStagingResult(
            total: 3,
            covered: 2,
            uncovered: 1,
            warnings: <String>['大小统计失败 1 个'],
          );
        },
        applyDownloadRoot: (context, path) async {
          appliedTarget = path;
          return true;
        },
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-venera');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-mode-with-dir');
    await _advance(tester);

    expect(find.text(_sourceTitle), findsOneWidget);
    await _tap(tester, 'import-guide-browse-source');
    expect(find.text('/tmp/venera-root'), findsOneWidget);
    await _advance(tester);

    expect(find.text(_targetTitle), findsOneWidget);
    await tester.tap(find.byKey(_finishKey));
    await tester.pumpAndSettle();
    expect(find.text('请先选择本应用下载目录'), findsOneWidget);
    expect(find.text(_targetTitle), findsOneWidget, reason: '仍在目标目录步');
    await _tap(tester, 'import-guide-browse-target');
    expect(find.text('/tmp/app-root'), findsOneWidget);
    expect(
      find.textContaining('与 venera 下载根不同，可以继续'),
      findsOneWidget,
    );

    await _advance(tester);
    expect(find.text('导入完成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('import-guide-result-covered')),
      findsOneWidget,
    );
    expect(find.textContaining('已覆盖 2 条'), findsOneWidget);
    expect(find.textContaining('未覆盖 1 条'), findsOneWidget);
    expect(find.textContaining('大小统计失败 1 个'), findsOneWidget);
    expect(appliedTarget, '/tmp/app-root');
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(kVeneraStagingRootPrefsKey),
      '/tmp/venera-root',
      reason: '暂存根要落盘，否则重启后覆盖标记全部失效',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('venera·连同目录：目标与源相同 → 禁止继续并提示', (tester) async {
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/v.venera',
        pickDirectory: (context, {
          required String title,
          String? initialPath,
        }) async =>
            '/tmp/same-root',
        readPackageBytes: (path) async => Uint8List(0),
        decodeVenera: (bytes) async => _emptyPackage(),
        importVeneraPackage: (path) async =>
            const UserDataTransferResult(ok: true, message: '包内数据已写入'),
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-venera');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-mode-with-dir');
    await _advance(tester);
    await _tap(tester, 'import-guide-browse-source');
    await _advance(tester);

    await _tap(tester, 'import-guide-browse-target');
    await tester.tap(find.byKey(_finishKey));
    await tester.pumpAndSettle();
    expect(find.text('不能和 venera 下载目录选同一个位置'), findsOneWidget);
    expect(find.text(_targetTitle), findsOneWidget, reason: '仍在目标目录步');
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp + 1.8 倍字号：venera 连同目录路径不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/v.venera',
        pickDirectory: (context, {
          required String title,
          String? initialPath,
        }) async =>
            title.contains('venera') ? '/tmp/venera-root' : '/tmp/app-root',
      ),
      textScale: 1.8,
    );
    expect(tester.takeException(), isNull);
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-venera');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-mode-with-dir');
    await _advance(tester);
    await _tap(tester, 'import-guide-browse-source');
    await _advance(tester);
    await _tap(tester, 'import-guide-browse-target');
    expect(tester.takeException(), isNull);
  });

  testWidgets('原项目·未回答已下载问题：点开始导入被拦在原地', (tester) async {
    var imported = false;
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/old.picadata',
        importOriginalProject: (path) async {
          imported = true;
          return const UserDataTransferResult(ok: true, message: 'x');
        },
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-original');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    expect(find.text(_hasDownloadsTitle), findsOneWidget);

    await tester.tap(find.byKey(_finishKey));
    await tester.pumpAndSettle();
    expect(
      find.text('请先回答「有没有以前需要导入的已下载漫画」'),
      findsOneWidget,
    );
    expect(imported, isFalse, reason: '必填项缺失不得进入执行');
    expect(tester.takeException(), isNull);
  });

  testWidgets('首步系统返回：直接 pop 回宿主，不弹退出确认', (tester) async {
    await _open(
      tester,
      ImportGuidePage(pickPackageFile: (context, kind) async => null),
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(_welcomeTitle), findsNothing);
    expect(find.byKey(_openKey), findsOneWidget);
    expect(find.text('退出引导？'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('venera·暂存库构建失败：不中断，仍应用下载目录并显示警告', (tester) async {
    String? appliedTarget;
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/v.venera',
        pickDirectory: (context, {
          required String title,
          String? initialPath,
        }) async =>
            title.contains('venera') ? '/tmp/venera-root' : '/tmp/app-root',
        readPackageBytes: (path) async => Uint8List(0),
        decodeVenera: (bytes) async => _emptyPackage(),
        importVeneraPackage: (path) async =>
            const UserDataTransferResult(ok: true, message: '包内数据已写入'),
        buildVeneraStaging: ({
          required String rootPath,
          required Map<String, VeneraCoveredItem> coverageIndex,
          void Function(int done, int total)? onProgress,
        }) async {
          throw StateError('磁盘不可写');
        },
        applyDownloadRoot: (context, path) async {
          appliedTarget = path;
          return true;
        },
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-venera');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-mode-with-dir');
    await _advance(tester);
    await _tap(tester, 'import-guide-browse-source');
    await _advance(tester);
    await _tap(tester, 'import-guide-browse-target');
    await _advance(tester);

    expect(
      find.text('导入完成'),
      findsOneWidget,
      reason: '包内数据已成功，不因暂存库失败整体失败',
    );
    expect(find.textContaining('生成暂存库失败'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('import-guide-result-covered')),
      findsNothing,
      reason: '暂存库没建成时不显示覆盖统计（0/0 会误导）',
    );
    expect(appliedTarget, '/tmp/app-root', reason: '下载目录设置不跟着放弃');
    expect(tester.takeException(), isNull);
  });

  testWidgets('原项目导入抛异常：结果页显示失败与原因', (tester) async {
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/old.picadata',
        importOriginalProject: (path) async => throw StateError('包已损坏'),
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-original');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-has-downloads-no');
    await _advance(tester);

    expect(find.text('导入失败'), findsOneWidget);
    expect(find.textContaining('包已损坏'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('venera·解码失败：包内数据仍导入并记警告', (tester) async {
    var veneraImported = false;
    await _open(
      tester,
      ImportGuidePage(
        pickPackageFile: (context, kind) async => '/tmp/v.venera',
        readPackageBytes: (path) async => throw StateError('不是有效压缩包'),
        decodeVenera: (bytes) async => _emptyPackage(),
        importVeneraPackage: (path) async {
          veneraImported = true;
          return const UserDataTransferResult(ok: true, message: '包内数据已写入');
        },
      ),
    );
    await _advance(tester);
    await _tap(tester, 'import-guide-kind-venera');
    await _advance(tester);
    await _tap(tester, 'import-guide-pick-package');
    await _advance(tester);
    await _tap(tester, 'import-guide-mode-data-only');
    await _advance(tester);

    expect(find.text('导入完成'), findsOneWidget);
    expect(find.textContaining('读取数据包失败'), findsOneWidget);
    expect(veneraImported, isTrue);
    expect(tester.takeException(), isNull);
  });
}
