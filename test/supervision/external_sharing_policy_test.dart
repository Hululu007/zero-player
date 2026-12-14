import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import 'package:zero_player/features/supervision/application/supervision_controller.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/supervision_fixture.dart';

void main() {
  late SupervisionFixture fixture;
  late ExternalSharingPolicy policy;

  setUp(() {
    fixture = SupervisionFixture();
    policy = ExternalSharingPolicy(fixture.guard);
  });

  tearDown(() async {
    await policy.close();
    await fixture.close();
  });

  ExternalSharingDecision evaluate(
    ExternalSharingTarget target, {
    bool readable = true,
    bool privateBook = false,
    bool vaultUnlocked = false,
  }) => policy.evaluate(
    target,
    readable: readable,
    privateBook: privateBook,
    vaultUnlocked: vaultUnlocked,
  );

  test(
    'ordinary consent is bound to exact HTTPS origin, service and use',
    () async {
      final target = _target('https://translate.example/path?key=secret');
      expect(evaluate(target), ExternalSharingDecision.policyUnavailable);
      await policy.load();
      expect(evaluate(target), ExternalSharingDecision.consentRequired);
      await policy.setConsent(target, true);
      expect(
        evaluate(_target('https://TRANSLATE.example:443/another-path')),
        ExternalSharingDecision.allowed,
      );
      for (final different in [
        _target('https://translate.example:8443'),
        _target('https://other.translate.example'),
        _target('https://translate.example', service: 'translation-v2'),
        _target(
          'https://translate.example',
          purpose: ExternalSharingPurpose.speech,
        ),
      ]) {
        expect(evaluate(different), ExternalSharingDecision.consentRequired);
      }
      for (final invalid in [
        'http://translate.example',
        'https://user:password@translate.example',
        'https://translate.example/#tag',
      ]) {
        expect(() => _target(invalid), throwsFormatException);
      }
      expect(
        evaluate(target, readable: false),
        ExternalSharingDecision.contentBlocked,
      );
      expect(
        evaluate(target, privateBook: true),
        ExternalSharingDecision.privateBookLocked,
      );
      expect(
        evaluate(target, privateBook: true, vaultUnlocked: true),
        ExternalSharingDecision.privateBookLocalOnly,
      );
    },
  );

  test('supervision needs a separate password-scoped approval', () async {
    final target = _target('https://translate.example');
    final other = _target('https://translate.example', service: 'other');
    await policy.setConsent(target, true);
    final recovery = await fixture.configure();
    expect(
      evaluate(target),
      ExternalSharingDecision.supervisionApprovalRequired,
    );
    await expectLater(
      policy.setSupervisedApproval(target, true),
      throwsFormatException,
    );
    await expectLater(
      fixture.authorized(
        SensitiveOperation.settings,
        () => policy.setSupervisedApproval(target, true),
      ),
      throwsFormatException,
    );
    await expectLater(
      fixture.guard.execute(
        SensitiveOperation.supervision,
        () => policy.setSupervisedApproval(target, true),
        password: recovery,
        useRecovery: true,
      ),
      throwsFormatException,
    );
    await fixture.authorized(SensitiveOperation.supervision, () async {
      await policy.setSupervisedApproval(target, true);
      await policy.setSupervisedApproval(other, true);
      expect(policy.supervisedApprovals(), unorderedEquals([target, other]));
    });
    expect(() => policy.supervisedApprovals(), throwsFormatException);
    expect(evaluate(target), ExternalSharingDecision.allowed);
    expect(evaluate(other), ExternalSharingDecision.consentRequired);
    final initialRevision = policy.revision;
    await fixture.authorized(
      SensitiveOperation.supervision,
      () => policy.setSupervisedApproval(target, false),
    );
    expect(
      evaluate(target),
      ExternalSharingDecision.supervisionApprovalRequired,
    );
    expect(policy.revision, isNot(initialRevision));
    expect(policy.consents, [target]);
  });

  test(
    'grant changes publish after successful writes and survive reopening',
    () async {
      final target = _target('https://translate.example/path?key=secret');
      final other = _target('https://other.example');
      await Future.wait([
        policy.setConsent(target, true),
        policy.setConsent(other, true),
      ]);
      final revision = policy.revision;
      await fixture.db.customStatement(
        'CREATE TRIGGER reject_share_permission BEFORE INSERT ON app_meta '
        "WHEN NEW.key='external-sharing-permissions:v1' "
        "BEGIN SELECT RAISE(ABORT,'fixture rejects permission write'); END",
      );
      await expectLater(policy.setConsent(target, false), throwsA(anything));
      expect(evaluate(target), ExternalSharingDecision.allowed);
      expect(policy.revision, revision);
      await fixture.db.customStatement('DROP TRIGGER reject_share_permission');
      await policy.setConsent(other, false);
      final persisted = await fixture.db.rows(
        'SELECT value FROM app_meta WHERE key=?',
        [ExternalSharingPolicy.storageKey],
      );
      expect(persisted.single['value'], isNot(contains('secret')));
      expect(persisted.single['value'], isNot(contains('/path')));
      await policy.close();
      policy = ExternalSharingPolicy(fixture.guard);
      await policy.load();
      expect(evaluate(target), ExternalSharingDecision.allowed);
      expect(evaluate(other), ExternalSharingDecision.consentRequired);

      final backup = BackupService(fixture.db);
      final exported = await backup.export();
      expect(exported, isNot(contains(ExternalSharingPolicy.storageKey)));
      final payload = jsonDecode(exported) as Map;
      (payload['tables']['app_meta'] as List).add({
        'key': ExternalSharingPolicy.storageKey,
        'value': persisted.single['value'],
      });
      await expectLater(
        backup.preview(jsonEncode(payload)),
        throwsFormatException,
      );
    },
  );

  test('corrupt grants and corrupt supervision fail closed', () async {
    final target = _target('https://translate.example');
    await fixture.db.write('INSERT INTO app_meta VALUES(?,?)', [
      ExternalSharingPolicy.storageKey,
      '{"version":1,"consents":[],"approvals":"invalid"}',
    ]);
    await policy.load();
    expect(evaluate(target), ExternalSharingDecision.policyUnavailable);
    await expectLater(policy.setConsent(target, true), throwsFormatException);

    final damaged = SupervisionFixture();
    final damagedPolicy = ExternalSharingPolicy(damaged.guard);
    try {
      await damaged.db.write('INSERT INTO app_meta VALUES(?,?)', [
        SupervisionController.storageKey,
        '{}',
      ]);
      await damagedPolicy.load();
      expect(damaged.guard.corrupted, isTrue);
      expect(
        damagedPolicy.evaluate(
          target,
          readable: true,
          privateBook: false,
          vaultUnlocked: false,
        ),
        ExternalSharingDecision.policyUnavailable,
      );
      await expectLater(
        damagedPolicy.setConsent(target, true),
        throwsFormatException,
      );
    } finally {
      await damagedPolicy.close();
      await damaged.close();
    }
  });
}

ExternalSharingTarget _target(
  String endpoint, {
  String service = 'translate',
  ExternalSharingPurpose purpose = ExternalSharingPurpose.translation,
}) => ExternalSharingTarget(
  endpoint: Uri.parse(endpoint),
  serviceId: service,
  purpose: purpose,
);
