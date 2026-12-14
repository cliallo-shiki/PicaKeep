// 「源声明了什么能力，就显示什么入口」的判定规则测试（纯数据，不起 Widget 树）。
//
// 覆盖任务书 §5 要求的几类：三种能力的**组合**、探测失败降级、以及
// 「源明确说什么都没有」与「还没探测」这两种必须区分的「空」。
//
// 为什么单测这一层：设置页的 Widget 测试只能反推"界面上有没有某一行"，一旦某行
// 因为长列表没渲染到，失败原因就从"规则错了"变成"没滚到"。规则本身是纯函数，
// 在这里断言输入 → 输出最直接。

import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/comic_source/js_source/models.dart';
import 'package:picakeep/pages/settings/source_account_entries.dart';

/// `observed == true`（读到了源声明的真实能力）。
JsAccountCapability declared({
  bool hasLogin = false,
  String? webviewUrl,
  List<String> cookieFields = const <String>[],
  bool hasCookieValidate = false,
}) =>
    JsAccountCapability(
      hasLogin: hasLogin,
      webviewUrl: webviewUrl,
      cookieFields: cookieFields,
      hasCookieValidate: hasCookieValidate,
    );

void main() {
  group('resolveSourceAccountEntries：按声明的能力组合出入口', () {
    test('只有账密 → 只给账密入口', () {
      expect(resolveSourceAccountEntries(declared(hasLogin: true)),
          const [SourceLoginEntry(SourceLoginEntryKind.password)]);
    });

    test('只有网页登录（nhentai 形态）→ 只给网页入口，不带账密', () {
      final entries = resolveSourceAccountEntries(
          declared(webviewUrl: 'https://nhentai.net/login'));
      expect(entries, const [
        SourceLoginEntry(SourceLoginEntryKind.webview,
            webviewUrl: 'https://nhentai.net/login'),
      ]);
    });

    test('网页 + Cookie、没有账密（ehentai 真实声明）→ 两条都要，且没有账密', () {
      final entries = resolveSourceAccountEntries(declared(
        webviewUrl: 'https://forums.e-hentai.org/index.php?act=Login&CODE=00',
        cookieFields: const ['ipb_member_id', 'ipb_pass_hash', 'igneous', 'star'],
        hasCookieValidate: true,
      ));
      expect(entries.map((e) => e.kind), [
        SourceLoginEntryKind.webview,
        SourceLoginEntryKind.cookies,
      ]);
      // 关键回归点：`login = false` 的源绝不能出现账密表单。
      expect(entries.any((e) => e.kind == SourceLoginEntryKind.password), isFalse);
    });

    test('三种都有 → 顺序固定为 账密 → 网页 → Cookie', () {
      final entries = resolveSourceAccountEntries(declared(
        hasLogin: true,
        webviewUrl: 'https://example.com/login',
        cookieFields: const ['sid'],
      ));
      expect(entries.map((e) => e.kind), [
        SourceLoginEntryKind.password,
        SourceLoginEntryKind.webview,
        SourceLoginEntryKind.cookies,
      ]);
    });

    test('只有 Cookie（没有账密、没有网页）→ 只给 Cookie 入口', () {
      expect(
        resolveSourceAccountEntries(declared(
            cookieFields: const ['sid'], hasCookieValidate: true)),
        const [SourceLoginEntry(SourceLoginEntryKind.cookies)],
      );
    });

    test('声明了 webview 但 url 是空串 → 不给网页入口（空地址开网页只会白屏）', () {
      expect(resolveSourceAccountEntries(declared(webviewUrl: '')), isEmpty);
    });

    test('有 cookieFields 但没有 validate 也算声明了 Cookie 登录入口', () {
      // 校验由弹窗负责提示「无法确认是否成功」，入口本身不该消失。
      expect(
        resolveSourceAccountEntries(declared(cookieFields: const ['sid'])),
        const [SourceLoginEntry(SourceLoginEntryKind.cookies)],
      );
    });
  });

  group('resolveSourceAccountEntries：空 / 不知道 / 探测失败 的三种降级', () {
    test('从未探测（unknown）→ 给账号管理降级入口，不是什么都不给', () {
      expect(
        resolveSourceAccountEntries(const JsAccountCapability.unknown()),
        const [SourceLoginEntry(SourceLoginEntryKind.legacyAccountsPage)],
      );
    });

    test('capability 为 null（拿不到）→ 同样降级到账号管理', () {
      expect(resolveSourceAccountEntries(null),
          const [SourceLoginEntry(SourceLoginEntryKind.legacyAccountsPage)]);
    });

    test('探测失败（maybe，observed == false）→ 降级，不按保守的 hasLogin 画账密表单',
        () {
      final failed = JsAccountCapability.maybe(declaresAccount: true);
      expect(failed.observed, isFalse);
      expect(failed.hasLogin, isTrue); // 保守估计确实是 true
      expect(
        resolveSourceAccountEntries(failed),
        const [SourceLoginEntry(SourceLoginEntryKind.legacyAccountsPage)],
      );
    });

    test('探测过、源明确什么都没声明 → 空表（由界面如实说明，给降级入口反而误导）',
        () {
      expect(resolveSourceAccountEntries(const JsAccountCapability()), isEmpty);
    });
  });

  group('JsAccountCapability 的「未知」与「明确为空」必须能分开', () {
    test('unknown() 的 isUnknown 为真，空声明(false)的为假', () {
      expect(const JsAccountCapability.unknown().isUnknown, isTrue);
      expect(const JsAccountCapability().isUnknown, isFalse);
      // `const JsAccountCapability()` 的默认 observed 是 true：它是「探测过了」。
      expect(const JsAccountCapability().observed, isTrue);
    });

    test('unknown() 不带任何能力字段（不能借机猜测 hasLogin）', () {
      const unknown = JsAccountCapability.unknown();
      expect(unknown.hasLogin, isFalse);
      expect(unknown.webviewUrl, isNull);
      expect(unknown.cookieFields, isEmpty);
      expect(unknown.isEmpty, isTrue);
    });

    test('loggedInWithoutProfile() 是「对源侧已登录、但本地没有资料」的表达', () {
      const logged = JsAccountCapability.loggedInWithoutProfile();
      expect(logged.observed, isTrue);
      expect(logged.isEmpty, isTrue);
    });
  });
}
