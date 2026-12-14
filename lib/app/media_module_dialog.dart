import 'package:flutter/material.dart';

import '../core/network/cancellation_token.dart';

Future<T?> showMediaModuleDialog<T>({
  required BuildContext context,
  required CancellationToken access,
  required WidgetBuilder builder,
}) {
  if (access.isCancelled) return Future.value();
  return showDialog<T>(
    context: context,
    builder: (context) => _MediaModuleDialog(access, builder),
  );
}

final class _MediaModuleDialog extends StatefulWidget {
  const _MediaModuleDialog(this.access, this.builder);
  final CancellationToken access;
  final WidgetBuilder builder;

  @override
  State<_MediaModuleDialog> createState() => _MediaModuleDialogState();
}

final class _MediaModuleDialogState extends State<_MediaModuleDialog> {
  late final VoidCallback _unlisten;

  @override
  void initState() {
    super.initState();
    _unlisten = widget.access.listen(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  @override
  void dispose() {
    _unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.access.isCancelled
      ? const SizedBox.shrink()
      : widget.builder(context);
}
