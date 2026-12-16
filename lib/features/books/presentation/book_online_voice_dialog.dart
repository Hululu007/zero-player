import 'package:flutter/material.dart';

import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../application/legado_online_speech.dart';
import '../data/books_repository.dart';
import '../data/legado/legado_speech_engine.dart';
import '../domain/book.dart';

Future<OnlineSpeechSession?> chooseOnlineVoice(
  BuildContext context,
  BooksRepository books,
  Book book,
  BookChapter chapter,
  List<LegadoSpeechEngine> voices,
  bool Function() current,
  bool Function() allowed, {
  required bool selected,
}) async {
  final sharing = books.modelSharingPolicy?.call();
  if (sharing == null || !current()) return null;
  final catalog = OnlineBookVoices(books);
  var filter = '';
  final voice = await showDialog<LegadoSpeechEngine>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, refresh) => ListenableBuilder(
        listenable: Listenable.merge([
          books.policy,
          books.store.vault,
          books.sourceRiskChanges,
        ]),
        builder: (context, _) {
          final shown = current()
              ? voices
                    .where(
                      (voice) =>
                          catalog.permitted(voice) &&
                          '${voice.name} ${voice.endpoint.host}'
                              .toLowerCase()
                              .contains(filter),
                    )
                    .toList()
              : <LegadoSpeechEngine>[];
          return AlertDialog(
            title: const Text('在线朗读'),
            content: SizedBox(
              width: 440,
              height: 420,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      hintText: '查找音色或服务域名',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) =>
                        refresh(() => filter = value.trim().toLowerCase()),
                  ),
                  Expanded(
                    child: shown.isEmpty
                        ? const Center(child: Text('没有可用音色'))
                        : ListView.builder(
                            itemCount: shown.length,
                            itemBuilder: (_, i) => ListTile(
                              title: Text(shown[i].name),
                              subtitle: Text(shown[i].endpoint.host),
                              onTap: () => Navigator.pop(dialog, shown[i]),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
            ],
          );
        },
      ),
    ),
  );
  if (voice == null || !context.mounted || !allowed()) return null;
  final target = OnlineSpeechSession.target(voice);
  void check() {
    if (!allowed() ||
        books.store.vault.isPrivate(book.id) ||
        !catalog.permitted(voice)) {
      throw const ContentBlocked();
    }
    books.requireBook(book, chapter);
  }

  await sharing.load();
  if (!context.mounted || !allowed()) return null;
  check();
  final decision = sharing.evaluate(
    target,
    readable: true,
    privateBook: false,
    vaultUnlocked: false,
  );
  if (decision != ExternalSharingDecision.allowed &&
      decision != ExternalSharingDecision.consentRequired) {
    throw const ContentBlocked();
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('允许在线朗读？'),
      content: Text(
        '将把${selected ? "选中的文字" : "从当前位置到本章结尾的文字"}逐句发送到 ${voice.endpoint.host}，由第三方合成音频。服务方可能记录请求。\n\n应用会保存此服务的朗读授权，可在外发授权中撤销。切换章节后需重新选择。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, true),
          child: const Text('允许并朗读'),
        ),
      ],
    ),
  );
  if (confirmed != true || !allowed()) return null;
  check();
  if (decision == ExternalSharingDecision.consentRequired) {
    await sharing.setConsent(target, true, checkCurrent: check);
  }
  check();
  return OnlineSpeechSession(books, book, chapter, voice, sharing, allowed);
}
