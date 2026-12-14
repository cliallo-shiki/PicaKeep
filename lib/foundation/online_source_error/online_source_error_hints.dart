/// 网络层写入 `Res.errorMessage` 的**中文提示常量**。
///
/// ## 为什么要有这一层
///
/// 同一个 HTTP 状态码可能对应完全不同的真实原因：`200` 既可能是正常详情页，
/// 也可能是年龄确认页、Cloudflare 挑战页或改版后的未知页面；`403` 既可能是
/// 权限限制，也可能是站点下线旧接口。状态码本身分辨不了，只有**抓到响应的
/// 网络层**能分辨。
///
/// 本项目的公共契约（`Res` / `ResErrorCode`）冻结，不能为一个展示细分新增字段，
/// 因此网络层把判定结果写成这里的中文常量放进 `Res.errorMessage`，映射层
/// （`online_source_error.dart`）再**精确匹配**常量还原出分类。
///
/// ## 约束
///
/// - 只放常量，不做逻辑；本文件必须保持纯 Dart（禁止 Flutter / pages 依赖）。
/// - 网络层必须**原样**返回这些字符串，不得改写、拼接前缀或翻译后再写入，
///   否则精确匹配会静默失效（200 年龄门/挑战/改版会全部落成「页面结构无法识别」）。
/// - 新增源的前缀按 `源名 + 现象` 命名，避免跨源同文案造成误判。
abstract final class OnlineSourceErrorHints {
  /// 详情/阅读请求拿到的是年龄确认页（站点匿名访问 18+ 作品时的 200 页面）。
  static const nhentaiAgeGate = 'NH 返回年龄确认页（缺少 age_verified 凭据）';

  /// 详情/阅读请求拿到的是 Cloudflare 人机验证页。
  static const nhentaiChallenge = 'NH 返回 Cloudflare 人机验证页';

  /// 详情/阅读请求拿到的是 200，但页面不是作品页（站点改版 / 结构未知）。
  static const nhentaiStructureChanged = 'NH 返回的页面不是作品页（站点可能改版）';

  /// 站点返回 403 且明确要求改用新 API（旧接口已下线）。
  static const nhentaiLegacyEndpoint = 'NH 旧接口已下线，站点要求使用新 API';
}
