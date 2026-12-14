import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/reader_local_speech.dart';
import '../domain/book.dart';

Future<void> showReaderSpeechCache(
  BuildContext context, {
  required ReaderSpeechCache cache,
  required bool Function() allowed,
  required Listenable changes,
  Book? book,
}) => showDialog<void>(
  context: context,
  builder: (_) => _cacheAccess(
    changes,
    allowed,
    _SpeechCacheDialog(cache, allowed, changes, book),
  ),
);

Widget _cacheAccess(
  Listenable changes,
  bool Function() allowed,
  Widget child,
) => ListenableBuilder(
  listenable: changes,
  child: child,
  builder: (context, child) {
    if (allowed()) return child!;
    final route = ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    return const SizedBox.shrink();
  },
);

final class _SpeechCacheDialog extends StatefulWidget {
  const _SpeechCacheDialog(this.cache, this.allowed, this.changes, this.book);
  final ReaderSpeechCache cache;
  final bool Function() allowed;
  final Listenable changes;
  final Book? book;

  @override
  State<_SpeechCacheDialog> createState() => _SpeechCacheDialogState();
}

final class _SpeechCacheDialogState extends State<_SpeechCacheDialog> {
  ReaderSpeechCacheUsage? _usage;
  bool _busy = false;
  String? _failure;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  void _check() {
    if (!mounted || !widget.allowed()) throw const RequestCancelled();
  }

  Future<void> _refresh([Future<void> Function()? change]) async {
    if (_busy || !widget.allowed()) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await change?.call();
      final next = await widget.cache.usage(book: widget.book, check: _check);
      _check();
      setState(() => _usage = next);
    } on RequestCancelled {
      return;
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _failure = '暂时无法管理朗读缓存');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear(Book book) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => _cacheAccess(
        widget.changes,
        widget.allowed,
        AlertDialog(
          title: const Text('清除本书音频缓存？'),
          content: const Text('下次朗读这些文本时会重新合成。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('清除'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await _refresh(() => widget.cache.clearBook(book, _check));
    }
  }

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    final book = widget.book;
    return AlertDialog(
      title: Text(book == null ? '朗读缓存' : '本书朗读缓存'),
      scrollable: true,
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (usage != null) ...[
              Text('普通书占用 ${_size(usage.storedBytes)}'),
              Text('当前容量上限 ${_size(usage.limitBytes)}'),
              if (book != null) ...[
                Text('本书占用 ${_size(usage.bookBytes)}'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('保留本书离线音频'),
                  value: usage.keepOffline,
                  onChanged: _busy
                      ? null
                      : (keep) => _refresh(
                          () => widget.cache.keepOffline(book, keep, _check),
                        ),
                ),
                TextButton(
                  onPressed: _busy || usage.bookBytes == 0
                      ? null
                      : () => _clear(book),
                  child: const Text('清除本书缓存'),
                ),
              ],
            ],
            if (_busy) const LinearProgressIndicator(),
            if (_failure case final failure?) Text(failure),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  static String _size(int bytes) => bytes < 1024
      ? '$bytes B'
      : bytes < (1 << 20)
      ? '${(bytes / 1024).toStringAsFixed(1)} KiB'
      : '${(bytes / (1 << 20)).toStringAsFixed(1)} MiB';
}
