import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/reader_offline_speech.dart';
import 'reader_style.dart';

enum ReaderSpeechMode { system, localSynthesis, configured, online }

typedef ReaderSpeechSetup = ({
  bool highlight,
  bool follow,
  bool fromStart,
  int minutes,
});

Future<ReaderSpeechSetup?> showReaderSpeechSetup(
  BuildContext context,
  ReaderOfflineSpeech speech,
) {
  var highlight = speech.highlight;
  var follow = speech.follow;
  var fromStart = false;
  var minutes = 0;
  return showModalBottomSheet<ReaderSpeechSetup>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('朗读设置', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('当前位置')),
                  ButtonSegment(value: true, label: Text('本章开头')),
                ],
                selected: {fromStart},
                onSelectionChanged: (selection) =>
                    update(() => fromStart = selection.single),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('句级高亮'),
                value: highlight,
                onChanged: (value) => update(() => highlight = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('跟随朗读翻页'),
                value: follow,
                onChanged: (value) => update(() => follow = value),
              ),
              const Text('定时停止'),
              Wrap(
                spacing: 8,
                children: [
                  for (final value in [0, 15, 30, 60])
                    ChoiceChip(
                      label: Text(value == 0 ? '不限时' : '$value 分钟'),
                      selected: minutes == value,
                      onSelected: (_) => update(() => minutes = value),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.play_arrow),
                onPressed: () => Navigator.pop(context, (
                  highlight: highlight,
                  follow: follow,
                  fromStart: fromStart,
                  minutes: minutes,
                )),
                label: const Text('开始朗读'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> leaveWithReaderSpeech(
  BuildContext context,
  ReaderOfflineSpeech speech,
  CancellationToken? owner,
) async {
  if (!Navigator.canPop(context)) return;
  try {
    if (!await speech.continueAway(owner) || !speech.active) return;
    if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    } else {
      await speech.stop();
    }
  } on RequestCancelled {
    return;
  } on Exception catch (error) {
    if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            error is FormatException ? error.message : '此章节暂不能离页朗读',
          ),
        ),
      );
    }
  }
}

Future<ReaderSpeechMode?> chooseReaderSpeechMode(
  BuildContext context, {
  String? voice,
  bool configured = false,
  bool online = false,
  String configuredLabel = 'AI 朗读选区',
  required Listenable accessChanges,
  required bool Function() allowed,
}) => showDialog<ReaderSpeechMode>(
  context: context,
  builder: (dialog) => ListenableBuilder(
    listenable: accessChanges,
    builder: (context, _) {
      if (!allowed()) {
        final route = ModalRoute.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
        });
        return const SizedBox.shrink();
      }
      return SimpleDialog(
        title: const Text('朗读方式'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, ReaderSpeechMode.system),
            child: const Text('系统离线朗读'),
          ),
          if (voice != null)
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(dialog, ReaderSpeechMode.localSynthesis),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [const Text('本机合成朗读'), Text('$voice · 按句播放')],
              ),
            ),
          if (online)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, ReaderSpeechMode.online),
              child: const Text('在线朗读 · 选择音色'),
            ),
          if (configured)
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(dialog, ReaderSpeechMode.configured),
              child: Text(configuredLabel),
            ),
        ],
      );
    },
  ),
);

final class ReaderSpeechControls extends StatelessWidget {
  const ReaderSpeechControls(
    this.speech,
    this.palette, {
    super.key,
    this.previousChapter,
    this.nextChapter,
    this.leavePage,
  });
  final ReaderOfflineSpeech speech;
  final ReaderPalette palette;
  final VoidCallback? previousChapter, nextChapter;
  final VoidCallback? leavePage;

  @override
  Widget build(BuildContext context) {
    final playing =
        speech.status == ReaderSpeechStatus.playing ||
        speech.status == ReaderSpeechStatus.preparing;
    final stopAt = speech.stopAt;
    return Material(
      color: palette.paper,
      elevation: 2,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (speech.message case final detail?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(detail),
            ),
          if (stopAt != null) _stopTimeLabel(context, stopAt),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              if (previousChapter != null)
                IconButton(
                  tooltip: '朗读上一章',
                  icon: const Icon(Icons.first_page),
                  onPressed: previousChapter,
                ),
              IconButton(
                tooltip: '上一句',
                icon: const Icon(Icons.skip_previous_outlined),
                onPressed: speech.hasPrevious ? () => speech.step(-1) : null,
              ),
              if (playing || speech.status == ReaderSpeechStatus.paused)
                IconButton(
                  tooltip: playing ? '暂停朗读' : '继续朗读',
                  icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                  onPressed: playing ? speech.pause : speech.resume,
                ),
              IconButton(
                tooltip: '下一句',
                icon: const Icon(Icons.skip_next_outlined),
                onPressed: speech.hasNext ? () => speech.step(1) : null,
              ),
              if (nextChapter != null)
                IconButton(
                  tooltip: '朗读下一章',
                  icon: const Icon(Icons.last_page),
                  onPressed: nextChapter,
                ),
              IconButton(
                tooltip: '句级高亮',
                icon: const Icon(Icons.highlight_outlined),
                isSelected: speech.highlight,
                selectedIcon: Icon(Icons.highlight, color: palette.accent),
                onPressed: () => speech.setHighlight(!speech.highlight),
              ),
              IconButton(
                tooltip: '跟随朗读',
                icon: const Icon(Icons.my_location_outlined),
                isSelected: speech.follow,
                selectedIcon: Icon(Icons.my_location, color: palette.accent),
                onPressed: () => speech.setFollow(!speech.follow),
              ),
              if (playing || speech.status == ReaderSpeechStatus.paused)
                _stopMenu(stopAt != null),
              if (leavePage != null)
                IconButton(
                  tooltip: '离页继续朗读',
                  icon: const Icon(Icons.exit_to_app),
                  onPressed: leavePage,
                ),
              IconButton(
                tooltip: '停止朗读',
                icon: const Icon(Icons.stop),
                onPressed: speech.stop,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stopTimeLabel(BuildContext context, DateTime stopAt) {
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(stopAt),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return Text('定时停止 $time');
  }

  Widget _stopMenu(bool scheduled) => MenuAnchor(
    menuChildren: [
      for (final minutes in const [15, 30, 60])
        MenuItemButton(
          onPressed: () => speech.setStopAfter(Duration(minutes: minutes)),
          child: Text('$minutes 分钟后'),
        ),
      if (scheduled)
        MenuItemButton(
          onPressed: () => speech.setStopAfter(null),
          child: const Text('取消定时停止'),
        ),
    ],
    builder: (context, menu, _) => IconButton(
      tooltip: '定时停止',
      icon: Icon(scheduled ? Icons.timer : Icons.timer_outlined),
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
    ),
  );
}
