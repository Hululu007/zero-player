import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_work_trial_direction.dart';

Future<String?> confirmLocalWorkTrialDirection(
  BuildContext context, {
  required List<BookWorkTrialDirection> options,
  required CancellationToken lifetime,
  required Widget Function(Widget) guard,
}) => showDialog<String>(
  context: context,
  builder: (_) => guard(_LocalWorkTrialDirections(options, lifetime)),
);

final class BookWorkTrialDirectionTile extends StatelessWidget {
  const BookWorkTrialDirectionTile({
    super.key,
    required this.option,
    required this.onTap,
    this.selected = false,
  });

  final BookWorkTrialDirection option;
  final VoidCallback? onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(option.title),
    subtitle: Text('${option.impact}\n${option.direction}'),
    contentPadding: EdgeInsets.zero,
    selected: selected,
    enabled: onTap != null,
    onTap: onTap,
  );
}

final class _LocalWorkTrialDirections extends StatefulWidget {
  const _LocalWorkTrialDirections(this.options, this.lifetime);

  final List<BookWorkTrialDirection> options;
  final CancellationToken lifetime;

  @override
  State<_LocalWorkTrialDirections> createState() =>
      _LocalTrialDirectionsState();
}

final class _LocalTrialDirectionsState
    extends State<_LocalWorkTrialDirections> {
  BookWorkTrialDirection? _selected;
  late final void Function() _detach;

  @override
  void initState() {
    super.initState();
    _detach = widget.lifetime.listen(() {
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
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.lifetime.isCancelled) return const SizedBox.shrink();
    return AlertDialog(
      constraints: const BoxConstraints(maxWidth: 880),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      title: const Text('选择试写方向'),
      scrollable: true,
      content: SizedBox(
        width: 820,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('写作范围 · 本次选区'),
            for (final option in widget.options)
              BookWorkTrialDirectionTile(
                option: option,
                selected: identical(_selected, option),
                onTap: () => setState(() => _selected = option),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _selected == null
              ? null
              : () => Navigator.pop(context, _selected!.direction),
          child: const Text('生成本机试写'),
        ),
      ],
    );
  }
}
