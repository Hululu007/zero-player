part of 'book_detail_page.dart';

enum _OriginalAction { save, replenish, backup }

extension _BookDetailOriginal on _BookDetailPageState {
  Widget _originalAction() {
    final action = OutlinedButton.icon(
      onPressed: _busy ? null : _manageOriginal,
      icon: const Icon(Icons.description_outlined),
      label: const Text('原文件'),
    );
    if (!isArchivedBookWork(_book)) return action;
    return FutureBuilder<bool>(
      future: _books.localBooks.hasArchivedOriginal(_book),
      builder: (_, snapshot) =>
          snapshot.data == true ? action : const SizedBox.shrink(),
    );
  }

  Future<void> _manageOriginal() => _run((token) async {
    final book = _book;
    final library = _books.localBooks;
    final vault = _books.store.vault;
    final private = await _books.store.isPrivateBook(book.id);
    final session = private ? vault.captureSession() : null;
    bool allowed() {
      if (!mounted ||
          token.isCancelled ||
          !identical(_book, book) ||
          !_pageBookAllowed ||
          _books.policy.supervision.enabled ||
          _books.policy.supervision.corrupted ||
          private != vault.isPrivate(book.id)) {
        return false;
      }
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    }

    final status = await library.originalStatus(book);
    if (!mounted || !allowed()) return;
    final changes = Listenable.merge([
      _books.policy,
      _books.moduleChanges,
      vault,
    ]);
    final action = await showDialog<_OriginalAction>(
      context: context,
      builder: (dialog) => ListenableBuilder(
        listenable: changes,
        builder: (_, _) {
          if (allowed()) {
            return _originalDialog(
              dialog,
              status,
              canBackup: !private && !isArchivedBookWork(book),
            );
          }
          final route = ModalRoute.of(dialog);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route != null && route.isActive) {
              route.navigator?.removeRoute(route);
            }
          });
          return const SizedBox.shrink();
        },
      ),
    );
    if (!allowed() || action == null) return;
    if (action == _OriginalAction.save) {
      await library.exportOriginal(book, token);
      if (allowed()) _toast('已另存原文件');
      return;
    }
    if (action == _OriginalAction.backup) {
      await library.backupWork(book, token);
      if (allowed()) _toast('已保存作品包');
      return;
    }
    final format = await library.documentFormat(book);
    if (!allowed()) return;
    void revoke() {
      if (!allowed()) token.cancel();
    }

    changes.addListener(revoke);
    try {
      final updated = await const LocalBookPicker().read(token, (file) async {
        if (!allowed()) return false;
        await library.replenishOriginal(book, file, cancellation: token);
        return true;
      }, originalFormat: format);
      if (updated == true && allowed()) _toast('已校验并补齐原文件');
    } finally {
      changes.removeListener(revoke);
    }
  });

  Widget _originalDialog(
    BuildContext dialog,
    BookOriginalStatus status, {
    required bool canBackup,
  }) {
    final state = status.state;
    final canReplenish =
        !isArchivedBookWork(_book) &&
        (state == BookOriginalState.missing ||
            state == BookOriginalState.unregistered) &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(_book.uri.path);
    final message = switch (state) {
      BookOriginalState.available => status.original!.filename,
      BookOriginalState.missing || BookOriginalState.unregistered =>
        canReplenish ? '原文件待补齐。请选择与导入摘要一致的文件。' : '此记录没有可核对的原文件摘要。',
      BookOriginalState.corrupt => '原文件摘要校验失败。',
      BookOriginalState.locked => '请先解锁私密书架。',
    };
    return AlertDialog(
      title: const Text('原文件'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('关闭'),
        ),
        if (canReplenish)
          FilledButton(
            onPressed: () => Navigator.pop(dialog, _OriginalAction.replenish),
            child: const Text('选择原文件'),
          ),
        if (state == BookOriginalState.available)
          FilledButton(
            onPressed: () => Navigator.pop(dialog, _OriginalAction.save),
            child: const Text('另存原文件'),
          ),
        if (canBackup && state == BookOriginalState.available)
          FilledButton.tonal(
            onPressed: () => Navigator.pop(dialog, _OriginalAction.backup),
            child: const Text('备份作品'),
          ),
      ],
    );
  }
}
