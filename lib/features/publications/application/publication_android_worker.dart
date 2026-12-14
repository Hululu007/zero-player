import '../../settings/domain/task_pool.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/persistence/app_database.dart';
import '../../settings/application/settings_controller.dart';
import '../../supervision/application/content_policy.dart';
import '../../supervision/application/supervision_controller.dart';
import '../../supervision/domain/adult_source_evidence.dart';
import '../data/publication_http.dart';
import '../data/publication_prelogin.dart';
import '../data/publication_share.dart';
import '../data/publication_space.dart';
import '../data/publication_store.dart';
import '../data/publication_transfer.dart';
import '../data/website_prelogin.dart';
import '../domain/publication.dart';
import 'publication_acquisitions.dart';
import 'publication_discovery.dart';

bool publicationAcquisitionAllowed(ContentPolicy policy, String text) =>
    !policy.supervision.enabled &&
    !policy.supervision.corrupted &&
    policy.textAllowed(text);

PublicationHttp publicationHttp(
  MediaHttpClient transport,
  ContentPolicy policy, {
  bool allowLoopback = false,
  void Function()? authorizeModule,
}) => PublicationHttp(
  transport,
  allowLoopback: allowLoopback,
  authorize: (uri) {
    authorizeModule?.call();
    if (!publicationAcquisitionAllowed(policy, uri.host) ||
        (policy.filterAdult && knownAdultHost(uri.host))) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
  },
);

Future<void> runPublicationAndroidWorker({bool allowLoopback = false}) async {
  WidgetsFlutterBinding.ensureInitialized();
  const bridge = MethodChannel('zero_player/publications_engine');
  final root = await bridge.invokeMethod<String>('root');
  if (root == null) return;
  final worker = _AndroidWorker(root, bridge, allowLoopback);
  await worker.initialize();
  bridge.setMethodCallHandler(worker.handle);
  await bridge.invokeMethod<void>('ready');
}

final class _AndroidWorker {
  _AndroidWorker(this.root, this.bridge, this.allowLoopback);
  final String root;
  final MethodChannel bridge;
  final bool allowLoopback;
  late final db = AppDatabase(File(p.join(root, 'zero-player.sqlite')));
  late final store = PublicationStore(db);
  late final supervision = SupervisionController(db);
  late final settings = SettingsController(db);
  late final policy = ContentPolicy(settings, supervision);
  late final transport = MediaHttpClient(
    maxConnectionsPerHost: 3,
    allowPrivateNetworks: allowLoopback,
  );
  late final http = publicationHttp(
    transport,
    policy,
    allowLoopback: allowLoopback,
    authorizeModule: _authorizeModule,
  );
  late final discovery = PublicationDiscovery(
    store,
    http,
    (value) => publicationAcquisitionAllowed(policy, value),
    prelogin: prelogin,
    limitProvider: (pool) => settings.value.limit(pool),
  );
  void _authorize(String value) {
    _authorizeModule();
    if (!publicationAcquisitionAllowed(policy, value)) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
  }

  late final prelogin = PublicationPrelogin(
    store,
    http,
    _authorize,
    reloadPolicy: _checkPolicy,
    onChanged: _clearPreloginSessions,
  );
  late final websitePrelogin = WebsitePrelogin(prelogin);
  late final resolver = PublicationShareResolver(
    http,
    catalogueFor: discovery.catalogueFor,
    prelogin: prelogin,
  );
  late final space = PublicationSpace(
    store,
    Directory(p.join(root, 'publications')),
  );
  late final transfer = PublicationTransfer(
    http,
    space,
    rangeConcurrency: () => settings.value.limit(TaskPool.publicationRanges),
  );
  late final runner = PublicationAcquisitions(
    store,
    discovery,
    resolver,
    transfer,
    _authorize,
    reloadPolicy: _checkPolicy,
    checkDownload: _checkMetered,
    activity: () => unawaited(_notify()),
    background: true,
    websitePrelogin: websitePrelogin,
  );
  late String _policyFence;
  bool _closed = false;
  bool _moduleAllowed = false;
  int _pauseEpoch = 0;
  int _acceptingStarts = 0;
  Future<void>? _modulePauseWork;
  final _started = <String>{};

  bool get _busy =>
      _acceptingStarts != 0 || _modulePauseWork != null || runner.busy;

  Future<void> initialize() async {
    final before = await _fence();
    await supervision.load();
    await settings.load();
    final current = await _fence();
    _policyFence = current.protection;
    _moduleAllowed = current.moduleEnabled;
    if (_policyFence != before.protection) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
    await runner.recover(oldHostOnly: false);
  }

  Future<({String protection, bool moduleEnabled})> _fence() async {
    final rule = (await db.rows('SELECT value FROM app_meta WHERE key=?', [
      SupervisionController.storageKey,
    ])).firstOrNull?['value'];
    final preferences = {
      for (final row in await db.rows(
        "SELECT key,value FROM settings WHERE key IN ('filterAdult','publicationsEnabled')",
      ))
        row['key']: row['value'],
    };
    // The hash is process-local and never emitted over a channel or to logs.
    return (
      protection: publicationId('$rule\n${preferences['filterAdult']}'),
      moduleEnabled:
          (preferences['publicationsEnabled'] as String?)?.trim() != 'false',
    );
  }

  Future<void> _checkPolicy() async {
    _authorizeModule();
    final epoch = _pauseEpoch;
    final current = await _fence();
    if (epoch != _pauseEpoch) throw const RequestCancelled();
    if (!current.moduleEnabled) {
      // The caller can be inside the active runner. Cancel immediately, then
      // let this call unwind before waiting for its own checkpoint.
      unawaited(_pauseModule().catchError((Object _, StackTrace _) {}));
      throw const RequestCancelled();
    }
    _authorizeModule();
    if (current.protection != _policyFence) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
  }

  void _authorizeModule() {
    if (_closed || !_moduleAllowed) throw const RequestCancelled();
  }

  Future<void> _pauseModule() {
    _pauseEpoch++;
    _moduleAllowed = false;
    if (_modulePauseWork case final active?) return active;
    prelogin.revoke();
    _clearPreloginSessions();
    final work = runner.pauseModule().whenComplete(
      () => _modulePauseWork = null,
    );
    _modulePauseWork = work;
    return work;
  }

  Future<void> _start(Map<Object?, Object?> args) async {
    final id = args['id'] as String;
    final generation = args['generation'] as int?;
    final epoch = _pauseEpoch;
    _started.add(id);
    _acceptingStarts++;
    try {
      await _modulePauseWork;
      if (_closed) return;
      await settings.load();
      final current = await _fence();
      final matchingGeneration =
          generation == null ||
          (await store.task(id))?.generation == generation;
      if (_closed) return;
      if (!current.moduleEnabled && epoch == _pauseEpoch) {
        await _pauseModule();
      }
      if (!current.moduleEnabled || epoch != _pauseEpoch) {
        if (!_closed && matchingGeneration) {
          await runner.pause(id, generation: generation);
        }
        return;
      }
      if (!matchingGeneration) return;
      _moduleAllowed = true;
      await runner.start(
        id,
        generation: generation,
        code: args['code'] as String?,
        codeFor: args['codeFor'] as String?,
        baiduAccessToken: args['baiduAccessToken'] as String?,
      );
    } finally {
      _acceptingStarts--;
      await _notify();
    }
  }

  Future<void> _checkMetered() async {
    final allowed =
        (await db.rows(
          "SELECT value FROM settings WHERE key='allowMetered'",
        )).firstOrNull?['value'] ==
        'true';
    if (!allowed && await bridge.invokeMethod<bool>('isMetered') != false) {
      throw const PublicationFailure(PublicationProblem.metered);
    }
  }

  Future<Object?> handle(MethodCall call) async {
    if (_closed) return null;
    switch (call.method) {
      case 'idle':
        return !_busy;
      case 'start':
        await _start(call.arguments as Map<Object?, Object?>);
      case 'pause':
        final args = call.arguments as Map;
        final id = args['id'] as String;
        _started.add(id);
        await runner.pause(id, generation: args['generation'] as int?);
        await _notify();
      case 'pauseModule':
        await _pauseModule();
        await _notify();
      case 'recheck':
        try {
          await _checkPolicy();
        } on RequestCancelled {
          await _modulePauseWork;
        } on PublicationFailure {
          prelogin.revoke();
          _clearPreloginSessions();
          runner.cancelRunning(reason: PublicationProblem.blocked);
        }
      case 'timeout':
        await _stop(reason: PublicationProblem.systemWait);
      case 'stop':
        await _stop();
      default:
        throw MissingPluginException();
    }
    return null;
  }

  Future<void> _stop({PublicationProblem? reason}) async {
    _closed = true;
    prelogin.revoke();
    _clearPreloginSessions();
    if (reason != null) runner.cancelRunning(reason: reason);
    await runner.close();
    await _modulePauseWork;
    discovery.close();
    transport.close();
    policy.dispose();
    await settings.close();
    await supervision.close();
    await db.close();
  }

  void _clearPreloginSessions() {
    discovery.clearZlibrarySessions();
    websitePrelogin.revoke();
    resolver.clearPreloginSessions();
  }

  Future<void> _notify() async {
    if (_closed) return;
    final tasks = await store.tasks();
    if (_closed) return;
    await bridge.invokeMethod<void>('progress', {
      'busy': _busy,
      'tasks': [
        for (final task in tasks)
          if (_started.contains(task.id))
            {
              'id': task.id,
              'generation': task.generation,
              'received': task.received,
              'total': task.total,
              'state': task.state.name,
              'status': task.problem?.label ?? task.state.label,
            },
      ],
    });
  }
}
