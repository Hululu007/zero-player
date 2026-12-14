import 'package:flutter/material.dart';

import '../../settings/data/model_scene_bindings.dart';
import '../application/book_configured_chapter_translation.dart';
import '../application/book_reading_assistant.dart';

Future<bool?> showBookConfiguredTranslationReview(
  BuildContext context,
  ConfiguredTranslationDraft draft, {
  required String scopeTitle,
  required bool Function() allowed,
  required Listenable changes,
}) => showDialog<bool>(
  context: context,
  builder: (_) => ListenableBuilder(
    listenable: changes,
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
      return _TranslationRequestReview(draft, scopeTitle, allowed);
    },
  ),
);

final class _TranslationRequestReview extends StatelessWidget {
  const _TranslationRequestReview(this.draft, this.scopeTitle, this.allowed);
  final ConfiguredTranslationDraft draft;
  final String scopeTitle;
  final bool Function() allowed;

  @override
  Widget build(BuildContext context) {
    final service = draft.plan.binding!.service!;
    final whole = draft.chapterCount > 1;
    final online = draft.plan.scene == ModelScene.onlineTranslation;
    final unit = online ? '原文字符' : '请求字符';
    final requests = draft.requestsForReview.toList();
    final characters = requests.fold(
      0,
      (sum, item) => sum + item.draft.request.characters,
    );
    final tokens = requests.fold(
      0,
      (sum, item) => sum + item.draft.request.completionTokens,
    );
    final usage = draft.usage;
    return AlertDialog(
      title: Text(
        online
            ? '核对在线翻译请求'
            : whole
            ? '核对整书模型请求'
            : '核对本章模型请求',
      ),
      scrollable: true,
      content: SizedBox(
        width: 620,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('$scopeTitle · ${draft.language}'),
            Text([service.label, if (!online) service.model].join(' · ')),
            if (online)
              Text('${draft.sourceLanguage ?? "自动识别"} → ${draft.language}'),
            if (requests.isNotEmpty)
              SelectableText(requests.first.draft.request.endpoint.toString()),
            if (requests.isNotEmpty && requests.first.draft.sendsToService)
              const Text('确认后仅向上方 HTTPS 地址发送本轮核对的各段请求。'),
            Text(
              whole
                  ? '整书共 ${draft.chapterCount} 章 · ${draft.total} 段 · 待发 ${draft.remaining.requests} 次'
                  : '本章共 ${draft.total} 段 · 待发 ${draft.remaining.requests} 次',
            ),
            Text('待发 ${draft.remaining.characters} $unit'),
            if (draft case ConfiguredWholeDraft(
              :final dependencies,
            ) when !dependencies.isEmpty)
              Text('前章摘要用于 ${dependencies.chapters.length} 章'),
            Text('本轮最多新增 ${requests.length} 次 · $characters $unit'),
            if (requests.isNotEmpty)
              if (online)
                const Text('实际额度及费用由 Azure 资源套餐决定')
              else
                Text('本轮最大输出 $tokens token · 实际费用未知'),
            Text(
              '今日用量（UTC） ${usage.requests}/${usage.budget.requests} 次 · '
              '${usage.characters}/${usage.budget.characters} $unit',
            ),
            if (requests.any(
              (item) => item.draft.state == BookConfiguredRequestState.pending,
            ))
              const Text('上次请求结果未知，重试可能再次计费'),
            if (!draft.complete)
              Text(
                requests.isEmpty
                    ? '今日剩余额度不足以翻译下一段'
                    : '本轮覆盖前 ${draft.approvedBlocks} 段，可保留进度后继续',
              ),
            if (requests.isNotEmpty && !draft.canRun) const Text('模型服务尚未接通'),
            for (final (:chapter, :block, draft: request) in requests)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  '${whole ? '${chapter.title} · ' : ''}'
                  '第 ${block + 1} 段 · ${request.request.byteLength} 字节',
                ),
                children: [
                  if (request.contextChapters.isNotEmpty)
                    Text('前章摘要 · ${request.contextChapters.join('、')}'),
                  SelectableText(request.request.jsonBody),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消核对'),
        ),
        FilledButton(
          onPressed: draft.canRun && allowed()
              ? () => Navigator.pop(context, true)
              : null,
          child: Text(requests.isEmpty ? '读取已完成段落' : '确认并翻译'),
        ),
      ],
    );
  }
}
