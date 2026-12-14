part of 'playback_controller.dart';

extension _PlaybackRecovery on PlaybackController {
  int get _recoveryLimit => isLive ? (line.episodes.length - 1).clamp(1, 3) : 2;

  void _scheduleRecovery() {
    if (_closed ||
        _recoveryCancelled ||
        blocked ||
        _userPaused ||
        _suspended ||
        request == null ||
        _recoveryAttempts >= _recoveryLimit ||
        request!.offline != null ||
        recovering) {
      return;
    }
    final generation = _generation;
    _recoveryAttempts++;
    notice = '正在尝试恢复（$_recoveryAttempts / $_recoveryLimit），可停止';
    _recoveryTimer = Timer(
      Duration(seconds: _recoveryAttempts),
      () => unawaited(_recover(generation)),
    );
  }

  bool _recoveryIsCurrent(int generation) =>
      !_closed &&
      generation == _generation &&
      !_recoveryCancelled &&
      !_suspended &&
      !_userPaused;

  Future<void> _recover(int generation) async {
    if (!_recoveryIsCurrent(generation) || request == null) return;
    final current = request!;
    final saved = reopenPosition;
    final rate = engine.snapshot.rate;
    diagnostics.add(
      '自动恢复 $_recoveryAttempts / $_recoveryLimit，保留进度 ${saved.inMilliseconds} ms',
    );
    final previousLine = line.name;
    final previousEpisode = episode.label;
    final previousKey = line.historyKey(episode);
    try {
      if (isLive) {
        final alternate = (current.episode + 1) % line.episodes.length;
        if (!_recoveryIsCurrent(generation)) return;
        await open(
          PlaybackRequest(
            current.item,
            line: current.line,
            episode: alternate,
            live: true,
            headers: current.headers,
            headersByUri: current.headersByUri,
            quality: current.quality,
          ),
          automatic: true,
        );
      } else {
        final source = await services.sources.find(current.item.sourceId);
        if (source == null || !source.enabled || source.suppressed) {
          cancelRecovery();
          if (!_closed) _recoveryChanged();
          return;
        }
        final updated = await services.detail(
          current.item.sourceId,
          current.item.id,
        );
        if (!_recoveryIsCurrent(generation)) return;
        var lineIndex = updated.lines.indexWhere((l) => l.name == previousLine);
        if (_recoveryAttempts == 2 && updated.lines.length > 1) {
          await switchAlternativeLine(refreshed: updated);
          return;
        }
        if (lineIndex < 0) throw StateError('播放线路已变化');
        final match = updated.lines[lineIndex].matchEpisode(
          previousEpisode,
          previousKey,
        );
        if (match == null) throw StateError('剧集无法唯一匹配');
        if (!_recoveryIsCurrent(generation)) return;
        await open(
          PlaybackRequest(
            updated,
            line: lineIndex,
            episode: match,
            position: saved,
            headers: current.headers,
            headersByUri: current.headersByUri,
            quality: current.quality,
          ),
          automatic: true,
        );
      }
      if (!_closed && _generation == generation + 1) await engine.setRate(rate);
    } catch (_) {
      if (!_closed && generation == _generation) {
        error = '自动恢复失败，请选择其他线路或来源';
        _scheduleRecovery();
        _recoveryChanged();
      }
    }
  }
}
