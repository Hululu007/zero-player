import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_adopted_translation_history.dart';
import 'book_bilingual_paragraph.dart';
import 'book_translated_speech_page.dart' show BilingualSpeechChapterTurn;
import 'book_translation_navigation.dart';
import 'book_translation_paragraphs.dart';
import 'book_translation_proofread_dialog.dart';

typedef AdoptedTranslationCorrection =
    Future<AdoptedTranslationRevision> Function(
      AdoptedTranslationRevision,
      Map<int, String>,
      CancellationToken,
    );
typedef AdoptedTranslationHistoryReader =
    Future<List<AdoptedTranslationRevisionLabel>> Function(
      String,
      CancellationToken,
    );
typedef AdoptedTranslationRevisionReader =
    Future<AdoptedTranslationRevision> Function(String, int, CancellationToken);
typedef ReadAdoptedTranslationAloud =
    Future<BilingualSpeechChapterTurn?> Function(
      BuildContext,
      AdoptedChapterTranslation,
      int block,
    );

Future<AdoptedTranslationExit?> showAdoptedChapterTranslations(
  BuildContext context, {
  required List<AdoptedTranslationRevision> translations,
  required String body,
  required Listenable accessChanges,
  required bool Function() allowed,
  required AdoptedTranslationCorrection correct,
  required AdoptedTranslationHistoryReader history,
  required AdoptedTranslationRevisionReader readRevision,
  String? initialLanguage,
  List<ChapterTranslationSettings> settings = const [],
  bool olderSource = false,
  bool offerUpdate = false,
  TranslationReaderNavigation? navigation,
  Future<AdoptedTranslationExit?> Function(BuildContext)? openOlder,
  ReadAdoptedTranslationAloud? readAloud,
}) => showDialog<AdoptedTranslationExit>(
  context: context,
  builder: (_) => _AdoptedTranslationsDialog(
    translations: translations,
    body: body,
    accessChanges: accessChanges,
    allowed: allowed,
    correct: correct,
    history: history,
    readRevision: readRevision,
    initialLanguage: initialLanguage,
    settings: settings,
    olderSource: olderSource,
    offerUpdate: offerUpdate,
    navigation: navigation,
    openOlder: openOlder,
    readAloud: readAloud,
  ),
);

final class _AdoptedTranslationsDialog extends StatefulWidget {
  const _AdoptedTranslationsDialog({
    required this.translations,
    required this.body,
    required this.accessChanges,
    required this.allowed,
    required this.correct,
    required this.history,
    required this.readRevision,
    required this.initialLanguage,
    required this.settings,
    required this.olderSource,
    required this.offerUpdate,
    this.navigation,
    this.openOlder,
    this.readAloud,
  });

  final List<AdoptedTranslationRevision> translations;
  final String body;
  final Listenable accessChanges;
  final bool Function() allowed;
  final AdoptedTranslationCorrection correct;
  final AdoptedTranslationHistoryReader history;
  final AdoptedTranslationRevisionReader readRevision;
  final String? initialLanguage;
  final List<ChapterTranslationSettings> settings;
  final bool olderSource, offerUpdate;
  final TranslationReaderNavigation? navigation;
  final Future<AdoptedTranslationExit?> Function(BuildContext)? openOlder;
  final ReadAdoptedTranslationAloud? readAloud;

  @override
  State<_AdoptedTranslationsDialog> createState() =>
      _AdoptedTranslationsState();
}

final class _AdoptedTranslationsState
    extends State<_AdoptedTranslationsDialog> {
  late final _current = {
    for (final item in widget.translations) item.value.language: item,
  };
  late var _language = _current.containsKey(widget.initialLanguage)
      ? widget.initialLanguage!
      : _current.keys.first;
  var _display = BookTranslationDisplay.bilingual;
  late var _leading = widget.navigation?.initialOffset ?? 0;
  ({int offset, int request})? _destination;
  var _navigating = false;
  AdoptedTranslationRevision? _past;
  CancellationToken? _reading;
  var _editing = false;
  var _browsing = false;
  var _openingSpeech = false;
  String? _message;

  Future<void> _openSpeech(
    ReadAdoptedTranslationAloud readAloud,
    AdoptedChapterTranslation translation,
  ) async {
    if (_openingSpeech || !widget.allowed()) return;
    _openingSpeech = true;
    try {
      final turn = await readAloud(
        context,
        translation,
        translation.blockAt(_leading),
      );
      if (turn != null &&
          mounted &&
          widget.allowed() &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(
          context,
          AdoptedTranslationExit.speech((
            language: translation.language,
            turn: turn,
          )),
        );
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _message = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _message = '此章的双语朗读暂不可用');
    } finally {
      _openingSpeech = false;
    }
  }

  Future<void> _openParagraphs(AdoptedChapterTranslation translation) async {
    if (_navigating || !widget.allowed()) return;
    setState(() => _navigating = true);
    try {
      var bookmarks = const <TranslationBookmark>[];
      var bookmarksUnavailable = false;
      try {
        bookmarks = await widget.navigation?.loadBookmarks() ?? const [];
      } on Exception {
        bookmarksUnavailable = true;
      }
      if (!mounted || !widget.allowed()) return;
      final index = await chooseTranslationParagraph(
        context,
        selected: translation.blockAt(_leading),
        count: translation.blocks.length,
        bookmarks: [
          for (final bookmark in bookmarks)
            (
              index: translation.blockAt(bookmark.offset),
              excerpt: bookmark.excerpt,
            ),
        ],
        bookmarksUnavailable: bookmarksUnavailable,
        accessChanges: widget.accessChanges,
        allowed: widget.allowed,
      );
      if (index == null || !mounted || !widget.allowed()) return;
      final offset = translation.blocks[index].start;
      setState(() {
        _leading = offset;
        _destination = (
          offset: offset,
          request: (_destination?.request ?? 0) + 1,
        );
        _message = null;
      });
    } on Exception {
      if (mounted && widget.allowed()) {
        setState(() => _message = '暂时无法定位段落');
      }
    } finally {
      if (mounted) setState(() => _navigating = false);
    }
  }

  Future<void> _saveParagraphBookmark(AdoptedTranslationBlock block) async {
    if (_navigating || !widget.allowed()) return;
    setState(() => _navigating = true);
    try {
      await widget.navigation!.saveBookmark((
        start: block.start,
        end: block.end,
      ));
      if (mounted && widget.allowed()) {
        setState(() => _message = '已保存本段书签');
      }
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _message = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _message = '无法保存本段书签');
    } finally {
      if (mounted) setState(() => _navigating = false);
    }
  }

  Future<void> _proofread() async {
    if (_reading != null || _editing || !widget.allowed()) return;
    final before = _current[_language]!;
    _editing = true;
    try {
      final after = await showBookTranslationProofread(
        context,
        revision: before,
        body: widget.body,
        accessChanges: widget.accessChanges,
        allowed: widget.allowed,
        save: (edits, token) => widget.correct(before, edits, token),
      );
      if (after == null || !mounted || !widget.allowed()) return;
      setState(() {
        _current[after.value.language] = after;
        _message = '已保存修订 ${after.number}';
      });
    } finally {
      _editing = false;
    }
  }

  Future<void> _openHistory() async {
    if (_reading != null || _editing || !widget.allowed()) return;
    final token = CancellationToken();
    final language = _language;
    bool allowed() => mounted && !token.isCancelled && widget.allowed();
    setState(() {
      _reading = token;
      _message = null;
    });
    try {
      final history = await widget.history(language, token);
      if (!mounted || !allowed()) return;
      final number = await _chooseRevision(history, allowed);
      if (number == null || !allowed()) return;
      final revision = await widget.readRevision(language, number, token);
      if (!allowed()) return;
      setState(() {
        _past = number == _current[language]?.number ? null : revision;
      });
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) setState(() => _message = error.message);
    } on Exception {
      if (allowed()) setState(() => _message = '暂时无法读取修订记录');
    } finally {
      if (mounted) setState(() => _reading = null);
    }
  }

  Future<void> _browseOlder() async {
    if (_browsing || _reading != null || !widget.allowed()) return;
    setState(() => _browsing = true);
    try {
      final update = await widget.openOlder!(context);
      if (update != null && mounted && widget.allowed()) {
        Navigator.pop(context, update);
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _message = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _message = '暂时无法读取旧正文译文');
    } finally {
      if (mounted) setState(() => _browsing = false);
    }
  }

  Future<int?> _chooseRevision(
    List<AdoptedTranslationRevisionLabel> items,
    bool Function() allowed,
  ) => showDialog<int>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: widget.accessChanges,
      builder: (context, _) => AlertDialog(
        title: const Text('修订记录'),
        content: !allowed()
            ? const Text('当前规则限制访问')
            : items.isEmpty
            ? const Text('没有可读的修订')
            : SizedBox(
                width: 360,
                height: (MediaQuery.sizeOf(context).height * .42).clamp(
                  100,
                  350,
                ),
                child: ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final entry = items[index];
                    return ListTile(
                      title: Text('修订 ${entry.number}'),
                      subtitle: Text(
                        entry.proofread
                            ? '人工校对'
                            : entry.number == 1
                            ? '初次采用'
                            : '重新采用',
                      ),
                      onTap: () {
                        if (allowed()) Navigator.pop(context, entry.number);
                      },
                    );
                  },
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    _reading?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.accessChanges,
    builder: (context, _) {
      final allowed = widget.allowed();
      final past = _past;
      final revision = past ?? _current[_language]!;
      final readAloud = widget.readAloud;
      final outdated = _outdated(revision.value);
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        constraints: const BoxConstraints(maxWidth: 960),
        titlePadding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        actionsPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        title: const Text('已采用译文'),
        content: allowed ? _viewer(revision, outdated) : const Text('当前规则限制访问'),
        actions: [
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              if (allowed && past == null && readAloud != null)
                TextButton.icon(
                  onPressed: () => _openSpeech(readAloud, revision.value),
                  icon: const Icon(Icons.volume_up_outlined),
                  label: const Text('双语朗读'),
                ),
              if (allowed)
                TextButton(
                  onPressed: _reading == null ? _openHistory : null,
                  child: const Text('修订记录'),
                ),
              if (allowed && past == null && !widget.olderSource)
                TextButton(onPressed: _proofread, child: const Text('校对译文')),
              if (allowed && widget.openOlder != null)
                TextButton(
                  onPressed: _browsing ? null : _browseOlder,
                  child: const Text('旧正文译文'),
                ),
              if (allowed && widget.offerUpdate && outdated != null)
                TextButton(
                  onPressed: () => Navigator.pop(
                    context,
                    AdoptedTranslationExit.update(revision.value.language),
                  ),
                  child: const Text('更新本章译文'),
                ),
              if (allowed && past != null)
                TextButton(
                  onPressed: () => setState(() => _past = null),
                  child: const Text('返回当前译文'),
                ),
              if (allowed && widget.navigation != null)
                TextButton(
                  onPressed: () => Navigator.pop(
                    context,
                    AdoptedTranslationExit.original(
                      revision
                          .value
                          .blocks[revision.value.blockAt(_leading)]
                          .start,
                    ),
                  ),
                  child: const Text('返回原文'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        ],
      );
    },
  );

  String? _outdated(AdoptedChapterTranslation translation) {
    final before = translation.origin?.settings;
    final after =
        widget.settings
            .where((settings) => settings.provider == before?.provider)
            .firstOrNull ??
        widget.settings.firstOrNull;
    final changes = [
      if (widget.olderSource) '正文',
      if (before != null && after != null) ...[
        if (before.glossary != after.glossary) '术语表',
        if (before.prompt != after.prompt) '提示词模板',
        if (before.provider != after.provider) '翻译模型',
      ],
    ];
    return changes.isEmpty ? null : '旧译 · ${changes.join('、')}已变更';
  }

  Widget _viewer(AdoptedTranslationRevision revision, String? outdated) =>
      SizedBox(
        width: 916,
        height: MediaQuery.sizeOf(context).height * .70,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_current.length > 1)
              DropdownButton<String>(
                value: _language,
                isExpanded: true,
                items: [
                  for (final language in _current.keys)
                    DropdownMenuItem(value: language, child: Text(language)),
                ],
                onChanged: _reading != null
                    ? null
                    : (value) => setState(() {
                        _language = value!;
                        _past = null;
                        _message = null;
                      }),
              ),
            Text('${revision.value.language} · 修订 ${revision.number}'),
            if (outdated != null) Text(outdated),
            _paragraphToolbar(revision.value),
            if (_reading != null) const LinearProgressIndicator(),
            if (_message case final message?) Text(message),
            Expanded(
              child: BookTranslationParagraphs(
                translation: revision.value,
                body: widget.body,
                display: _display,
                initialOffset: _leading,
                destination: _destination,
                onLeadingOffset: (offset) {
                  if (mounted && offset != _leading) {
                    setState(() => _leading = offset);
                  }
                },
              ),
            ),
          ],
        ),
      );

  Widget _paragraphToolbar(AdoptedChapterTranslation translation) {
    final index = translation.blockAt(_leading);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      children: [
        for (final mode in BookTranslationDisplay.values)
          ChoiceChip(
            label: Text(mode.label),
            selected: _display == mode,
            onSelected: (selected) {
              if (selected) setState(() => _display = mode);
            },
          ),
        TextButton(
          onPressed: _navigating ? null : () => _openParagraphs(translation),
          child: Text('第 ${index + 1} 段'),
        ),
        if (widget.navigation != null)
          IconButton(
            onPressed: _navigating
                ? null
                : () => _saveParagraphBookmark(translation.blocks[index]),
            tooltip: '保存本段书签',
            icon: const Icon(Icons.bookmark_add_outlined),
          ),
      ],
    );
  }
}
