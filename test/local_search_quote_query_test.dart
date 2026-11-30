// 32 §12 V12/V13：本地搜索必须接受在线搜索的引号查询语法。
//
// 用户路径：本地作品详情页直接点标签 → 详情页按在线语法构造
// `parody:"blue archive"`（该语法对在线正确）→ 本地搜索按空格分词后得到
// `parody:"blue` / `archive"`，任何本地标签都不包含带引号的词 → 必然 0 命中。
// 修复点是**读取侧**规范化（不改详情页、不改在线搜索）：
// `normalizeLocalSearchKeyword` 剥掉引号，下载侧与收藏侧共用同一实现。
//
// V13 用真实 SQLite 收藏库（临时受管根）验证 `LocalFavoritesManager.search`
// 的完整读取路径，而不是只测纯函数；fixture 比 UI 测试轻，但走真实的
// `_matchesFavoriteKeyword` + `getAllComics`。

import 'dart:ffi';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:picakeep/foundation/download_model.dart';
import 'package:picakeep/foundation/local_favorite_group_service.dart';
import 'package:picakeep/foundation/local_favorites.dart';
import 'package:picakeep/foundation/local_search_core.dart';
import 'package:sqlite3/open.dart';

/// `matchesLocalDownloadedItem` 的最小 [DownloadedItem] fixture。
///
/// 与 `local_search_page_scope_test.dart` 的 `_DownloadedFixture` 同形：只实现
/// 搜索会读取的字段，避免触碰封面管线等无关依赖。
class _DownloadedFixture extends DownloadedItem {
  _DownloadedFixture({
    required this.id,
    required this.name,
    required this.tags,
  });

  @override
  final DownloadType type = DownloadType.ehentai;

  @override
  final String id;

  @override
  final String name;

  @override
  final List<String> tags;

  @override
  String get subTitle => '';

  @override
  List<String> get eps => const ['1'];

  @override
  List<int> get downloadedEps => const [1];

  @override
  double? comicSize = 12.0;

  @override
  Map<String, dynamic> toJson() =>
      <String, dynamic>{'id': id, 'name': name, 'tags': tags};

  @override
  Widget createReadingPage({int? ep, int? page}) => const SizedBox.shrink();
}

/// 蓝档案 fixture 的标签集合：值内部含空格，正是引号语法要保护的场景。
const _quoteTags = <String>[
  'parody:blue archive',
  'character:shiroko sunaookami',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  open.overrideFor(
      OperatingSystem.windows,
      () =>
          DynamicLibrary.open('${Directory.current.path}/windows/sqlite3.dll'));

  group('normalizeLocalSearchKeyword 剥引号', () {
    test('带 namespace 的成对引号', () {
      expect(
        normalizeLocalSearchKeyword('parody:"blue archive"'),
        'parody:blue archive',
      );
    });

    test('纯值成对引号', () {
      expect(normalizeLocalSearchKeyword('"blue archive"'), 'blue archive');
    });

    test('无引号保持不变', () {
      expect(normalizeLocalSearchKeyword('parody:blue archive'),
          'parody:blue archive');
    });

    test('空串保持不变', () {
      expect(normalizeLocalSearchKeyword(''), '');
    });

    test('多个/单个引号全部剥掉', () {
      expect(normalizeLocalSearchKeyword('a"b"c'), 'abc');
      expect(normalizeLocalSearchKeyword('a"b'), 'ab');
    });

    test('全角引号同样剥掉（中文输入法）', () {
      expect(
        normalizeLocalSearchKeyword('parody:“blue archive”'),
        'parody:blue archive',
      );
      expect(normalizeLocalSearchKeyword('＂blue archive＂'), 'blue archive');
    });

    test('引号内与整串末尾的 EH 精确后缀 \$ 剥掉', () {
      expect(
        normalizeLocalSearchKeyword('parody:"blue archive\$"'),
        'parody:blue archive',
      );
      expect(
        normalizeLocalSearchKeyword('parody:blue archive\$'),
        'parody:blue archive',
      );
    });

    test('值中间的 \$ 保留（不是 EH 精确后缀）', () {
      expect(normalizeLocalSearchKeyword('price\$5'), 'price\$5');
      expect(normalizeLocalSearchKeyword('a\$b\$c'), 'a\$b\$c');
    });
  });

  group('matchesLocalDownloadedItem 接受引号查询（V12）', () {
    final item = _DownloadedFixture(
      id: 'eh-quote-1',
      name: 'Blue Archive work',
      tags: _quoteTags,
    );

    test('带引号的 namespace 查询命中', () {
      expect(
        matchesLocalDownloadedItem(item, 'parody:"blue archive"'),
        isTrue,
      );
    });

    test('无引号版本同样命中（对照）', () {
      expect(matchesLocalDownloadedItem(item, 'parody:blue archive'), isTrue);
    });

    test('带引号的不存在值不命中', () {
      expect(
        matchesLocalDownloadedItem(item, 'parody:"nonexistent"'),
        isFalse,
      );
    });

    test('纯值引号查询按空格分词命中', () {
      expect(matchesLocalDownloadedItem(item, '"blue archive"'), isTrue);
    });

    test('全角引号与 \$ 精确后缀同样命中', () {
      expect(
        matchesLocalDownloadedItem(item, 'parody:“blue archive”'),
        isTrue,
      );
      expect(
        matchesLocalDownloadedItem(item, 'parody:"blue archive\$"'),
        isTrue,
      );
    });
  });

  group('LocalFavoritesManager.search 接受引号查询（V13）', () {
    final manager = LocalFavoritesManager();
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pk_quote_fav_');
      await LocalFavoriteGroupService.instance.debugReset();
      await LocalFavoriteGroupService.instance.init(
        dataRoots: [root.path],
        groupRootPath: p.join(root.path, 'groups'),
        contextIndexDirectory: p.join(root.path, 'pending-context'),
      );
      await manager.init(dataRoots: [root.path]);
      await manager.createFolder('A');
    });

    tearDown(() async {
      await LocalFavoriteGroupService.instance.dispose();
      await manager.dispose();
      await LocalFavoriteGroupService.instance.debugReset();
      try {
        await root.delete(recursive: true);
      } catch (_) {
        // Windows 上 sqlite 句柄有时仍占用临时目录；不把清理失败当业务失败。
      }
    });

    test('带引号关键词命中同一收藏作品', () async {
      await manager.addComic(
        'A',
        FavoriteItem(
          target: 'fav-quote-1',
          name: 'Blue Archive work',
          coverPath: '',
          author: 'Fixture',
          type: FavoriteType.ehentai,
          tags: _quoteTags,
        ),
      );

      expect(manager.search('parody:"blue archive"'), hasLength(1));
      expect(manager.search('parody:blue archive'), hasLength(1));
      expect(manager.search('parody:"nonexistent"'), isEmpty);
    });
  });
}
