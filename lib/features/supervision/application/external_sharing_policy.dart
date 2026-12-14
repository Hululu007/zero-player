import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../core/network/header_policy.dart';
import '../../../core/network/network_target_policy.dart';
import '../domain/supervision_rules.dart';
import 'supervision_controller.dart';

enum ExternalSharingPurpose {
  translation,
  rewrite,
  memoryReview,
  terminology,
  summary,
  questionAnswering,
  speech,
}

enum ExternalSharingDecision {
  allowed,
  policyUnavailable,
  contentBlocked,
  privateBookLocked,
  privateBookLocalOnly,
  consentRequired,
  supervisionApprovalRequired,
}

/// The persisted identity contains no request paths, parameters or secrets.
final class ExternalSharingTarget {
  factory ExternalSharingTarget({
    required Uri endpoint,
    required String serviceId,
    required ExternalSharingPurpose purpose,
  }) {
    NetworkTargetPolicy.validateUri(endpoint);
    if (endpoint.scheme != 'https' ||
        endpoint.hasFragment ||
        endpoint.host.length > 253 ||
        !_serviceIdPattern.hasMatch(serviceId)) {
      throw const FormatException('外发需要有效的 HTTPS 服务和用途');
    }
    return ExternalSharingTarget._(
      HeaderPolicy.origin(endpoint),
      serviceId,
      purpose,
    );
  }

  const ExternalSharingTarget._(this.origin, this.serviceId, this.purpose);

  static final _serviceIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,96}$');
  final String origin;
  final String serviceId;
  final ExternalSharingPurpose purpose;

  static ExternalSharingTarget _decode(Object? value) {
    if (value is! Map ||
        value.length != 3 ||
        value['origin'] is! String ||
        value['serviceId'] is! String ||
        value['purpose'] is! String) {
      throw const FormatException('外发授权条目无效');
    }
    final purpose = ExternalSharingPurpose.values
        .where((item) => item.name == value['purpose'])
        .firstOrNull;
    if (purpose == null) throw const FormatException('外发用途无效');
    final origin = value['origin'] as String;
    final target = ExternalSharingTarget(
      endpoint: Uri.parse(origin),
      serviceId: value['serviceId'] as String,
      purpose: purpose,
    );
    if (target.origin != origin) {
      throw const FormatException('外发授权必须使用规范化来源');
    }
    return target;
  }

  Map<String, String> _encode() => {
    'origin': origin,
    'serviceId': serviceId,
    'purpose': purpose.name,
  };

  @override
  bool operator ==(Object other) =>
      other is ExternalSharingTarget &&
      origin == other.origin &&
      serviceId == other.serviceId &&
      purpose == other.purpose;

  @override
  int get hashCode => Object.hash(origin, serviceId, purpose);
}

/// Installation-local grants for cloud processing of readable, public books.
/// The caller checks current content, version and vault access at each use.
final class ExternalSharingPolicy extends ChangeNotifier {
  ExternalSharingPolicy(this.supervision) {
    supervision.addListener(_supervisionChanged);
  }

  static const storageKey = 'external-sharing-permissions:v1';
  static const _limit = 128;
  final SupervisionController supervision;
  Future<void>? _loading, _closing;
  late Future<void> _queue = Future.value();
  Set<ExternalSharingTarget> _consents = {};
  Set<ExternalSharingTarget> _approvals = {};
  bool _loaded = false, _corrupted = false, _closed = false;
  int _revision = 0;

  bool get _available =>
      _loaded && !_corrupted && !_closed && supervision.availableForContent;

  /// Capture when dispatching and compare before receiving, saving or reusing
  /// results. Regranting permission does not revive an old request.
  (int, int) get revision => (_revision, supervision.authorizationRevision);

  ExternalSharingDecision evaluate(
    ExternalSharingTarget target, {
    required bool readable,
    required bool privateBook,
    required bool vaultUnlocked,
  }) {
    if (!_available) return ExternalSharingDecision.policyUnavailable;
    if (privateBook && !vaultUnlocked) {
      return ExternalSharingDecision.privateBookLocked;
    }
    if (!readable) return ExternalSharingDecision.contentBlocked;
    if (privateBook) return ExternalSharingDecision.privateBookLocalOnly;
    if (supervision.enabled && !_approvals.contains(target)) {
      return ExternalSharingDecision.supervisionApprovalRequired;
    }
    if (!_consents.contains(target)) {
      return ExternalSharingDecision.consentRequired;
    }
    return ExternalSharingDecision.allowed;
  }

  List<ExternalSharingTarget> get consents {
    _requireAvailable();
    return List.unmodifiable(_consents);
  }

  List<ExternalSharingTarget> supervisedApprovals() {
    _requireSupervisionManagement();
    return List.unmodifiable(_approvals);
  }

  Future<void> load() {
    if (_closed) return Future.error(const FormatException('应用正在退出'));
    if (_loading case final loading?) return loading;
    if (supervision.db.hasActiveTransaction) {
      return Future.error(const FormatException('请在事务外加载外发授权'));
    }
    return _loading = _load();
  }

  Future<void> _load() async {
    await supervision.load();
    final rows = await supervision.db.rows(
      'SELECT CASE WHEN length(value) <= 131072 THEN value END AS value '
      'FROM app_meta WHERE key=?',
      [storageKey],
    );
    if (rows.isNotEmpty) {
      try {
        final encoded = rows.single['value'];
        final value = encoded is String ? jsonDecode(encoded) : null;
        if (value is! Map || value.length != 3 || value['version'] != 1) {
          throw const FormatException('外发授权版本无效');
        }
        _consents = _decodeList(value['consents']);
        _approvals = _decodeList(value['approvals']);
      } on FormatException {
        _corrupted = true;
      }
    }
    _loaded = true;
    _supervisionChanged();
  }

  static Set<ExternalSharingTarget> _decodeList(Object? value) {
    if (value is! List || value.length > _limit) {
      throw const FormatException('外发授权列表无效');
    }
    final targets = value.map(ExternalSharingTarget._decode).toSet();
    if (targets.length != value.length) {
      throw const FormatException('外发授权条目重复');
    }
    return targets;
  }

  Future<void> setConsent(
    ExternalSharingTarget target,
    bool allowed, {
    Future<void> Function()? validateCurrent,
    void Function()? checkCurrent,
  }) => _enqueue(
    target,
    allowed: allowed,
    supervisionApproval: false,
    validateCurrent: validateCurrent,
    checkCurrent: checkCurrent,
  );

  Future<void> setSupervisedApproval(
    ExternalSharingTarget target,
    bool allowed, {
    Future<void> Function()? validateCurrent,
    void Function()? checkCurrent,
  }) => _enqueue(
    target,
    allowed: allowed,
    supervisionApproval: true,
    validateCurrent: validateCurrent,
    checkCurrent: checkCurrent,
  );

  Future<void> _enqueue(
    ExternalSharingTarget target, {
    required bool allowed,
    required bool supervisionApproval,
    required Future<void> Function()? validateCurrent,
    required void Function()? checkCurrent,
  }) {
    if (_closed || supervision.db.hasActiveTransaction) {
      return Future.error(const FormatException('外发授权修改暂不可用'));
    }
    final task = _queue.then((_) async {
      await load();
      await _change(
        target,
        allowed,
        supervisionApproval,
        validateCurrent,
        checkCurrent,
      );
    });
    _queue = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<void> _change(
    ExternalSharingTarget target,
    bool allowed,
    bool supervisionApproval,
    Future<void> Function()? validateCurrent,
    void Function()? checkCurrent,
  ) async {
    final db = supervision.db;
    final guardRevision = supervision.authorizationRevision;
    void authorize() {
      checkCurrent?.call();
      _requireAvailable();
      if (guardRevision != supervision.authorizationRevision) {
        throw const FormatException('监管配置已变更，请重新确认外发授权');
      }
      if (supervisionApproval) {
        _requireSupervisionManagement();
      } else if (allowed &&
          supervision.enabled &&
          !_approvals.contains(target)) {
        throw const FormatException('该服务和用途尚未获监管批准');
      }
    }

    authorize();
    final next = {...(supervisionApproval ? _approvals : _consents)};
    final changed = allowed ? next.add(target) : next.remove(target);
    if (!changed) return;
    if (next.length > _limit) {
      throw const FormatException('外发授权数量已达上限');
    }
    final consents = supervisionApproval ? _consents : next;
    final approvals = supervisionApproval ? next : _approvals;
    await db.atomic(() async {
      await validateCurrent?.call();
      authorize();
      db.beforeCommit(authorize);
      await db.write('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
        storageKey,
        jsonEncode({
          'version': 1,
          'consents': consents.map((target) => target._encode()).toList(),
          'approvals': approvals.map((target) => target._encode()).toList(),
        }),
      ]);
      db.afterCommit(() {
        _consents = consents;
        _approvals = approvals;
        _revision++;
        _supervisionChanged();
      });
    }, tables: const {'app_meta'});
  }

  void _requireAvailable() {
    if (!_available) throw const FormatException('外发授权暂不可用');
  }

  void _requireSupervisionManagement() {
    _requireAvailable();
    if (!supervision.configured) {
      throw const FormatException('请先设置监管密码');
    }
    supervision.require(SensitiveOperation.supervision);
  }

  void _supervisionChanged() {
    if (!_closed) notifyListeners();
  }

  Future<void> close() {
    if (_closing case final closing?) return closing;
    _closed = true;
    _revision++;
    supervision.removeListener(_supervisionChanged);
    final closing = _closing = _close();
    notifyListeners();
    return closing;
  }

  Future<void> _close() async {
    await _queue;
    await _loading?.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    dispose();
  }
}
