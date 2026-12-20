part of 'book_download_coordinator.dart';

extension _BookDownloadRange on BookDownloadCoordinator {
  Future<void> _downloadRange(
    BookDownloadTask task,
    List<BookChapter> chapters,
    BookDownloadPlan plan,
    Map<String, String> blockedReasons,
    Map<String, String> failedReasons,
    _BookAggregateScan? scan, {
    required bool initial,
  }) async {
    final book = task.book;
    final token = task.token;
    // All workers share a single lazy search. A matching verified result can
    // be used while the slower catalogues are still being fetched.
    _BookAggregateScan? lazyScan;
    _BookAggregateScan search() =>
        scan ?? (lazyScan ??= _startAggregateScan(task, aggregate: false));
    final fallback = _BookFallbackRoutes(repository, task);
    void saved(BookChapter chapter) {
      task.savedChapterIds.add(chapter.id);
      blockedReasons.remove(chapter.id);
      failedReasons.remove(chapter.id);
    }

    void blocked(BookChapter chapter, ChapterContentBlocked error) {
      task.failures++;
      task.blockedChapters[chapter.id] = error;
      failedReasons.remove(chapter.id);
      blockedReasons[chapter.id] = error.supervised ? '监管关键词命中' : '成人正文规则命中';
      task.error = '部分章节正文触发过滤，已跳过并继续下载其他章节；可验证复核或设置替换后续传';
    }

    Future<void> process(
      List<BookChapter> chapters,
      DirectBookText? direct,
    ) async {
      var cursor = 0;
      final workers = _concurrencyFor(book, chapters.length);
      final queueText = book.kind == BookKind.text && direct == null;
      final clock = Stopwatch()..start();
      final delayed =
          <({BookChapter chapter, BookRetryBudget budget, Duration due})>[];
      final probing =
          !queueText &&
          direct == null &&
          downloadChapter == null &&
          workers > 2 &&
          !task.otherSourcesOnly;
      final ready = probing ? Completer<void>() : null;
      var probesDone = 0;
      Future<void> worker(int end) async {
        while ((cursor < end || delayed.isNotEmpty) &&
            (direct != null || task._sourcePause == null)) {
          final BookChapter chapter;
          final BookRetryBudget? budget;
          if (delayed.isNotEmpty &&
              (cursor >= end || delayed.last.due <= clock.elapsed)) {
            final next = delayed.removeLast();
            chapter = next.chapter;
            budget = next.budget;
            final wait = next.due - clock.elapsed;
            if (wait > Duration.zero) {
              await BookDownloadSlots.waitOutsideSlot(token, wait);
              if (task._sourcePause != null) return;
            }
          } else {
            chapter = chapters[cursor++];
            budget = queueText ? BookRetryBudget(plan.retryCount) : null;
          }
          token.check();
          try {
            if (direct != null) {
              await direct.saveBatch([chapter], token);
            } else {
              await _downloadOne(task, chapter, plan, fallback, search, budget);
            }
            saved(chapter);
            if (ready != null && !ready.isCompleted) ready.complete();
          } on BookStorageFull catch (error) {
            task.error = '${error.message}，请清理空间后继续下载';
            task.pause();
            rethrow;
          } on ChapterContentBlocked catch (error) {
            token.check();
            blocked(chapter, error);
          } on ContentBlocked {
            if (!token.isCancelled) task._stoppedByPolicy = true;
            token.cancel();
            rethrow;
          } on Exception catch (error) {
            token.check();
            final delay = budget?.nextDelay(error);
            if (delay != null && task._sourcePause == null) {
              delayed.add((
                chapter: chapter,
                budget: budget!,
                due: clock.elapsed + delay,
              ));
              delayed.sort((a, b) => b.due.compareTo(a.due));
              continue;
            }
            task.failures++;
            final reason = bookDownloadFailureReason(error, text: queueText);
            task.failedChapters[chapter.id] = reason;
            failedReasons[chapter.id] = reason;
            task._sourcePause ??= error is BookDownloadSourceUnavailable
                ? error
                : BookDownloadSourceUnavailable.fromThrottle(error);
            // Stop assigning network work, but do not cancel successful peer
            // responses between validation and commit. Manual pause and
            // policy changes still cancel the entire task immediately.
          }
          task.finished++;
          if (task.finished == 1 && task.total > 1 && !token.isCancelled) {
            task.changed();
          } else {
            task._progressChanged();
          }
          if (ready != null && !ready.isCompleted) return;
          await task._yieldIfBusy();
        }
      }

      if (direct != null) {
        for (final batch in direct.batches(chapters)) {
          token.check();
          try {
            await direct.saveBatch(batch, token);
            batch.forEach(saved);
            task.finished += batch.length;
            cursor += batch.length;
            task._progressChanged();
            await task._yieldIfBusy();
          } on BookStorageFull catch (error) {
            task.error = '${error.message}，请清理空间后继续下载';
            task.pause();
            rethrow;
          } on Exception catch (error) {
            token.check();
            if (error is ContentBlocked && error is! ChapterContentBlocked) {
              task._stoppedByPolicy = true;
              token.cancel();
              rethrow;
            }
            // Isolate a filtered or malformed chapter without refetching.
            await worker(cursor + batch.length);
          }
        }
        return;
      }
      // Text requests ramp up per actual source, including fallback routes.
      // Preserve the existing probe behaviour for comics and audio.
      Future<void> run(int slot) async {
        if (ready != null) {
          if (slot < 2) {
            try {
              await worker(2);
            } finally {
              if (++probesDone == 2 && !ready.isCompleted) ready.complete();
            }
          }
          await ready.future;
        }
        await worker(chapters.length);
      }

      await Future.wait(List.generate(workers, run));
    }

    try {
      final preferDirect =
          initial &&
          plan.fullBook &&
          !task.otherSourcesOnly &&
          plan.preferDirect &&
          downloadChapter == null &&
          repository.hasDirectText(book);
      final remaining = preferDirect
          ? await _downloadDirect(task, plan, chapters, process)
          : chapters;
      if (task._sourcePause == null && remaining.isNotEmpty) {
        token.check();
        if (preferDirect) {
          task.preparation = '正在逐章补齐剩余 ${remaining.length} 章';
          task.changed();
        }
        final batchSize = task.otherSourcesOnly || downloadChapter != null
            ? 0
            : repository.legadoBatchSize(book);
        if (batchSize == 0 || remaining.length < 2) {
          await process(remaining, null);
        } else {
          // Release the shared slot before re-entering the chapter worker
          // pool. A partial script must not refetch successful chapters.
          var start = 0;
          while (start < remaining.length && task._sourcePause == null) {
            token.check();
            final end = math.min(start + batchSize, remaining.length);
            final group = remaining.sublist(start, end);
            final completed = <String>{};
            var usable = false;
            try {
              await retryBookChapter(
                token,
                0,
                () => _textSlots.run(token, () async {
                  usable = await repository.downloadLegadoBatch(
                    book,
                    group,
                    token,
                    task._sourceHealth,
                    (item, reason) {
                      if (reason == null) {
                        saved(item);
                      } else {
                        blocked(item, reason);
                      }
                      completed.add(item.id);
                      task.finished++;
                      task._progressChanged();
                    },
                  );
                }),
              );
            } on BookDownloadSourceUnavailable catch (error) {
              task._sourcePause = error;
              break;
            }
            token.check();
            if (!usable) {
              await process(remaining.sublist(start), null);
              break;
            }
            final missing = group
                .where((item) => !completed.contains(item.id))
                .toList();
            if (missing.isNotEmpty) await process(missing, null);
            start = end;
            await task._yieldIfBusy();
          }
        }
        if (preferDirect && !token.isCancelled) task.preparation = null;
      }
    } finally {
      await lazyScan?.close();
    }
  }
}
