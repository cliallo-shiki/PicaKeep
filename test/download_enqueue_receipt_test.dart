import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:picakeep/foundation/app.dart';
import 'package:picakeep/foundation/online_download_manager.dart';
import 'package:picakeep/foundation/download_enqueue_receipt.dart';
import 'package:picakeep/network/eh_network/eh_models.dart';
import 'package:picakeep/network/nhentai_network/models.dart';
import 'package:sqlite3/open.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => p.join(root, 'cache');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'gallery receipts atomically deduplicate, persist and reject failed save without losing accepted task',
      () async {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows,
          () => DynamicLibrary.open(
              p.join(Directory.current.path, 'windows', 'sqlite3.dll')));
    }
    final root = await Directory.systemTemp.createTemp('pk062_receipt_');
    final oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await App.init(dataPathOverride: p.join(root.path, 'data'));
    final manager = OnlineDownloadManager.instance;
    manager.pauseAll();
    NhentaiComic comic(String id) => NhentaiComic(
        id,
        'Neutral',
        '',
        '',
        {
          'Pages': ['3']
        },
        false,
        ['', '', ''],
        [],
        '');
    try {
      final concurrent = await Future.wait([
        manager.enqueueNhentai(comic('6201')),
        manager.enqueueNhentai(comic('6201'))
      ]);
      expect(
          concurrent.map((r) => (r.subData as DownloadEnqueueReceipt).status),
          [DownloadEnqueueStatus.added, DownloadEnqueueStatus.existing]);
      final eh = await manager.enqueueEhentai(Gallery(
          'Neutral',
          'manga',
          '',
          '',
          0,
          null,
          '',
          {},
          [],
          {},
          false,
          'https://e-hentai.org/g/6202/fixture/',
          '3',
          20,
          [],
          'jpg',
          100,
          null));
      expect((eh.subData as DownloadEnqueueReceipt).status,
          DownloadEnqueueStatus.added);
      expect(manager.tasks.length, 2);
      await manager.loadQueue();
      expect(manager.tasks.length, 2);
      expect(manager.tasks.every((t) => t.paused), isTrue);
      final queue = File(p.join(root.path, 'download', 'download_queue.json'));
      await queue.delete();
      await Directory(queue.path).create();
      final failed = await manager.enqueueNhentai(comic('6203'));
      expect(failed.error, isTrue);
      expect(manager.tasks.length, 2);
      expect(manager.tasks.any((t) => t.taskId == 'nhentai6203'), isFalse);
    } finally {
      PathProviderPlatform.instance = oldPaths;
      await root.delete(recursive: true);
    }
  });
}
