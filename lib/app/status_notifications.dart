import 'dart:async';

import 'package:flutter/services.dart';

import '../features/books/data/book_download_coordinator.dart';
import '../features/music/application/music_controller.dart';
import 'app_services.dart';

final class StatusNotifications {
  StatusNotifications(this.services) {
    _channel.setMethodCallHandler(_handle);
    services.activityServices.addListener(_bindAvailableServices);
    services.contentPolicy.addListener(refresh);
    _bindAvailableServices();
  }

  final AppServices services;
  static const _channel = MethodChannel('zero_player/status_notifications');
  Timer? _timer;
  bool _closed = false;
  BookDownloadCoordinator? _bookDownloads;
  MusicController? _musicPlayer;
  ({int count, int total, int finished})? _downloadState;
  ({bool active, bool playing, bool loading})? _musicState;

  void _bindAvailableServices() {
    if (services.bookDownloadsIfCreated case final downloads?
        when _bookDownloads == null) {
      _bookDownloads = downloads;
      downloads.addListener(refresh);
      services.books.sourceRiskChanges.addListener(refresh);
      services.books.store.vault.addListener(refresh);
    }
    if (services.musicPlayerIfCreated case final player?
        when _musicPlayer == null) {
      _musicPlayer = player;
      player.addListener(refresh);
    }
    refresh();
  }

  Future<void> _handle(MethodCall call) async {
    if (_closed) return;
    switch (call.method) {
      case 'refresh':
        invalidate();
      case 'toggleMusic':
        if (services.musicPlayerIfCreated case final player?
            when services.moduleEnabled('/music') && player.active) {
          await player.toggle();
        }
    }
  }

  void invalidate() {
    _downloadState = null;
    _musicState = null;
    refresh();
  }

  void refresh() {
    if (_closed) return;
    _timer ??= Timer(const Duration(milliseconds: 350), () {
      _timer = null;
      unawaited(_update());
    });
  }

  Future<void> _update() async {
    try {
      var count = 0, total = 0, finished = 0;
      if (_bookDownloads case final downloads?) {
        final books = services.books;
        final vault = books.store.vault;
        await vault.ensureLoaded();
        if (_closed) return;
        for (final task in downloads.activeTasks) {
          if (vault.isPrivate(task.book.id) || !books.bookAllowed(task.book)) {
            continue;
          }
          count++;
          total += task.total;
          finished += task.finished;
        }
      }
      final downloads = (count: count, total: total, finished: finished);
      final player = services.moduleEnabled('/music') ? _musicPlayer : null;
      final music = (
        active: player?.active ?? false,
        playing: player?.playing ?? false,
        loading: player?.loading ?? false,
      );
      final updates = <Future<void>>[];
      if (downloads != _downloadState) {
        _downloadState = downloads;
        updates.add(
          _channel.invokeMethod('downloads', {
            'count': count,
            'total': total,
            'finished': finished,
          }),
        );
      }
      if (music != _musicState) {
        _musicState = music;
        updates.add(
          _channel.invokeMethod('music', {
            'active': music.active,
            'playing': music.playing,
            'loading': music.loading,
          }),
        );
      }
      await Future.wait(updates);
    } catch (_) {
      // A restarted activity or unavailable platform channel can retry on resume.
      _downloadState = null;
      _musicState = null;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _channel.setMethodCallHandler(null);
    services.activityServices.removeListener(_bindAvailableServices);
    _bookDownloads?.removeListener(refresh);
    _musicPlayer?.removeListener(refresh);
    services.contentPolicy.removeListener(refresh);
    if (_bookDownloads != null) {
      services.books.sourceRiskChanges.removeListener(refresh);
      services.books.store.vault.removeListener(refresh);
    }
    unawaited(_clear());
  }

  Future<void> _clear() async {
    try {
      await Future.wait([
        _channel.invokeMethod<void>('downloads', {'count': 0}),
        _channel.invokeMethod<void>('music', {'active': false}),
      ]);
    } on Exception {
      // Android also clears the notifications when the activity is destroyed.
    }
  }
}
