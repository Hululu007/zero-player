import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';
import 'package:zero_player/features/supervision/presentation/external_sharing_permissions_page.dart';

import '../../test_support/model_service_fixture.dart';
import '../../test_support/supervision_fixture.dart';

void main() {
  late SupervisionFixture fixture;
  late ExternalSharingPolicy policy;
  final consent = ExternalSharingTarget(
    endpoint: Uri.parse('https://reader.example'),
    serviceId: 'reader-service',
    purpose: ExternalSharingPurpose.translation,
  );

  setUp(() {
    fixture = SupervisionFixture();
    policy = ExternalSharingPolicy(fixture.guard);
  });
  void policyTest(String description, Future<void> Function(WidgetTester) run) {
    testWidgets(description, (tester) async {
      try {
        await run(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        Object? closeError;
        policy
            .close()
            .then((_) => fixture.close())
            .then<void>(
              (_) => closed = true,
              onError: (Object error) {
                closeError = error;
                closed = true;
              },
            );
        await _pumpUntil(tester, () => closed);
        expect(closed, isTrue, reason: 'Policy fixture did not close');
        expect(closeError, isNull);
      }
    });
  }

  policyTest(
    'reader revokes consent without seeing the supervisor list',
    (tester) => _revokeConsent(tester, fixture, policy, consent),
  );
  policyTest(
    'only verified operator can approve an exact HTTPS origin',
    (tester) => _approveOrigin(tester, fixture, policy, consent),
  );
  policyTest(
    'supervisor chooses a configured model and its compatible use without granting reader consent',
    (tester) => _approveConfiguredModel(tester, fixture, policy),
  );
}

Future<void> _open(
  WidgetTester tester,
  ExternalSharingPolicy policy, {
  ModelServiceStore? modelServices,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showExternalSharingPermissions(
              context,
              policy,
              modelServices: modelServices,
            ),
            child: const Text('打开权限'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开权限'));
  await _waitVisible(tester, find.text('读者同意'));
}

Future<void> _approveConfiguredModel(
  WidgetTester tester,
  SupervisionFixture fixture,
  ExternalSharingPolicy policy,
) async {
  final store = fixtureModelStore(fixture.db);
  final voice = (await tester.runAsync(() async {
    final saved = await saveFixtureModel(
      store,
      label: '监管语音夹具',
      endpoint: Uri.https('tts.example', '/audio'),
      protocol: ModelServiceProtocol.azureSpeech,
    );
    await fixture.configure();
    return saved;
  }))!;
  await _open(tester, policy, modelServices: store);
  await tester.tap(find.text('监管批准'));
  await _enterGuardPassword(tester);
  final add = find.widgetWithText(ListTile, '批准已配置的模型');
  await _waitVisible(tester, add);
  await tester.tap(add);
  await tester.pumpAndSettle();
  await tester.tap(find.byType(DropdownButtonFormField<ModelService>));
  await tester.pumpAndSettle();
  await tester.tap(find.text(voice.label).last);
  await tester.pumpAndSettle();
  expect(find.text(voice.endpoint.toString()), findsOneWidget);
  await tester.tap(find.byType(DropdownButtonFormField<ModelScene>));
  await tester.pumpAndSettle();
  expect(find.text('AI 翻译'), findsNothing);
  await tester.tap(find.text('AI 朗读').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('确认批准'));
  await _enterGuardPassword(tester);
  await _waitVisible(tester, find.widgetWithText(ListTile, voice.label));
  final target = ExternalSharingTarget(
    endpoint: voice.endpoint,
    serviceId: voice.id,
    purpose: ExternalSharingPurpose.speech,
  );
  expect(find.text('${target.origin}\n语音朗读'), findsOneWidget);
  expect(
    policy.evaluate(
      target,
      readable: true,
      privateBook: false,
      vaultUnlocked: false,
    ),
    ExternalSharingDecision.consentRequired,
  );
  expect(policy.consents, isEmpty);
  expect(tester.takeException(), isNull);
}

Future<void> _enterGuardPassword(WidgetTester tester) async {
  await _waitVisible(tester, find.text('验证监管密码'));
  await tester.enterText(find.byType(TextField), 'safe-test-password');
  await tester.tap(find.text('验证并继续'));
}

Future<void> _revokeConsent(
  WidgetTester tester,
  SupervisionFixture fixture,
  ExternalSharingPolicy policy,
  ExternalSharingTarget consent,
) async {
  await tester.runAsync(() async {
    await policy.setConsent(consent, true);
    await fixture.configure();
    final supervisorOnly = ExternalSharingTarget(
      endpoint: Uri.parse('https://admin.example'),
      serviceId: 'supervisor-service',
      purpose: ExternalSharingPurpose.summary,
    );
    await fixture.authorized(
      SensitiveOperation.supervision,
      () => policy.setSupervisedApproval(supervisorOnly, true),
    );
  });
  await _open(tester, policy);
  expect(find.text('reader-service'), findsOneWidget);
  expect(find.text('supervisor-service'), findsNothing);
  await tester.tap(find.byTooltip('撤销读者同意'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('撤销权限'));
  await _waitVisible(tester, find.text('尚无读者同意'));
  expect(find.text('尚无读者同意'), findsOneWidget);
  expect(policy.consents, isEmpty);
  expect(tester.takeException(), isNull);
}

Future<void> _approveOrigin(
  WidgetTester tester,
  SupervisionFixture fixture,
  ExternalSharingPolicy policy,
  ExternalSharingTarget consent,
) async {
  await tester.runAsync(() async {
    await policy.load();
    await fixture.configure();
  });
  await _open(tester, policy);
  await tester.tap(find.text('监管批准'));
  await _waitVisible(tester, find.text('验证监管密码'));
  expect(find.text('验证监管密码'), findsOneWidget);
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(find.text('添加监管批准'), findsNothing);
  await tester.tap(find.text('监管批准'));
  await _waitVisible(tester, find.text('验证监管密码'));
  await tester.enterText(find.byType(TextField), 'safe-test-password');
  await tester.tap(find.text('验证并继续'));
  await _waitVisible(tester, find.text('获准的服务和用途'));
  await tester.tap(find.text('添加监管批准'));
  await tester.pumpAndSettle();
  final origin = find.widgetWithText(TextField, 'HTTPS 来源');
  await tester.enterText(origin, 'https://reader.example/path?key=secret');
  await tester.enterText(
    find.widgetWithText(TextField, '服务 ID'),
    'reader-service',
  );
  await tester.tap(
    find.byType(DropdownButtonFormField<ExternalSharingPurpose>),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('翻译').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('确认批准'));
  await tester.pumpAndSettle();
  expect(find.textContaining('只包含主机和可选端口'), findsOneWidget);
  await tester.enterText(origin, consent.origin);
  await tester.tap(find.text('确认批准'));
  await _waitVisible(tester, find.text('验证监管密码'));
  expect(find.text('验证监管密码'), findsOneWidget);
  await tester.enterText(find.byType(TextField), 'safe-test-password');
  await tester.tap(find.text('验证并继续'));
  await _waitVisible(tester, find.text('reader-service'));
  expect(find.text('reader-service'), findsOneWidget);
  expect(
    policy.evaluate(
      consent,
      readable: true,
      privateBook: false,
      vaultUnlocked: false,
    ),
    ExternalSharingDecision.consentRequired,
  );
  fixture.guard.invalidatePermissions();
  await _waitVisible(tester, find.text('监管授权已失效，请返回后重新验证'));
  expect(find.text('监管授权已失效，请返回后重新验证'), findsOneWidget);
  expect(find.text('reader-service'), findsNothing);
  expect(tester.takeException(), isNull);
}

Future<void> _waitVisible(WidgetTester tester, Finder finder) async {
  final visible = finder.hitTestable();
  await _pumpUntil(tester, () => visible.evaluate().isNotEmpty);
  expect(visible, findsOneWidget);
  await tester.pumpAndSettle();
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var frame = 0; frame < 150 && !done(); frame++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}
