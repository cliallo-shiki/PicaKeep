/// 多选选中框的**几何常量**（007 号计划）。
///
/// 背景（已核实的几何事实）：「已下载」页与「下载队列」页的选中反馈都是同一份
/// 覆盖层 —— `color: primary @0.22` + `Border.all(primary, 1.6)` + 垂直
/// `0.14→0.28` 渐变 —— 两者都写在 `ClipRRect(circular(16))` **内部**的
/// `Positioned.fill` 里，且装饰层圆角同为 16，与外轮廓**逐像素重合**。
///
/// 两个后果：
/// 1. `Border.all` 以路径中线为基准向两侧各铺一半，向外的 0.8px 落在裁切范围
///    之外被**整条切掉**（直边剩约 0.8px，圆角处更窄甚至被吃掉）；
/// 2. 框与卡片外轮廓之间**零留白**，视觉上"没包住"。
///
/// 修法：把装饰层内缩 [kSelectionInset] 并同步减小圆角到 [kSelectionRadius]，
/// 使描边完整落在裁切范围内、框与卡片之间露出卡片底色形成留白。
///
/// **这不是选中框组件**，只是被两页共享的两个数值 —— 抽公共组件是 007 明确
/// 排除的范围扩张。但数值本身必须共享：只改一处会让两页不一致，用户立刻能看出来。
library;

/// 选中装饰层相对卡片外轮廓的内缩量（逻辑像素）。
const double kSelectionInset = 3;

/// 卡片外轮廓圆角（与两处 `ClipRRect(BorderRadius.circular(16))` 对应）。
const double kSelectionOuterRadius = 16;

/// 选中装饰层圆角：外轮廓圆角减去内缩量，保证两者视觉同心。
const double kSelectionRadius = kSelectionOuterRadius - kSelectionInset;
