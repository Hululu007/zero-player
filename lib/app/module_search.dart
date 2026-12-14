import 'package:flutter/widgets.dart';

/// The indexed shell keeps visited modules mounted. Only the active module's
/// current route may handle a search shortcut.
final class ModuleSearchDispatcher {
  final _targets = <_ModuleSearchTargetState>{};

  bool focusSearch(String path) {
    for (final target in _targets) {
      if (target.widget.path == path && target.routeIsCurrent) {
        target.widget.onSearch();
        return true;
      }
    }
    return false;
  }
}

final class ModuleSearchScope extends InheritedWidget {
  const ModuleSearchScope({
    super.key,
    required this.dispatcher,
    required super.child,
  });

  final ModuleSearchDispatcher dispatcher;

  static ModuleSearchDispatcher? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ModuleSearchScope>()
      ?.dispatcher;

  @override
  bool updateShouldNotify(ModuleSearchScope oldWidget) =>
      oldWidget.dispatcher != dispatcher;
}

final class ModuleSearchTarget extends StatefulWidget {
  const ModuleSearchTarget({
    super.key,
    required this.path,
    required this.onSearch,
    required this.child,
  });

  final String path;
  final VoidCallback onSearch;
  final Widget child;

  @override
  State<ModuleSearchTarget> createState() => _ModuleSearchTargetState();
}

final class _ModuleSearchTargetState extends State<ModuleSearchTarget> {
  ModuleSearchDispatcher? _dispatcher;
  ModalRoute<dynamic>? _route;

  bool get routeIsCurrent => _route?.isCurrent ?? true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final dispatcher = ModuleSearchScope.maybeOf(context);
    if (_dispatcher == dispatcher) return;
    _dispatcher?._targets.remove(this);
    _dispatcher = dispatcher;
    _dispatcher?._targets.add(this);
  }

  @override
  void dispose() {
    _dispatcher?._targets.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Scrolls a lazily built search field into view before requesting focus.
void focusModuleSearchField(FocusNode focus, {ScrollPosition? position}) {
  if (position != null &&
      position.hasContentDimensions &&
      position.pixels > position.minScrollExtent) {
    position.jumpTo(position.minScrollExtent);
  }
  focus.requestFocus();
}
