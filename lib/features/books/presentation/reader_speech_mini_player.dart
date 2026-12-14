import 'package:flutter/material.dart';

import '../application/reader_offline_speech.dart';

/// Owns a common overlay for the router and the player controls above it.
final class ReaderSpeechFrame extends StatefulWidget {
  const ReaderSpeechFrame({
    super.key,
    required this.child,
    required this.activity,
    required this.findPlayer,
  });
  final Widget child;
  final Listenable activity;
  final ReaderOfflineSpeech? Function() findPlayer;

  @override
  State<ReaderSpeechFrame> createState() => _ReaderSpeechFrameState();
}

final class _ReaderSpeechFrameState extends State<ReaderSpeechFrame> {
  late final _content = OverlayEntry(builder: _buildContent);

  @override
  void didUpdateWidget(ReaderSpeechFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    _content.markNeedsBuild();
  }

  Widget _buildContent(BuildContext context) => Column(
    children: [
      Expanded(child: widget.child),
      ListenableBuilder(
        listenable: widget.activity,
        builder: (_, _) => switch (widget.findPlayer()) {
          final speech? => ReaderSpeechMiniPlayer(speech: speech),
          null => const SizedBox.shrink(),
        },
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_content]);

  @override
  void dispose() {
    _content.remove();
    _content.dispose();
    super.dispose();
  }
}

final class ReaderSpeechMiniPlayer extends StatefulWidget {
  const ReaderSpeechMiniPlayer({super.key, required this.speech});
  final ReaderOfflineSpeech speech;

  @override
  State<ReaderSpeechMiniPlayer> createState() => _ReaderSpeechMiniPlayerState();
}

final class _ReaderSpeechMiniPlayerState extends State<ReaderSpeechMiniPlayer> {
  ReaderSpeechInterruption? _observed;

  @override
  void initState() {
    super.initState();
    _observed = widget.speech.interruption;
    widget.speech.addListener(_changed);
  }

  @override
  void didUpdateWidget(ReaderSpeechMiniPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speech == widget.speech) return;
    oldWidget.speech.removeListener(_changed);
    _observed = widget.speech.interruption;
    widget.speech.addListener(_changed);
  }

  void _changed() {
    final reason = widget.speech.interruption;
    if (reason == _observed) return;
    _observed = reason;
    final message = switch (reason) {
      ReaderSpeechInterruption.access => '内容权限或版本已变化，朗读已停止',
      ReaderSpeechInterruption.otherPlayback => '已为其他播放器停止朗读',
      ReaderSpeechInterruption.appBackground => '应用离开前台，朗读已停止',
      ReaderSpeechInterruption.desktopSession => 'Windows 会话已锁定或挂起，朗读已停止',
      ReaderSpeechInterruption.deviceLock => '设备屏幕已关闭或锁定，朗读已停止',
      ReaderSpeechInterruption.audioFocus => '音频焦点已交给其他应用，朗读已停止',
      ReaderSpeechInterruption.readerChanged => '阅读章节或版本已切换，朗读已停止',
      ReaderSpeechInterruption.audioOutput => '音频输出中断，朗读已停止',
      ReaderSpeechInterruption.cachedClipMissing => '这一句没有可用的离线语音，请回阅读器继续',
      null => null,
    };
    if (message == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _observed == reason) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(message)));
      }
    });
  }

  @override
  void dispose() {
    widget.speech.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.speech,
    builder: (context, _) {
      final speech = widget.speech;
      if (!speech.active) return const SizedBox.shrink();
      final paused = speech.status == ReaderSpeechStatus.paused;
      final state = paused
          ? '朗读已暂停'
          : speech.loading
          ? '正在准备朗读'
          : '离页朗读中';
      return Material(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Icon(Icons.record_voice_over_outlined),
              ),
              Expanded(
                child: Text(
                  '${speech.title} · $state',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: paused ? '继续朗读' : '暂停朗读',
                onPressed: speech.toggle,
                icon: Icon(paused ? Icons.play_arrow : Icons.pause),
              ),
              IconButton(
                tooltip: '下一句',
                onPressed: speech.hasNext ? () => speech.step(1) : null,
                icon: const Icon(Icons.skip_next_outlined),
              ),
              IconButton(
                tooltip: '停止朗读',
                onPressed: speech.stop,
                icon: const Icon(Icons.stop),
              ),
            ],
          ),
        ),
      );
    },
  );
}
