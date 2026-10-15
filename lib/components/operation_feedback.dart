import 'dart:async';
import 'package:flutter/material.dart';

enum OperationFeedbackKind { favorite, localFavorite, download, tag, exit }

enum OperationFeedbackStatus { waiting, success, existing, partial, failed }

/// Pure presentation ticket. It never submits, retries or reverses a transaction.
class OperationFeedbackTicket {
  OperationFeedbackTicket._(
      this._host, this.operationId, this.identityIsCurrent);
  final _FeedbackHost _host;
  final int operationId;
  final bool Function()? identityIsCurrent;
  bool _settled = false;
  bool get isCurrent =>
      !_host.disposed && _host.current && (identityIsCurrent?.call() ?? true);
  void finish(String text,
      {OperationFeedbackStatus status = OperationFeedbackStatus.success}) {
    if (_settled) return;
    _settled = true;
    if (!isCurrent) {
      _host.remove(operationId);
      return;
    }
    _host.finish(operationId, text, status);
  }

  void cancel() {
    if (!_settled) {
      _settled = true;
      _host.remove(operationId);
    }
  }
}

OperationFeedbackTicket beginOperationFeedback(
    BuildContext context, String waiting,
    {OperationFeedbackKind kind = OperationFeedbackKind.favorite,
    String? identity,
    bool Function()? identityIsCurrent}) {
  final route = ModalRoute.of(context);
  final overlay = Overlay.of(context);
  final host = _hosts[route] ??= _FeedbackHost(context, overlay, route);
  final id = ++_nextOperation;
  final ticket = OperationFeedbackTicket._(host, id, identityIsCurrent);
  host.add(_FeedbackItem(id, waiting, kind, OperationFeedbackStatus.waiting));
  return ticket;
}

void showOperationFeedback(BuildContext context, String text,
    {OperationFeedbackKind kind = OperationFeedbackKind.favorite,
    OperationFeedbackStatus status = OperationFeedbackStatus.success}) {
  if (!context.mounted) return;
  final ticket = beginOperationFeedback(context, text, kind: kind);
  ticket.finish(text, status: status);
}

final _hosts = <ModalRoute<dynamic>?, _FeedbackHost>{};
int _nextOperation = 0;

class _FeedbackItem {
  _FeedbackItem(this.id, this.text, this.kind, this.status);
  final int id;
  String text;
  final OperationFeedbackKind kind;
  OperationFeedbackStatus status;
  Timer? retention;

  /// Exiting entries still hold their visible slot until the exit plays out.
  bool exiting = false;
}

class _FeedbackHost {
  _FeedbackHost(this.context, this.overlay, this.route) {
    entry = OverlayEntry(builder: (context) => _FeedbackLifetime(host: this));
    overlay.insert(entry);
    lifecycle = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!current) dispose();
    });
  }
  final BuildContext context;
  final OverlayState overlay;
  final ModalRoute<dynamic>? route;
  late final OverlayEntry entry;
  late final Timer lifecycle;
  final items = <_FeedbackItem>[];
  bool disposed = false;

  /// Mirrors `MediaQuery.disableAnimations`; refreshed on every build.
  bool _reducedMotion = false;
  bool get current => context.mounted && (route == null || route!.isCurrent);
  void add(_FeedbackItem item) {
    if (!disposed) {
      items.add(item);
      entry.markNeedsBuild();
    }
  }

  void finish(int id, String text, OperationFeedbackStatus status) {
    final matches = items.where((item) => item.id == id);
    if (disposed || matches.isEmpty) return;
    final item = matches.first;
    final safeText = text.replaceAll(
        RegExp(
            r'(?:Bearer\s+[\w.\-]+|(?:Cookie|Authorization|password|token|csrf|apikey)\s*[:=]\s*[^\s;,]+)',
            caseSensitive: false),
        '[已隐藏凭据]');
    item.text =
        safeText.length > 180 ? '${safeText.substring(0, 177)}…' : safeText;
    item.status = status;
    _scheduleRetentions();
    entry.markNeedsBuild();
  }

  List<_FeedbackItem> get visibleItems {
    final media = MediaQuery.maybeOf(context);
    final slots = (media?.size.height ?? 800) < 420 ||
            (media?.textScaler.scale(14) ?? 14) > 21
        ? 1
        : 3;
    final errors = items.where((i) =>
        i.status == OperationFeedbackStatus.failed ||
        i.status == OperationFeedbackStatus.partial);
    return [...errors, ...items.where((i) => !errors.contains(i))]
        .take(slots)
        .toList();
  }

  void _scheduleRetentions() {
    final media = MediaQuery.maybeOf(context);
    final extended = media?.accessibleNavigation == true ||
        (media?.textScaler.scale(14) ?? 14) > 20;
    for (final item in visibleItems.where((i) =>
        i.status != OperationFeedbackStatus.waiting && i.retention == null)) {
      item.retention = Timer(
          Duration(
              seconds: extended
                  ? 6
                  : item.status == OperationFeedbackStatus.failed ||
                          item.status == OperationFeedbackStatus.partial
                      ? 4
                      : 2),
          () => remove(item.id));
    }
  }

  /// Marks the entry as exiting. It keeps its visible slot until the capsule's
  /// own exit animation reports completion and calls [finishExit] — driving the
  /// removal off the animation instead of a parallel timer keeps the two in
  /// lockstep under a fake test clock.
  void remove(int id) {
    if (disposed) return;
    final matches = items.where((item) => item.id == id);
    if (matches.isEmpty) return;
    final item = matches.first;
    item.retention?.cancel();
    item.retention = null;
    if (item.exiting) return;
    if (_reducedMotion) {
      finishExit(item);
      return;
    }
    item.exiting = true;
    entry.markNeedsBuild();
  }

  /// Called by the capsule once its exit transition has fully played, or
  /// straight away under reduced motion. Idempotent.
  void finishExit(_FeedbackItem item) {
    if (disposed || !items.contains(item)) return;
    item.retention?.cancel();
    items.remove(item);
    _scheduleRetentions();
    if (items.isEmpty) {
      dispose();
    } else {
      entry.markNeedsBuild();
    }
  }

  void dispose() {
    if (disposed) return;
    disposed = true;
    lifecycle.cancel();
    for (final item in items) {
      item.retention?.cancel();
    }
    items.clear();
    entry.remove();
    entry.dispose();
    if (_hosts[route] == this) _hosts.remove(route);
  }

  Widget _build(BuildContext context) {
    final media = MediaQuery.of(context);
    final cs = Theme.of(context).colorScheme;
    _reducedMotion = media.disableAnimations;
    // Accepted operations stay in the model; only their visible slots are bounded.
    final visible = visibleItems;
    return Positioned(
        left: 24,
        right: 24,
        bottom: mathBottom(media),
        child: IgnorePointer(
            child: SafeArea(
                top: false,
                child: Semantics(
                  liveRegion: true,
                  label: items.map((i) => i.text).join('；'),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final item in visible)
                      Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: _FeedbackCapsule(
                              key: ValueKey(item.id),
                              text: item.text,
                              icon: _icon(item),
                              failed: item.status ==
                                  OperationFeedbackStatus.failed,
                              reducedMotion: _reducedMotion,
                              exiting: item.exiting,
                              onExited: () => finishExit(item))),
                    if (items.length > visible.length)
                      Text('另有 ${items.length - visible.length} 项操作',
                          style: TextStyle(color: cs.onSurface)),
                  ]),
                ))));
  }

  double mathBottom(MediaQueryData media) =>
      media.viewInsets.bottom > 0 ? media.viewInsets.bottom + 12 : 92;
  IconData _icon(_FeedbackItem item) {
    if (item.status == OperationFeedbackStatus.waiting) return Icons.more_horiz;
    if (item.status == OperationFeedbackStatus.failed) {
      return Icons.error_outline;
    }
    if (item.status == OperationFeedbackStatus.partial) {
      return Icons.warning_amber_rounded;
    }
    if (item.status == OperationFeedbackStatus.existing) {
      return Icons.info_outline;
    }
    return switch (item.kind) {
      OperationFeedbackKind.download => Icons.download_done,
      OperationFeedbackKind.localFavorite => Icons.folder_outlined,
      OperationFeedbackKind.favorite => Icons.favorite_outline,
      OperationFeedbackKind.tag => Icons.label_outline,
      OperationFeedbackKind.exit => Icons.exit_to_app
    };
  }
}

class _FeedbackLifetime extends StatefulWidget {
  const _FeedbackLifetime({required this.host});
  final _FeedbackHost host;
  @override
  State<_FeedbackLifetime> createState() => _FeedbackLifetimeState();
}

class _FeedbackLifetimeState extends State<_FeedbackLifetime> {
  @override
  void dispose() {
    widget.host.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.host._build(context);
}

/// One capsule. Owns its own animation controllers so that each entry's
/// entrance / completion / exit timeline is independent of the others.
///
/// The host never animates: it only flips `exiting` and removes the entry from
/// the model once the exit has played.
class _FeedbackCapsule extends StatefulWidget {
  const _FeedbackCapsule({
    required this.text,
    required this.icon,
    required this.failed,
    required this.reducedMotion,
    required this.exiting,
    required this.onExited,
    super.key,
  });

  final String text;
  final IconData icon;
  final bool failed;
  final bool reducedMotion;
  final bool exiting;

  /// Fired once the exit has fully played (or immediately under reduced
  /// motion). The host uses this to drop the entry from its model.
  final VoidCallback onExited;

  @override
  State<_FeedbackCapsule> createState() => _FeedbackCapsuleState();
}

class _FeedbackCapsuleState extends State<_FeedbackCapsule>
    with TickerProviderStateMixin {
  late final _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  late final _completion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  );
  late final _exit = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  late final _entranceCurve = CurvedAnimation(
    parent: _entrance,
    curve: Curves.easeOutCubic,
  );
  late final _exitCurve = CurvedAnimation(
    parent: _exit,
    curve: Curves.easeInCubic,
  );
  late final _exitSize = ReverseAnimation(_exitCurve);

  @override
  void initState() {
    super.initState();
    // A capsule that mounts already settled (e.g. a rebuilt list) must not
    // replay the completion pulse.
    _completion.value = 1;
    _exit.addStatusListener(_onExitStatus);
    if (widget.reducedMotion) {
      _entrance.value = 1;
    } else {
      _entrance.forward();
    }
    _syncExit();
  }

  /// Removal is driven off the animation itself, never a parallel timer, so
  /// the entry cannot be dropped before its exit has finished playing.
  void _onExitStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) widget.onExited();
  }

  void _syncExit() {
    if (widget.reducedMotion) {
      // No transition runs, so the removal has to be reported directly.
      if (widget.exiting && _exit.value != 1) {
        _exit.value = 1;
        widget.onExited();
      }
    } else if (widget.exiting) {
      if (_exit.status != AnimationStatus.completed &&
          _exit.status != AnimationStatus.forward) {
        _exit.forward();
      }
    } else if (_exit.value != 0) {
      _exit.value = 0;
    }
  }

  @override
  void didUpdateWidget(covariant _FeedbackCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reducedMotion) {
      _entrance.value = 1;
      _completion.value = 1;
    } else if (oldWidget.text != widget.text ||
        oldWidget.icon != widget.icon ||
        oldWidget.failed != widget.failed) {
      _completion.forward(from: 0);
    }
    _syncExit();
  }

  @override
  void dispose() {
    _exit.removeStatusListener(_onExitStatus);
    _entranceCurve.dispose();
    _exitCurve.dispose();
    _entrance.dispose();
    _completion.dispose();
    _exit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = widget.failed ? cs.errorContainer : cs.inverseSurface;
    final fg = widget.failed ? cs.onErrorContainer : cs.onInverseSurface;
    // Nesting order mirrors the Pixiv queue: horizontal size collapse -> exit
    // fade -> exit slide -> entrance fade -> entrance slide -> completion pulse.
    return AnimatedBuilder(
      animation: Listenable.merge([_entrance, _completion, _exit]),
      builder: (context, _) => SizeTransition(
        key: const ValueKey('operation-feedback-exit-size'),
        axis: Axis.horizontal,
        axisAlignment: -1,
        sizeFactor: _exitSize,
        child: FadeTransition(
          key: const ValueKey('operation-feedback-exit-opacity'),
          opacity: _exitSize,
          child: Transform.translate(
            key: const ValueKey('operation-feedback-exit-translation'),
            offset: Offset(-24 * _exitCurve.value, 0),
            child: FadeTransition(
              key: const ValueKey('operation-feedback-entrance-opacity'),
              opacity: _entranceCurve,
              child: Transform.translate(
                key: const ValueKey('operation-feedback-entrance-translation'),
                offset: Offset(12 * (1 - _entranceCurve.value), 0),
                child: Transform.scale(
                  key: const ValueKey('operation-feedback-completion-scale'),
                  scale: widget.reducedMotion ? 1.0 : _completionScale,
                  child: Material(
                    color: bg,
                    shape: const StadiumBorder(),
                    elevation: 3,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(widget.icon, size: 20, color: fg),
                          const SizedBox(width: 10),
                          Flexible(
                              child: Text(widget.text,
                                  style: TextStyle(color: fg))),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  double get _completionScale =>
      1 + .1 * (1 - (2 * _completion.value - 1).abs());
}
