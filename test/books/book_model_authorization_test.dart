import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_model_authorization.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/model_service_fixture.dart';
import '../../test_support/supervision_fixture.dart';

void main() {
  test(
    'a verified model plan requires both grants under supervision',
    _checkBothGrants,
  );
  test(
    'changing the chosen configuration or forging a target prevents consent',
    _checkStaleTarget,
  );
  test(
    'loss of the reader scope during validation rolls consent back',
    _checkRevokedScope,
  );
  test(
    'private books cannot reuse the same configured service and grants',
    _checkPrivate,
  );
}

Future<void> _checkBothGrants() async {
  final fixture = await _Fixture.create();
  final authorization = fixture.authorization;
  final ordinary = await authorization.inspect(ModelScene.translation);
  expect(ordinary.permission, ExternalSharingDecision.consentRequired);
  expect(ordinary.target?.origin, 'https://models.example:8443');
  expect(ordinary.binding?.service?.endpoint.path, '/compat/v1');
  await fixture.supervision.configure();
  await expectLater(
    authorization.confirm(ordinary, supervised: false),
    throwsFormatException,
  );

  final blocked = await authorization.inspect(ModelScene.translation);
  expect(
    blocked.permission,
    ExternalSharingDecision.supervisionApprovalRequired,
  );
  await expectLater(
    authorization.confirm(blocked, supervised: true),
    throwsFormatException,
  );
  await fixture.supervision.authorized(
    SensitiveOperation.supervision,
    () => authorization.confirm(blocked, supervised: true),
  );
  expect(fixture.policy.consents, isEmpty);
  final reader = await authorization.inspect(ModelScene.translation);
  expect(reader.permission, ExternalSharingDecision.consentRequired);
  await authorization.confirm(reader, supervised: false);
  expect(
    (await authorization.inspect(ModelScene.translation)).permission,
    ExternalSharingDecision.allowed,
  );
  expect(fixture.policy.consents, [reader.target]);
  final terminology = await authorization.inspect(ModelScene.terminology);
  expect(terminology.target?.purpose, ExternalSharingPurpose.terminology);
  expect(
    terminology.permission,
    ExternalSharingDecision.supervisionApprovalRequired,
  );

  await fixture.supervision.authorized(
    SensitiveOperation.supervision,
    () => fixture.policy.setSupervisedApproval(reader.target!, false),
  );
  expect(
    (await authorization.inspect(ModelScene.translation)).permission,
    ExternalSharingDecision.supervisionApprovalRequired,
  );
}

Future<void> _checkStaleTarget() async {
  final fixture = await _Fixture.create();
  final authorization = fixture.authorization;
  final actual = await authorization.inspect(ModelScene.translation);
  final forged = (
    scene: actual.scene,
    binding: actual.binding,
    target: ExternalSharingTarget(
      endpoint: Uri.https('unselected.example', '/v1'),
      serviceId: fixture.profile.id,
      purpose: ExternalSharingPurpose.translation,
    ),
    permission: actual.permission,
    revision: actual.revision,
  );
  await expectLater(
    authorization.confirm(forged, supervised: false),
    throwsFormatException,
  );
  await fixture.services.save(
    label: fixture.profile.label,
    protocol: fixture.profile.protocol,
    endpoint: fixture.profile.endpoint,
    model: 'replacement-model',
    secret: '',
    previous: fixture.profile,
  );
  await expectLater(
    authorization.confirm(actual, supervised: false),
    throwsFormatException,
  );
  final next = await authorization.inspect(ModelScene.translation);
  expect(next.binding?.status, ModelBindingStatus.changed);
  expect(next.target, isNull);
  expect(fixture.policy.consents, isEmpty);
}

Future<void> _checkRevokedScope() async {
  final fixture = await _Fixture.create();
  final current = await fixture.authorization.inspect(ModelScene.translation);
  final entered = Completer<void>();
  final release = Completer<void>();
  fixture.sourceCheck = () async {
    entered.complete();
    await release.future;
  };
  final result = expectLater(
    fixture.authorization.confirm(current, supervised: false),
    throwsA(isA<RequestCancelled>()),
  );
  await entered.future.timeout(const Duration(seconds: 5));
  fixture.scope.cancel();
  release.complete();
  await result;
  expect(fixture.policy.consents, isEmpty);
  expect(
    await fixture.supervision.db.rows(
      'SELECT value FROM app_meta WHERE key=?',
      [ExternalSharingPolicy.storageKey],
    ),
    isEmpty,
  );
}

Future<void> _checkPrivate() async {
  final fixture = await _Fixture.create();
  final ordinary = await fixture.authorization.inspect(ModelScene.translation);
  await fixture.authorization.confirm(ordinary, supervised: false);
  await fixture.store.saveBook(fixture.book, favorite: true);
  await fixture.store.vault.create('private-model-fixture');
  await fixture.store.moveToVault(fixture.book);
  final local = await fixture.authorization.inspect(ModelScene.translation);
  expect(local.permission, ExternalSharingDecision.privateBookLocalOnly);
  expect(local.target, isNull);
  await expectLater(
    fixture.authorization.confirm(ordinary, supervised: false),
    throwsFormatException,
  );
  fixture.store.vault.lock();
  final locked = await fixture.authorization.inspect(ModelScene.translation);
  expect(locked.permission, ExternalSharingDecision.privateBookLocked);
  expect(locked.target, isNull);
}

final class _Fixture {
  _Fixture();

  final supervision = SupervisionFixture();
  final scope = CancellationToken();
  final book = Book(
    'fixture',
    BookKind.text,
    '外发选区样书',
    '',
    Uri.https('books.example', '/one'),
  );
  late final store = BookStore(supervision.db);
  late final policy = ExternalSharingPolicy(supervision.guard);
  late final services = fixtureModelStore(supervision.db);
  late final bindings = ModelSceneBindings(services);
  late final ModelService profile;
  final selection = VersionChapter(
    baseId: 'fixture-base',
    chapterId: 'fixture-chapter',
    revision: 'original',
    displayPolicyVersion: 'default',
    paragraphs: const [VersionParagraph('one', '阅读😊')],
  ).anchor('one', 0, 4);
  Future<void> Function()? sourceCheck;
  late final authorization = BookModelAuthorization(
    defaults: bindings,
    policy: policy,
    store: store,
    book: book,
    selection: selection,
    checkScope: scope.check,
    validateSource: () async {
      await sourceCheck?.call();
      return selection;
    },
  );

  static Future<_Fixture> create() async {
    final data = _Fixture();
    addTearDown(data._close);
    data.profile = await saveFixtureModel(
      data.services,
      label: '配置夹具',
      endpoint: Uri.parse('https://models.example:8443/compat/v1'),
    );
    for (final scene in [ModelScene.translation, ModelScene.terminology]) {
      await data.bindings.assign(
        scene: scene,
        previous: await data.bindings.load(data.scope.check),
        mode: ModelBindingMode.service,
        service: data.profile,
        check: data.scope.check,
      );
    }
    return data;
  }

  Future<void> _close() async {
    await policy.close();
    store.vault.dispose();
    await supervision.close();
  }
}
