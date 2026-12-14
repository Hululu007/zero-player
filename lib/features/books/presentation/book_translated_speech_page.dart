import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_configured_speech.dart';
import '../application/reader_offline_speech.dart';
import '../domain/book_text_version.dart';
import '../domain/reading_mark.dart';
import 'reader_pagination.dart';
import 'reader_speech_controls.dart';
import 'reader_style.dart';

typedef BilingualSpeechBlock = ({String original, String translated});
typedef BilingualSpeechResume = ({
  ReaderSpeechMode mode,
  bool alternate,
  bool paused,
  DateTime? stopAt,
});
typedef BilingualSpeechChapterTurn = ({
  int direction,
  BilingualSpeechResume resume,
});
typedef BilingualSpeechNeighbors = ({bool previous, bool next});
typedef BilingualLocalSpeech = ({
  String label,
  PrepareReaderSpeechClip Function(bool Function()) prepare,
});
typedef PrepareBilingualModelSpeech =
    Future<ConfiguredSpeechPlayback?> Function(
      BuildContext context,
      String text,
      String rangeLabel,
      bool Function() current,
      CancellationToken lifetime,
    );
typedef BilingualModelSpeech = ({
  int maxParts,
  int maxChunkLength,
  PrepareBilingualModelSpeech prepare,
});

Future<BilingualSpeechChapterTurn?> showBookTranslatedSpeech(
  BuildContext context, {
  required String title,
  required List<BilingualSpeechBlock> blocks,
  required ReaderOfflineSpeech Function() createSpeech,
  required ReaderPreferences style,
  required Listenable accessChanges,
  required bool Function() allowed,
  int initialBlock = 0,
  BilingualLocalSpeech? localSpeech,
  BilingualModelSpeech? modelSpeech,
  BilingualSpeechNeighbors? neighbors,
  BilingualSpeechResume? resume,
  Future<void> Function(CancellationToken)? validateLocal,
  PrepareReaderSpeechDeparture? prepareDeparture,
  PrepareReaderSpeechCache? prepareLocalCache,
}) async {
  if (blocks.isEmpty || !allowed()) return null;
  RangeError.checkValidIndex(initialBlock, blocks, 'initialBlock');
  final route = MaterialPageRoute<BilingualSpeechChapterTurn>(
    builder: (_) => _BookTranslatedSpeechPage(
      title,
      List<BilingualSpeechBlock>.unmodifiable(blocks),
      createSpeech,
      style,
      accessChanges,
      allowed,
      initialBlock,
      localSpeech,
      modelSpeech,
      neighbors,
      resume,
      validateLocal,
      prepareDeparture,
      prepareLocalCache,
    ),
  );
  final result = await Navigator.of(context).push(route);
  if (result != null) await route.completed;
  return result;
}

final class _BookTranslatedSpeechPage extends StatefulWidget {
  const _BookTranslatedSpeechPage(
    this.title,
    this.blocks,
    this.createSpeech,
    this.style,
    this.accessChanges,
    this.allowed,
    this.initialBlock,
    this.localSpeech,
    this.modelSpeech,
    this.neighbors,
    this.resume,
    this.validateLocal,
    this.prepareDeparture,
    this.prepareLocalCache,
  );
  final String title;
  final List<BilingualSpeechBlock> blocks;
  final ReaderOfflineSpeech Function() createSpeech;
  final ReaderPreferences style;
  final Listenable accessChanges;
  final bool Function() allowed;
  final int initialBlock;
  final BilingualLocalSpeech? localSpeech;
  final BilingualModelSpeech? modelSpeech;
  final BilingualSpeechNeighbors? neighbors;
  final BilingualSpeechResume? resume;
  final Future<void> Function(CancellationToken)? validateLocal;
  final PrepareReaderSpeechDeparture? prepareDeparture;
  final PrepareReaderSpeechCache? prepareLocalCache;

  @override
  State<_BookTranslatedSpeechPage> createState() =>
      _BookTranslatedSpeechState();
}

final class _BookTranslatedSpeechState extends State<_BookTranslatedSpeechPage>
    with WidgetsBindingObserver {
  ReaderOfflineSpeech? _speech;
  bool _selecting = false;
  var _viewport = GlobalKey<ReaderViewportState>();
  CancellationToken? _pending;
  CancellationToken? _chapterTurn;
  CancellationToken? _speechOwner;
  ReaderSpeechMode? _speechMode;
  late DateTime? _orderChangeStopAt = widget.resume?.stopAt;
  ModalRoute<dynamic>? _route;
  late bool _alternate = widget.resume?.alternate ?? false;
  bool _foreground = true;
  bool _followingSpeech = false;
  TextRange? _spoken;
  late var _position = readerProgress(0, offset: _exactOffset);
  late int? _exactOffset = _text.offsetOf(widget.initialBlock);
  int? _nextModelOffset;
  late var _text = _BilingualSpeechText(widget.blocks, alternate: _alternate);
  int get _currentOffset => _exactOffset ?? _position.offset ?? 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.accessChanges.addListener(_accessChanged);
    _accessChanged();
    final resume = widget.resume;
    if (resume != null && resume.mode != ReaderSpeechMode.configured) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_start(resume: resume));
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final owner = _speechOwner;
    if (_route?.isCurrent == false && owner != null && !owner.isCancelled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _route?.isCurrent == false) owner.cancel();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _stopActivity();
  }

  void _stopActivity() {
    _orderChangeStopAt = null;
    _pending?.cancel();
    _chapterTurn?.cancel();
    _speechOwner?.cancel();
  }

  void _accessChanged() {
    if (widget.allowed()) return;
    _stopActivity();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = _route;
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _changed() {
    if (!mounted) return;
    final speech = _speech!;
    final owner = _speechOwner;
    final text = _text;
    final visible =
        speech.owns(owner) &&
        (speech.status == ReaderSpeechStatus.playing ||
            speech.status == ReaderSpeechStatus.paused);
    final range = visible ? speech.range : null;
    final follow =
        range != null &&
        range != _spoken &&
        speech.follow &&
        speech.status == ReaderSpeechStatus.playing;
    setState(() => _spoken = range);
    if (follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !widget.allowed() ||
            _text != text ||
            owner?.isCancelled != false ||
            !speech.owns(owner) ||
            _spoken != range ||
            !speech.follow) {
          return;
        }
        _exactOffset = text.offsetOf(text.blockAt(range.start));
        _followingSpeech = true;
        try {
          _viewport.currentState?.jumpToOffset(range.start);
        } finally {
          _followingSpeech = false;
        }
      });
    }
  }

  void _choose(bool alternate) {
    if (_alternate == alternate) return;
    final block = _text.blockAt(_currentOffset);
    final speech = _speech;
    final stopAt = speech != null && speech.owns(_speechOwner)
        ? speech.stopAt
        : _orderChangeStopAt;
    _stopActivity();
    setState(() {
      _orderChangeStopAt = stopAt;
      _alternate = alternate;
      _text = _BilingualSpeechText(widget.blocks, alternate: alternate);
      _exactOffset = _text.offsetOf(block);
      _position = readerProgress(0, offset: _exactOffset);
      _viewport = GlobalKey<ReaderViewportState>();
      _spoken = null;
      _nextModelOffset = null;
    });
  }

  Future<void> _start({
    ReadingRange? selection,
    int? modelOffset,
    BilingualSpeechResume? resume,
  }) async {
    if (_pending != null ||
        _chapterTurn != null ||
        !_foreground ||
        !widget.allowed() ||
        _route?.isCurrent == false) {
      return;
    }
    final body = _text.body;
    final start = selection?.start ?? modelOffset ?? _currentOffset;
    final end = selection?.end ?? body.length;
    if (start >= end ||
        !versionTextBoundary(body, start) ||
        !versionTextBoundary(body, end)) {
      _notice('当前位置后没有可朗读的正文');
      return;
    }
    _speechOwner?.cancel();
    final request = _pending = CancellationToken();
    bool current() =>
        mounted && _foreground && !request.isCancelled && widget.allowed();
    bool allowed() => current() && _route?.isCurrent != false;
    var handedToPlayer = false;
    try {
      final local = widget.localSpeech;
      final model = widget.modelSpeech;
      final mode =
          resume?.mode ??
          (modelOffset != null
              ? ReaderSpeechMode.configured
              : local == null && model == null
              ? ReaderSpeechMode.system
              : await chooseReaderSpeechMode(
                  context,
                  voice: local?.label,
                  configured: model != null,
                  configuredLabel: selection == null ? 'AI 朗读当前段' : 'AI 朗读选区',
                  accessChanges: widget.accessChanges,
                  allowed: current,
                ));
      if (!mounted || mode == null || !allowed()) return;
      if (mode == ReaderSpeechMode.configured) {
        if (model == null) throw const FormatException('此章节的 AI 朗读暂不可用');
        handedToPlayer = await _startModel(
          body,
          start,
          selection?.end,
          request,
          current,
          allowed,
          model,
        );
      } else {
        if (mode == ReaderSpeechMode.localSynthesis && local == null) {
          throw const FormatException('此章节的本机合成朗读暂不可用');
        }
        await widget.validateLocal?.call(request);
        if (!allowed()) return;
        final departure = widget.prepareDeparture == null
            ? null
            : ReaderSpeechDeparture(
                allowed,
                widget.prepareDeparture,
                cached: mode == ReaderSpeechMode.localSynthesis
                    ? widget.prepareLocalCache
                    : null,
              );
        handedToPlayer = true;
        await _play(
          body,
          start,
          end,
          request,
          allowed,
          mode: mode,
          startPaused: resume?.paused ?? false,
          departure: departure,
          prepare: mode == ReaderSpeechMode.localSynthesis
              ? local?.prepare(departure?.allowed ?? allowed)
              : null,
        );
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      request.cancel();
      _notice(error.message);
    } on Exception {
      request.cancel();
      _notice('双语朗读暂不可用');
    } finally {
      if (identical(_pending, request)) _pending = null;
      if (!handedToPlayer) request.cancel();
    }
  }

  Future<bool> _startModel(
    String body,
    int start,
    int? selectedEnd,
    CancellationToken request,
    bool Function() current,
    bool Function() allowed,
    BilingualModelSpeech model,
  ) async {
    final end =
        selectedEnd ??
        ConfiguredSpeechSelection.windowEnd(
          body,
          start,
          maxParts: model.maxParts,
          chunkLength: model.maxChunkLength,
        );
    final scope = body.substring(start, end);
    if (scope.trim().isEmpty) throw const FormatException('该范围没有可朗读正文');
    if (scope.length > ConfiguredSpeechSelection.maxSelectionLength) {
      throw const FormatException('选区过长，请分段确认 AI 朗读');
    }
    final playback = await model.prepare(
      context,
      scope,
      _alternate ? '原译交替范围' : '译文范围',
      current,
      request,
    );
    if (playback == null || !allowed() || !playback.allowed()) return false;
    bool permitted() => allowed() && playback.allowed();
    final cached = playback.cachedPlayback;
    await _play(
      body,
      start,
      end,
      request,
      permitted,
      mode: ReaderSpeechMode.configured,
      prepare: playback.prepare,
      departure: cached == null || widget.prepareDeparture == null
          ? null
          : ReaderSpeechDeparture(
              permitted,
              widget.prepareDeparture,
              cached: cached,
            ),
      maxChunkLength: playback.maxChunkLength,
      onComplete: selectedEnd == null && end < body.length
          ? () => setState(() => _nextModelOffset = end)
          : null,
    );
    return true;
  }

  Future<void> _play(
    String body,
    int start,
    int end,
    CancellationToken request,
    bool Function() allowed, {
    required ReaderSpeechMode mode,
    PrepareReaderSpeechClip? prepare,
    ReaderSpeechDeparture? departure,
    int maxChunkLength = 900,
    bool startPaused = false,
    void Function()? onComplete,
  }) {
    final speech = _speech ??= widget.createSpeech()..addListener(_changed);
    final stopAt = _orderChangeStopAt;
    _orderChangeStopAt = null;
    _pending = null;
    _speechOwner = request;
    _speechMode = mode;
    _nextModelOffset = null;
    return speech.start(
      body: body,
      start: start,
      end: end,
      allowed: allowed,
      access: request,
      matchEachSentence: true,
      prepareClip: prepare,
      departure: departure,
      startPaused: startPaused,
      stopAt: stopAt,
      maxChunkLength: maxChunkLength,
      onRelease: request.cancel,
      onComplete: onComplete,
    );
  }

  Future<void> _turnChapter(int direction) async {
    final speech = _speech;
    final owner = _speechOwner;
    final mode = _speechMode;
    if (_pending != null ||
        _chapterTurn != null ||
        speech == null ||
        mode == null ||
        !speech.owns(owner) ||
        !widget.allowed()) {
      return;
    }
    final resume = (
      mode: mode,
      alternate: _alternate,
      paused: speech.status == ReaderSpeechStatus.paused,
      stopAt: speech.stopAt,
    );
    final turn = _chapterTurn = CancellationToken();
    var leaving = false;
    try {
      await speech.stopOwned(owner);
      if (mounted &&
          _foreground &&
          !turn.isCancelled &&
          widget.allowed() &&
          _route?.isCurrent == true) {
        Navigator.of(context).pop((direction: direction, resume: resume));
        leaving = true;
      }
    } finally {
      if (!leaving && mounted) setState(() => _chapterTurn = null);
    }
  }

  void _notice(String message) {
    if (!mounted || !widget.allowed() || _route?.isCurrent == false) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.accessChanges.removeListener(_accessChanged);
    _speech?.removeListener(_changed);
    _stopActivity();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed()) return const SizedBox.shrink();
    final style = widget.style;
    final palette = style.paper.palette(Theme.of(context).colorScheme);
    final speech = _speech;
    return Scaffold(
      backgroundColor: palette.paper,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: _selecting ? '完成选择' : '选择文本',
            icon: Icon(_selecting ? Icons.done : Icons.select_all),
            onPressed: () {
              if (_selecting) _viewport.currentState?.clearSelection();
              setState(() => _selecting = !_selecting);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('译文')),
                  ButtonSegment(value: true, label: Text('原译按段交替')),
                ],
                selected: {_alternate},
                onSelectionChanged: _chapterTurn == null
                    ? (values) => _choose(values.single)
                    : null,
              ),
              if (_chapterTurn == null &&
                  (speech == null ||
                      !speech.owns(_speechOwner) ||
                      !speech.visible ||
                      speech.status == ReaderSpeechStatus.failed))
                FilledButton.icon(
                  onPressed: _start,
                  icon: const Icon(Icons.volume_up_outlined),
                  label: const Text('开始朗读'),
                ),
              if (_nextModelOffset case final offset?)
                TextButton(
                  onPressed: () => _start(modelOffset: offset),
                  child: const Text('AI 朗读下一段'),
                ),
            ],
          ),
          Expanded(child: _readingViewport(style, palette, speech)),
          if (speech != null && speech.owns(_speechOwner) && speech.visible)
            ReaderSpeechControls(
              speech,
              palette,
              previousChapter: widget.neighbors?.previous == true
                  ? () => _turnChapter(-1)
                  : null,
              nextChapter: widget.neighbors?.next == true
                  ? () => _turnChapter(1)
                  : null,
              leavePage: speech.canContinueAway(_speechOwner)
                  ? () => leaveWithReaderSpeech(context, speech, _speechOwner)
                  : null,
            ),
        ],
      ),
    );
  }

  Widget _readingViewport(
    ReaderPreferences style,
    ReaderPalette palette,
    ReaderOfflineSpeech? speech,
  ) => NotificationListener<ScrollUpdateNotification>(
    onNotification: (event) {
      // Initial layout may clamp to an earlier line near the end of the text.
      // Keep the exact entry until scrolling or the spoken cursor supersedes it.
      if (event.depth == 0 && !_followingSpeech) _exactOffset = null;
      return false;
    },
    child: ReaderViewport(
      key: _viewport,
      text: _text.body,
      titleLength: 0,
      style: style.bodyStyle.copyWith(color: palette.ink),
      palette: palette,
      mode: ReaderTurnMode.scroll,
      animate: style.animate,
      texture: style.texture,
      margin: style.margin,
      paragraphSpacing: style.paragraphSpacing,
      selecting: _selecting,
      initial: _position,
      highlight: speech?.highlight == true ? _spoken : null,
      onProgress: (value) => _position = value,
      canCross: (_) => false,
      onBoundary: (_) {},
      onSelection: (_) {},
      onAnnotate: null,
      onSpeakSelection: (selection) => _start(selection: selection),
    ),
  );
}

final class _BilingualSpeechText {
  _BilingualSpeechText(
    List<BilingualSpeechBlock> blocks, {
    required bool alternate,
  }) {
    final text = StringBuffer();
    for (final block in blocks) {
      if (_starts.isNotEmpty) text.write('\n\n');
      _starts.add(text.length);
      if (alternate) {
        text.write(block.original);
        text.write('\n\n');
      }
      text.write(block.translated);
      _ends.add(text.length);
    }
    body = text.toString();
  }

  final _starts = <int>[];
  final _ends = <int>[];
  late final String body;

  int offsetOf(int block) => _starts[block];

  int blockAt(int offset) {
    var first = 0;
    var last = _ends.length - 1;
    while (first < last) {
      final middle = (first + last) ~/ 2;
      if (offset < _ends[middle]) {
        last = middle;
      } else {
        first = middle + 1;
      }
    }
    return first;
  }
}
