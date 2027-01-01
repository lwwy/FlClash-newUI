import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/material.dart';

class BaseNavigator {
  static Future<T?> push<T>(BuildContext context, Widget child) async {
    if (!globalState.container.read(isMobileViewProvider)) {
      return Navigator.of(
        context,
      ).push<T>(CommonDesktopRoute(builder: (context) => child));
    }
    return Navigator.of(
      context,
    ).push<T>(CommonRoute(builder: (context) => child));
  }

  // static Future<T?> modal<T>(BuildContext context, Widget child) async {
  //   if (globalState.appState.viewMode != ViewMode.mobile) {
  //     return await globalState.showCommonDialog<T>(
  //       child: CommonModal(
  //         child: child,
  //       ),
  //     );
  //   }
  //   return await Navigator.of(context).push<T>(
  //     CommonRoute(
  //       builder: (context) => child,
  //     ),
  //   );
  // }
}

const commonPageTransitions = CommonPageTransitionsBuilder();

class CommonDesktopRoute<T> extends PageRoute<T> {
  final Widget Function(BuildContext context) builder;

  CommonDesktopRoute({required this.builder});

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final Widget result = builder(context);
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: FadeTransition(opacity: animation, child: result),
    );
  }

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 200);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);
}

class CommonRoute<T> extends PageRoute<T> {
  final Widget Function(BuildContext context) builder;

  CommonRoute({required this.builder});

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  bool get opaque => false;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final Widget result = builder(context);
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: result,
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _CommonMirrorTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    );
  }

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);
}

class CommonPageTransitionsBuilder extends PageTransitionsBuilder {
  const CommonPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _CommonMirrorTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    );
  }
}

/// 双页联动镜像转场（对齐参考项目 NavDisplay 的 transitionSpec / popTransitionSpec）：
/// 进入：新页 +0.5 半屏滑入 + 淡入，下层页 -0.5 半屏滑出 + 淡出；
/// 返回：由同一 AnimationController 反向驱动，四组数值严格镜像回退。
/// 两侧均为 220ms Curves.fastOutSlowIn（等同 Compose FastOutSlowInEasing）。
class _CommonMirrorTransition extends StatefulWidget {
  const _CommonMirrorTransition({
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_CommonMirrorTransition> createState() =>
      _CommonMirrorTransitionState();
}

class _CommonMirrorTransitionState extends State<_CommonMirrorTransition> {
  late final CurvedAnimation _primaryCurve;
  late final CurvedAnimation _secondaryCurve;

  late final Animation<Offset> _primarySlide;
  late final Animation<double> _primaryFade;
  late final Animation<Offset> _secondarySlide;
  late final Animation<double> _secondaryFade;

  @override
  void initState() {
    super.initState();
    _setup();
  }

  @override
  void didUpdateWidget(covariant _CommonMirrorTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation ||
        oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      _dispose();
      _setup();
    }
  }

  @override
  void dispose() {
    _dispose();
    super.dispose();
  }

  void _dispose() {
    _primaryCurve.dispose();
    _secondaryCurve.dispose();
  }

  void _setup() {
    // reverseCurve 必须显式指定：默认 null 会让反向阶段退化为线性，
    // 导致 pop 与 push 曲线不一致。这里沿同一条曲线倒放时间轴，实现严格镜像。
    _primaryCurve = CurvedAnimation(
      parent: widget.animation,
      curve: Curves.fastOutSlowIn,
      reverseCurve: Curves.fastOutSlowIn,
    );
    _secondaryCurve = CurvedAnimation(
      parent: widget.secondaryAnimation,
      curve: Curves.fastOutSlowIn,
      reverseCurve: Curves.fastOutSlowIn,
    );
    _primarySlide = _primaryCurve.drive(
      Tween<Offset>(
        begin: const Offset(0.5, 0),
        end: Offset.zero,
      ),
    );
    _primaryFade = _primaryCurve.drive(
      Tween<double>(begin: 0, end: 1),
    );
    _secondarySlide = _secondaryCurve.drive(
      Tween<Offset>(
        begin: Offset.zero,
        end: const Offset(-0.5, 0),
      ),
    );
    _secondaryFade = _secondaryCurve.drive(
      Tween<double>(begin: 1, end: 0),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SlideTransition(
      position: _secondarySlide,
      child: FadeTransition(
        opacity: _secondaryFade,
        child: SlideTransition(
          position: _primarySlide,
          child: FadeTransition(
            opacity: _primaryFade,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
