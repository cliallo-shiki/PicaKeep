part of pica_reader;

extension PageControllerExtension on PageController {
  void animatedJumpToPage(int page) {
    final current = this.page?.round() ?? 0;
    if ((current - page).abs() > 1) {
      jumpToPage(page > current ? page - 1 : page + 1);
    }
    animateToPage(page,
        duration: const Duration(milliseconds: 300), curve: Curves.ease);
  }

  void jumpByDeviceType(int page) {
    if (StateController.find<ComicReadingPageLogic>().mouseScroll) {
      jumpToPage(page);
    } else {
      animatedJumpToPage(page);
    }
  }
}

class ComicReadingPageLogic extends StateController {
  ///控制页面, 用于非从上至下(连续)阅读方式
  late PageController pageController;

  ///用于从上至下(连续)阅读方式, 跳转至指定项目
  var itemScrollController = ItemScrollController();

  ///用于从上至下(连续)阅读方式, 获取当前滚动到的元素的序号
  var itemScrollListener = ItemPositionsListener.create();

  ///用于从上至下(连续)阅读方式, 控制滚动
  var scrollController = ScrollController(keepScrollOffset: true);

  ///用于从上至下(连续)阅读方式, 获取放缩大小
  int get activePhotoControllerIndex {
    if (readingMethod == ReadingMethod.topToBottomContinuously) return 0;
    if (readingMethod.isTwoPage) {
      return pageController.hasClients
          ? pageController.page!.round()
          : (singlePageForFirstScreen ? index ~/ 2 + 1 : (index + 1) ~/ 2);
    }
    return index;
  }

  PhotoViewController get photoViewController =>
      ensurePhotoViewController(activePhotoControllerIndex);

  var photoViewControllers = <int, PhotoViewController>{};
  final readerViewportKey = GlobalKey();
  final failureDiagnosticsSession = ReaderFailureDiagnosticsSession();

  /// Resolved page sizes keyed by the reader resource key (053). Pages
  /// recycled above the continuous viewport reuse them on rebuild.
  final pageSizeHints = <String, Size>{};

  final _originalPreloads = <String, VoidCallback>{};

  /// Primes the following pages after a page turn. Runs post-frame so the
  /// viewport is laid out and its image configuration is available.
  void _scheduleOriginalPreloadWindow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (readerViewportKey.currentContext == null) return;
      _precacheOriginalWindow(
          data, order, List<String>.unmodifiable(urls), index - 1);
    });
  }

  void _clearOriginalPreloads() {
    for (final detach in _originalPreloads.values.toList()) {
      detach();
    }
    _originalPreloads.clear();
  }

  void _precacheOriginalWindow(
      ReadingData source, int episode, List<String> pages, int current) {
    // Base window only: the setting's page count. The upstream extra 3 pages
    // were gated on ImageManager.haveTask, which is now a hollow stub whose
    // haveTask is hard-coded false, so the expression had degenerated into an
    // unconditional +3 full-resolution decodes on every scroll. Reinstating the
    // bonus needs a real cross-source busy/idle observation (in-flight decodes,
    // transfer pressure); until such a signal exists, the window stays at base.
    final count = math.max(0, int.tryParse(appdata.settings[28]) ?? 0);
    for (var page = math.max(0, current + 1);
        page < pages.length && page <= current + count;
        page++) {
      final key = _readerResourceKey(source, episode, page, pages[page]);
      if (_originalPreloads.containsKey(key)) continue;
      final provider = source.createOriginalImageProvider(
          episode, page, pages[page],
          abortSignal: imageAbortSignal);
      _startOriginalPreload(key, provider);
    }
  }

  void _startOriginalPreload(String key, ImageProvider provider) {
    // The preload reuses the visible viewport's image configuration so its SDK
    // cache key matches the one the widget itself will request.
    final viewportContext = readerViewportKey.currentContext;
    if (viewportContext == null) return;
    final configuration = createLocalImageConfiguration(viewportContext);
    ImageStream? stream;
    ImageStreamListener? listener;
    var detached = false;
    void detach() {
      if (detached) return;
      detached = true;
      if (stream != null && listener != null) {
        stream!.removeListener(listener!);
      }
      if (identical(_originalPreloads[key], detach)) {
        _originalPreloads.remove(key);
      }
    }

    _originalPreloads[key] = detach;
    Future<void> start() async {
      try {
        final sdkKey = await provider.obtainKey(configuration);
        if (detached) return;
        final status = PaintingBinding.instance.imageCache.statusForKey(sdkKey);
        // Let ordinary SDK cache ownership deduplicate warm or active pages.
        // After eviction, the next window is free to preload the file again.
        if (status.keepAlive || status.live || status.pending) {
          detach();
          return;
        }
        stream = provider.resolve(configuration);
        listener = ImageStreamListener((info, synchronous) {
          info.dispose();
          // Give a visible widget a frame to acquire the ordinary SDK entry.
          WidgetsBinding.instance.addPostFrameCallback((_) => detach());
        }, onError: (Object error, StackTrace? stack) => detach());
        stream!.addListener(listener!);
      } catch (_) {
        detach();
      }
    }

    unawaited(start());
  }

  @override
  void dispose() {
    _clearOriginalPreloads();
    failureDiagnosticsSession.dispose();
    super.dispose();
  }

  final nativePixelScales = <int, double>{};
  final _transformSubscriptions =
      <StreamSubscription<PhotoViewControllerValue>>[];

  PhotoViewController ensurePhotoViewController(int index) {
    return photoViewControllers.putIfAbsent(index, () {
      final controller = ReaderPhotoViewController();
      return controller;
    });
  }

  void probeScale(int key, double scale) {
    nativePixelScales[key] = scale;
  }

  /// The native scale of the page the settings action would zoom: continuous
  /// mode publishes to `-index`, every other layout to the active pan
  /// controller. Read-only: it never creates a controller nor starts loading.
  double? get nativePixelScale {
    final scaleKey = readingMethod == ReadingMethod.topToBottomContinuously
        ? -index
        : activePhotoControllerIndex;
    return nativePixelScales[scaleKey];
  }

  void showNativePixels() {
    // Keep the old order: take the controller first, then read the scale.
    // Reordering would change when an absent page creates its controller.
    final controller = photoViewController;
    final scale = nativePixelScale;
    if (scale != null) controller.scale = scale;
  }

  ListenVolumeController? listenVolume;

  ScrollManager? scrollManager;

  String? errorMessage;
  bool isLoadingInfo = false;
  int chapterLoadRequestId = 0;
  int? loadingOrder;
  int? previousImageCacheMaximumSizeBytes;
  int? previousImageCacheMaximumSize;

  /// 本次阅读会话内的有效阅读模式（'1'..'6'）；`null` 表示沿用全局
  /// `appdata.settings[9]`。只在构造时按来源派生，**绝不写全局设置**：
  /// 写全局会被 settings 提交链把临时值落盘（旧实现的缺陷）。
  String? sessionPageMode;

  final imageAbortSignal = StreamImageAbortSignal();

  bool _readerCacheLimitsApplied = false;

  /// Single-track reader: the original-size pipeline is the only pipeline, so
  /// its limits apply unconditionally. The session previously chose between the
  /// 100 MiB original tier and a 96 MiB / 16 MiB capped tier; that choice is
  /// gone with the tiers themselves.
  void configureReaderCacheLimits() {
    if (_readerCacheLimitsApplied) return;
    final imageCache = PaintingBinding.instance.imageCache;
    previousImageCacheMaximumSizeBytes ??= imageCache.maximumSizeBytes;
    previousImageCacheMaximumSize ??= imageCache.maximumSize;
    _readerCacheLimitsApplied = true;
    imageCache.maximumSizeBytes = 100 * 1024 * 1024;
    imageCache.maximumSize = previousImageCacheMaximumSize!;
    BaseImageProvider.clearCache();
    BaseImageProvider.setCacheSizeLimit(100 * 1024 * 1024);
  }

  void restoreReaderCacheLimits() {
    _readerCacheLimitsApplied = false;
    BaseImageProvider.clearCache();
    BaseImageProvider.setCacheSizeLimit(50 * 1024 * 1024);
    final imageCache = PaintingBinding.instance.imageCache;
    if (previousImageCacheMaximumSizeBytes != null) {
      imageCache.maximumSizeBytes = previousImageCacheMaximumSizeBytes!;
      previousImageCacheMaximumSizeBytes = null;
    }
    if (previousImageCacheMaximumSize != null) {
      imageCache.maximumSize = previousImageCacheMaximumSize!;
      previousImageCacheMaximumSize = null;
    }
    // Surfaces and the reader session dispose their owned pixels separately.
    // Restoring the global limits already trims excess entries; keep decoded
    // list covers so returning from a reader can paint them without reloading.
  }

  void clearPhotoViewControllers() {
    for (final subscription in _transformSubscriptions) {
      unawaited(subscription.cancel());
    }
    _transformSubscriptions.clear();
    nativePixelScales.clear();
    photoViewControllers.forEach((key, value) => value.dispose());
    photoViewControllers.clear();
  }

  void abortActiveImageLoads() {
    imageAbortSignal.abort();
    _clearOriginalPreloads();
    chapterLoadRequestId++;
  }

  bool noScroll = false;

  bool mouseScroll = false;

  double currentScale = 1.0;

  final _chapterPointers = <int>{};
  final _chapterGestureLogs = <String>{};
  int _chapterGesture = 0;
  int _chapterGestureOrder = 0;
  ReadingMethod? _chapterGestureMode;
  bool _chapterGestureInvalid = true;
  bool _chapterGestureConsumed = false;
  double _chapterPullDistance = 0;
  int _chapterPullDirection = 0;

  bool get hasNextChapter =>
      data.hasEp && order > 0 && order < (data.eps?.length ?? 0);
  bool get hasPreviousChapter =>
      data.hasEp && order > 1 && order <= (data.eps?.length ?? 0);

  void _clearChapterPull() {
    _chapterPullDistance = 0;
    _chapterPullDirection = 0;
    fABValue = 0;
  }

  void invalidateContinuousChapterGesture() {
    _chapterGestureInvalid = true;
    _clearChapterPull();
  }

  void resetContinuousChapterGesture() {
    _chapterPointers.clear();
    _chapterGestureLogs.clear();
    _chapterGestureConsumed = false;
    invalidateContinuousChapterGesture();
  }

  void syncContinuousChapterGesture() {
    if (_chapterGestureMode != readingMethod || _chapterGestureOrder != order) {
      invalidateContinuousChapterGesture();
    }
  }

  void beginContinuousChapterGesture(PointerDownEvent event) {
    if (_chapterPointers.isEmpty) {
      _chapterGesture++;
      _chapterGestureLogs.clear();
      _chapterGestureOrder = order;
      _chapterGestureMode = readingMethod;
      _chapterGestureConsumed = false;
      _chapterGestureInvalid =
          readingMethod != ReadingMethod.topToBottomContinuously ||
              isLoading ||
              urls.isEmpty ||
              !_kTouchLikeDeviceTypes.contains(event.kind) ||
              (event.kind == PointerDeviceKind.mouse &&
                  event.buttons != kPrimaryMouseButton);
      _clearChapterPull();
    } else {
      invalidateContinuousChapterGesture();
    }
    _chapterPointers.add(event.pointer);
  }

  void endContinuousChapterGesture(int pointer, {bool cancelled = false}) {
    if (cancelled) invalidateContinuousChapterGesture();
    _chapterPointers.remove(pointer);
    if (_chapterPointers.isEmpty) resetContinuousChapterGesture();
  }

  String? _chapterGestureRejection() {
    syncContinuousChapterGesture();
    if (_chapterPointers.isEmpty) return 'noPointer';
    if (_chapterGestureConsumed) return 'consumed';
    if (_chapterGestureInvalid || _chapterPointers.length != 1) {
      return 'invalidGesture';
    }
    if (isLoading || urls.isEmpty) {
      invalidateContinuousChapterGesture();
      return 'loading';
    }
    if (noScroll ||
        isCtrlPressed ||
        mouseScroll ||
        (photoViewControllers[0]?.scale ?? currentScale) > 1.05) {
      invalidateContinuousChapterGesture();
      return 'transformedOrLocked';
    }
    return null;
  }

  bool get canPullContinuousChapter => _chapterGestureRejection() == null;

  void trackContinuousChapterPointer(PointerMoveEvent event) {
    if (_chapterGestureRejection() != null) return;
    if ((_chapterPullDirection > 0 && event.delta.dy > 0) ||
        (_chapterPullDirection < 0 && event.delta.dy < 0) ||
        (fABValue > 0 && event.delta.dy > 0)) {
      _clearChapterPull();
    }
  }

  bool handleContinuousChapterScroll(
      ScrollNotification notification, int episode) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical ||
        episode != order ||
        _chapterGestureRejection() != null) {
      return false;
    }
    final metrics = notification.metrics;
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final delta = notification.scrollDelta ?? 0;
      if ((_chapterPullDirection > 0 &&
              (delta < 0 || metrics.pixels < metrics.maxScrollExtent - 24)) ||
          (_chapterPullDirection < 0 &&
              (delta > 0 || metrics.pixels > metrics.minScrollExtent + 24)) ||
          (fABValue > 0 && delta < 0)) {
        _clearChapterPull();
      }
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      final direction = notification.overscroll > 0 ? 1 : -1;
      final atBoundary = direction > 0
          ? metrics.pixels >= metrics.maxScrollExtent - 24
          : metrics.pixels <= metrics.minScrollExtent + 24;
      if (!atBoundary || notification.overscroll == 0) {
        _clearChapterPull();
        return false;
      }
      if (_chapterPullDirection != direction) _clearChapterPull();
      _chapterPullDirection = direction;
      _chapterPullDistance += notification.overscroll.abs();
      if (_chapterPullDistance >= 88) {
        requestContinuousChapterChange(direction, trigger: 'overscroll');
        _clearChapterPull();
      }
    }
    return false;
  }

  Map<String, Object?> _chapterBoundarySnapshot() {
    double? finite(double? value) =>
        value != null && value.isFinite ? value : null;
    final position =
        scrollController.hasClients ? scrollController.position : null;
    final photo = photoViewControllers[0];
    return <String, Object?>{
      'chapter': order,
      'index': index,
      'pixels': finite(position?.pixels),
      'min': finite(position?.minScrollExtent),
      'max': finite(position?.maxScrollExtent),
      'scale': finite(photo?.scale),
      'x': finite(photo?.position.dx),
      'y': finite(photo?.position.dy),
      'anchors': itemScrollListener.itemPositions.value
          .take(3)
          .map((item) => {
                'index': item.index,
                'leading': finite(item.itemLeadingEdge),
                'trailing': finite(item.itemTrailingEdge),
              })
          .toList(),
    };
  }

  bool requestContinuousChapterChange(int direction,
      {required String trigger}) {
    var reason = _chapterGestureRejection();
    if (reason == null &&
        !(direction > 0 ? hasNextChapter : hasPreviousChapter)) {
      reason = 'noAdjacentChapter';
    }
    final before = _chapterBoundarySnapshot();
    final accepted = reason == null;
    if (accepted) {
      // Navigation can synchronously rebuild the list and emit more notifications.
      _chapterGestureConsumed = true;
      direction > 0 ? jumpToNextChapter() : jumpToLastChapter();
    }
    final logKey = '$trigger:$direction:${reason ?? 'accepted'}';
    if (_chapterGestureLogs.add(logKey)) {
      try {
        LogManager.addLog(
            LogLevel.info,
            'ReaderBoundary',
            jsonEncode({
              'gesture': _chapterGesture,
              'trigger': trigger,
              'direction': direction,
              'accepted': accepted,
              'reason': reason ?? 'accepted',
              'before': before,
              'after': _chapterBoundarySnapshot(),
            }));
      } catch (_) {}
    }
    return accepted;
  }

  bool get isCtrlPressed => HardwareKeyboard.instance.isControlPressed;

  List<bool> requestedLoadingItems = [];

  bool haveUsedInitialPage = false;

  /// 双页模式下是否在第一页时显示单页
  bool get singlePageForFirstScreen => appdata.implicitData[1] == '1';

  var focusNode = FocusNode();

  static int _getIndex(int initPage, String pageMode) {
    if (pageMode == "5" || pageMode == "6") {
      if (appdata.implicitData[1] == '1') {
        return initPage <= 1 ? 1 : (initPage.isEven ? initPage : initPage - 1);
      }
      return initPage % 2 == 1 ? initPage : initPage - 1;
    } else {
      return initPage;
    }
  }

  static int _getPage(int initPage, String pageMode) {
    if (pageMode == "5" || pageMode == "6") {
      return appdata.implicitData[1] == '1'
          ? (initPage + 2) ~/ 2
          : (initPage + 1) ~/ 2;
    } else {
      return initPage;
    }
  }

  ComicReadingPageLogic(
      this.order, this.data, int initialPage, this.updateHistory,
      {this.sessionPageMode}) {
    if (initialPage <= 0) {
      initialPage = 1;
    }
    final effectiveMode = _effectivePageMode;
    pageController =
        PageController(initialPage: _getPage(initialPage, effectiveMode));
    _index = _getIndex(initialPage, effectiveMode);
    if (order <= 0) order = 1;
    itemScrollListener.itemPositions.addListener(() {
      final visible = itemScrollListener.itemPositions.value
          .where((p) => p.itemLeadingEdge < 1 && p.itemTrailingEdge > 0)
          .toList()
        ..sort((a, b) => a.index.compareTo(b.index));
      if (visible.isEmpty) return;
      var newIndex = visible.first.index + 1;
      if (newIndex != index) {
        index = newIndex;
        update(["ToolBar"]);
      }
    });
  }

  final void Function() updateHistory;

  ReadingData data;

  bool isLoading = true;

  ///旋转方向: null-跟随系统, false-竖向, true-横向
  bool? rotation;

  ///是否应该显示悬浮按钮, 为-1表示显示上一章, 为0表示不显示, 为1表示显示下一章
  int showFloatingButtonValue = 0;

  double fABValue = 0;

  void showFloatingButton(int value) {
    if (value == 0) {
      if (showFloatingButtonValue != 0) {
        showFloatingButtonValue = 0;
        fABValue = 0;
        update();
      }
    }
    if (value == 1 && showFloatingButtonValue == 0) {
      showFloatingButtonValue = 1;
      update();
    } else if (value == -1 && showFloatingButtonValue == 0 && order != 1) {
      showFloatingButtonValue = -1;
      update();
    }
  }

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  late int _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  int get index => _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  set index(int value) {
    _index = value;
    _scheduleOriginalPreloadWindow();
    for (var element in _indexChangeCallbacks) {
      element(value);
    }
    updateHistory();
  }

  final _indexChangeCallbacks = <void Function(int)>[];

  void addIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.add(callback);
  }

  void removeIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.remove(callback);
  }

  ///当前的章节位置, 从1开始
  int order;

  ///工具栏是否打开
  bool tools = false;

  ///是否显示设置窗口
  bool showSettings = false;

  ///所有的图片链接
  var urls = <String>[];

  void reload() {
    invalidateContinuousChapterGesture();
    index = 1;
    pageController = PageController(initialPage: 1);
    isLoading = true;
    update();
  }

  void change() {
    isLoading = !isLoading;
    update();
  }

  /// 有效阅读模式值的来源：Pixiv 读独立 prefs `appdata.pixivReaderPageMode`；
  /// 其余来源读公共 `settings[9]`（有会话派生 `sessionPageMode` 时优先）。
  ///
  /// **Pixiv 必须忽略 `sessionPageMode`**：41 §11 后 `readerSourcePrefersSinglePage`
  /// 仍对 Pixiv 返回真，`comic_reading_page` 会据此派生 `'1'`；若这里仍用
  /// `sessionPageMode ?? …`，会覆盖用户在 Pixiv 面板选的独立值，违背「Pixiv 与
  /// 其他源不互通」的契约。故 Pixiv 直接取独立值，其余沿用会话派生/全局。
  String get _effectivePageMode {
    if (data.comicType == ComicType.pixiv) {
      return appdata.pixivReaderPageMode;
    }
    return sessionPageMode ?? appdata.settings[9];
  }

  ReadingMethod get readingMethod =>
      ReadingMethod.values[int.parse(_effectivePageMode) - 1];

  /// 翻页方向是否反向（'2' 从右至左 / '6' 双页反向）。
  bool get isReversedPageMode =>
      readingMethod == ReadingMethod.rightToLeft ||
      readingMethod == ReadingMethod.twoPageReversed;

  /// 是否为从上至下（连续）模式（'4'）。
  bool get isContinuousPageMode =>
      readingMethod == ReadingMethod.topToBottomContinuously;

  /// 用户在设置面板显式选择后调用：放弃按来源派生的会话模式，回到全局值。
  void clearSessionPageMode() {
    sessionPageMode = null;
  }

  void jumpToNextPage() {
    if (readingMethod.index < 3) {
      pageController.jumpToPage(index + 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      scrollController.jumpTo(scrollController.position.pixels + 600);
    } else {
      pageController.jumpToPage(pageController.page!.round() + 1);
    }
  }

  void jumpToLastPage() {
    if (readingMethod.index < 3) {
      pageController.jumpToPage(index - 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      scrollController.jumpTo(scrollController.position.pixels - 600);
    } else {
      pageController.jumpToPage(pageController.page!.round() - 1);
    }
  }

  /// 上次成功拖条定位的视图身份。换章、换数据或替换控制器后重新定位；
  /// 不把未挂载或失败的跳转记成成功，也不改公共 index setter 的语义。
  int? _scrubSlot;
  int? _scrubOrder;
  Object? _scrubController;
  ReadingData? _scrubData;

  /// 页码 1-based → PageView 槽位，与通用 jumpToPage 保持同一映射。
  int _pageViewSlot(int page) {
    if (!readingMethod.isTwoPage) return page;
    return singlePageForFirstScreen ? page ~/ 2 + 1 : (page + 1) ~/ 2;
  }

  bool _pageViewIsAtScrubSlot(int slot) {
    if (!pageController.hasClients) return false;
    final position = pageController.position;
    if (!position.hasPixels ||
        !position.hasContentDimensions ||
        position.isScrollingNotifier.value) {
      return false;
    }
    final page = pageController.page;
    // round() 会把半页拖动当成已到位，并让旧 drag/ballistic 接着滚走。
    return page != null && (page - slot).abs() <= 1e-6;
  }

  bool _continuousIsAtScrubPage(int page) {
    if (!itemScrollController.isAttached || !scrollController.hasClients) {
      return false;
    }
    final position = scrollController.position;
    if (!position.hasPixels ||
        !position.hasContentDimensions ||
        position.isScrollingNotifier.value) {
      return false;
    }
    // 同一张长图内手滚后 index 仍相同；只有页首实际对齐且滚动停稳才算在位。
    return itemScrollListener.itemPositions.value.any((item) =>
        item.index == page - 1 &&
        item.itemLeadingEdge.abs() <= 1e-6 &&
        item.itemTrailingEdge > 0);
  }

  /// 仅供底部 CustomSlider 连续 onChanged 使用的直接定位入口（06 §5.7.1）。
  ///
  /// 每个 move 立即响应最新目标；mouse/touch 共用单页、双页、首屏单页、
  /// 反向和 continuous 的既有映射。重复 move 只省掉确实已停稳的移动，
  /// 同槽位的另一页码仍须更新 index。通用 jumpToPage/jumpByDeviceType
  /// 及章节入口的预跳、动画和微任务时序保持原样。
  void scrubToPage(int page) {
    if (length <= 0) return;
    // 父 Listener 会先为 footer down 建立章节手势；即使是同目标 move，
    // 也必须先取消它，避免章尾上拖积累 release 进度后误进下一章。
    invalidateContinuousChapterGesture();
    final target = page.clamp(1, length);
    final continuous = readingMethod == ReadingMethod.topToBottomContinuously;
    final slot = continuous ? target : _pageViewSlot(target);
    final controller = continuous ? itemScrollController : pageController;
    final sameView = _scrubSlot == slot &&
        _scrubOrder == order &&
        identical(_scrubController, controller) &&
        identical(_scrubData, data);
    final onTarget = continuous
        ? _continuousIsAtScrubPage(target)
        : _pageViewIsAtScrubSlot(slot);
    if (!sameView || !onTarget) {
      // 先清记录：未挂载或 jump 抛错时，下次相同目标仍可重试。
      _scrubSlot = null;
      _scrubOrder = null;
      _scrubController = null;
      _scrubData = null;
      var moved = false;
      if (continuous) {
        if (itemScrollController.isAttached) {
          itemScrollController.jumpTo(index: target - 1);
          moved = true;
        }
      } else if (pageController.hasClients) {
        pageController.jumpToPage(slot);
        moved = true;
      }
      if (moved) {
        _scrubSlot = slot;
        _scrubOrder = order;
        _scrubController = controller;
        _scrubData = data;
      }
    }
    if (index != target) index = target;
  }

  void jumpToPage(int i, [bool updateWidget = false]) {
    invalidateContinuousChapterGesture();
    i = i.clamp(1, length);
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      itemScrollController.jumpTo(index: i - 1);
    } else if (!readingMethod.isTwoPage) {
      pageController.jumpByDeviceType(i);
    } else {
      var index = singlePageForFirstScreen ? i ~/ 2 + 1 : (i + 1) ~/ 2;
      pageController.jumpByDeviceType(index);
    }
    if (index != i) {
      index = i;
    }
    if (updateWidget) {
      update(["ToolBar"]);
    }
  }

  void jumpByDeviceType(int page) {
    Future.microtask(() {
      if (mouseScroll) {
        pageController.jumpToPage(page);
      } else {
        pageController.animatedJumpToPage(page);
      }
    });
  }

  void jumpToNextChapter() {
    if (isLoading || urls.isEmpty) return;
    var eps = data.eps;
    if (!data.hasEp || order >= (eps?.length ?? 0)) {
      if (readingMethod != ReadingMethod.topToBottomContinuously) {
        if (readingMethod.index < 3) {
          jumpByDeviceType(urls.length);
        } else if (readingMethod == ReadingMethod.twoPage) {
          jumpByDeviceType((urls.length % 2 + urls.length) ~/ 2);
        }
      }
      return;
    }
    invalidateContinuousChapterGesture();
    showFloatingButtonValue = 0;
    order += 1;
    urls = [];
    isLoading = true;
    tools = false;
    index = 1;
    pageController = PageController(initialPage: 1);
    clearPhotoViewControllers();
    update();
  }

  void jumpToChapter(int index) {
    invalidateContinuousChapterGesture();
    order = index;
    urls = [];
    isLoading = true;
    tools = false;
    this.index = 1;
    pageController = PageController(initialPage: 1);
    clearPhotoViewControllers();
    update();
  }

  void jumpToLastChapter() {
    if (isLoading || urls.isEmpty) return;
    if (order == 1 || !data.hasEp) {
      if (readingMethod != ReadingMethod.topToBottomContinuously) {
        jumpByDeviceType(1);
      }
      return;
    }

    invalidateContinuousChapterGesture();
    showFloatingButtonValue = 0;
    order -= 1;
    urls = [];
    isLoading = true;
    tools = false;
    pageController = PageController(initialPage: 1);
    index = 1;
    clearPhotoViewControllers();
    update();
  }

  ///当前章节的长度
  int get length => urls.length;

  /// 是否处于自动翻页状态
  bool runningAutoPageTurning = false;

  /// 自动翻页
  void autoPageTurning() async {
    if (index == urls.length - 1) {
      runningAutoPageTurning = false;
      update();
      return;
    }
    int sec = int.parse(appdata.settings[33]);
    for (int i = 0; i < sec * 10; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!runningAutoPageTurning) {
        return;
      }
    }
    jumpToNextPage();
    autoPageTurning();
  }

  void refresh_() {
    invalidateContinuousChapterGesture();
    pageController = PageController(initialPage: 1);
    itemScrollController = ItemScrollController();
    itemScrollListener = ItemPositionsListener.create();
    scrollController = ScrollController(keepScrollOffset: true);
    clearPhotoViewControllers();
    noScroll = false;
    currentScale = 1.0;
    showFloatingButtonValue = 0;
    index = 1;
    urls.clear();
    isLoading = true;
    tools = false;
    showSettings = false;
    update();
  }

  bool isFullScreen = false;

  void fullscreen() {
    if (App.isDesktop) {
      () async {
        try {
          final next = !(await windowManager.isFullScreen());
          await windowManager.setFullScreen(next);
          isFullScreen = next;
          focusNode.requestFocus();
          if (next) {
            StateController.findOrNull<WindowFrameController>()
                ?.hideWindowFrame();
          } else {
            StateController.findOrNull<WindowFrameController>()
                ?.showWindowFrame();
          }
          update(["ToolBar"]);
        } catch (_) {}
      }();
      return;
    }
    const channel = MethodChannel("pica_comic/full_screen");
    channel.invokeMethod("set", !isFullScreen);
    isFullScreen = !isFullScreen;
    focusNode.requestFocus();

    if (isFullScreen) {
      StateController.findOrNull<WindowFrameController>()?.hideWindowFrame();
    } else {
      StateController.findOrNull<WindowFrameController>()?.showWindowFrame();
    }
    update(["ToolBar"]);
  }

  void handleKeyboard(KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      bool reverse = isReversedPageMode;
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
        case LogicalKeyboardKey.arrowRight:
          reverse ? jumpToLastPage() : jumpToNextPage();
        case LogicalKeyboardKey.arrowUp:
        case LogicalKeyboardKey.arrowLeft:
          reverse ? jumpToNextPage() : jumpToLastPage();
        case LogicalKeyboardKey.f12:
          fullscreen();
      }
    }
  }

  late final void Function() openEpsView;
}
