import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

import 'phase_two_work_edition_test.dart'
    show
        verifyAiGeneratedOutline,
        verifyAiLongWriting,
        verifyAiWorkbench,
        verifyAiWorkbenchLiveQuestion,
        verifyAiBranchQuestionSearch,
        verifyAiCrossChapterQuestion,
        verifyAiQuestionSearch,
        verifyAiWritingPlanner,
        verifyLongBranchNavigationPerformance;

const _androidQuestionSearch = bool.fromEnvironment(
  'PHASE_TWO_ANDROID_QUESTION_SEARCH',
);
const _branchQuestionSearch = bool.fromEnvironment(
  'PHASE_TWO_BRANCH_QUESTION_SEARCH',
);
const _longWriting = bool.fromEnvironment('PHASE_TWO_LONG_WRITING_PLAN');
const _coreAcceptance = bool.fromEnvironment('PHASE_TWO_AI_CORE_ACCEPTANCE');
const _branchNavigationPerformance = bool.fromEnvironment(
  'PHASE_TWO_BRANCH_NAVIGATION_PERFORMANCE',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isWindows) {
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  const live = bool.fromEnvironment('RUN_REAL_AI_WORKBENCH');
  const liveQuestion = bool.fromEnvironment('RUN_REAL_AI_QUESTION');
  if (_branchNavigationPerformance) {
    testWidgets(
      'the 10000-chapter reader measures jumps on the same branch version',
      Platform.isAndroid
          ? _verifyAndroidWorkbench
          : verifyLongBranchNavigationPerformance,
      skip: live || liveQuestion || !(Platform.isWindows || Platform.isAndroid),
      timeout: const Timeout(Duration(minutes: 7)),
    );
    return;
  }
  if (_longWriting) {
    testWidgets(
      'the last chapters of a 10000-chapter branch resume and advance without rewriting adopted chapters',
      Platform.isAndroid ? _verifyAndroidWorkbench : verifyAiLongWriting,
      skip: live || liveQuestion || !(Platform.isAndroid || Platform.isWindows),
      timeout: const Timeout(Duration(minutes: 7)),
    );
    return;
  }
  if (_branchQuestionSearch) {
    testWidgets(
      'the reader searches the pinned history of a 10000-chapter branch',
      Platform.isAndroid
          ? _verifyAndroidWorkbench
          : verifyAiBranchQuestionSearch,
      skip: live || liveQuestion || !(Platform.isAndroid || Platform.isWindows),
      timeout: const Timeout(Duration(minutes: 8)),
    );
    return;
  }
  if (Platform.isAndroid) {
    testWidgets(
      _androidQuestionSearch
          ? 'Android searches a 10000-chapter book and verifies selected question material'
          : 'the Android AI workbench rewrites, resumes, and adopts an edited outline',
      _verifyAndroidWorkbench,
      skip: live || liveQuestion,
      timeout: const Timeout(
        Duration(
          minutes: _coreAcceptance ? 12 : (_androidQuestionSearch ? 8 : 6),
        ),
      ),
    );
    return;
  }
  testWidgets(
    'the AI workbench rewrites successive chapters in one branch',
    (tester) => verifyAiWorkbench(tester, live: live),
    skip: liveQuestion || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'the AI workbench resumes a writing plan and advances its selected range',
    verifyAiWritingPlanner,
    skip: live || liveQuestion || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'the AI workbench previews an outline and writes from its reviewed edit',
    verifyAiGeneratedOutline,
    skip: live || liveQuestion || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'the reader answers across selected saved chapters and visits the cited occurrence',
    verifyAiCrossChapterQuestion,
    skip: live || liveQuestion || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'the reader searches a declared read range and all 10000 offline chapters',
    verifyAiQuestionSearch,
    skip: live || liveQuestion || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 5)),
  );
  testWidgets(
    'the AI workbench answers a synthetic chapter question using the authorized model',
    verifyAiWorkbenchLiveQuestion,
    skip: !liveQuestion || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

Future<void> _verifyAndroidWorkbench(WidgetTester tester) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  final platform = MethodChannel(
    'zero_player/platform',
    const StandardMethodCodec(),
    messenger.delegate,
  );
  final useInput = !tester.testTextInput.isRegistered;
  if (useInput) tester.testTextInput.register();
  // Only the fake model's network-cost signal is simulated. Other Android
  // methods still reach the activity, including the reader's insets changes.
  messenger.setMockMethodCallHandler(platform, (call) async {
    if (call.method == 'isMetered') return false;
    return platform.invokeMethod<Object?>(call.method, call.arguments);
  });
  try {
    for (var attempt = 0; attempt < 100; attempt++) {
      if (tester.binding.lifecycleState == AppLifecycleState.resumed) break;
      await tester.pump(const Duration(milliseconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
    if (_branchNavigationPerformance) {
      await verifyLongBranchNavigationPerformance(tester);
    } else if (_longWriting) {
      await verifyAiLongWriting(tester);
    } else if (_branchQuestionSearch) {
      await verifyAiBranchQuestionSearch(tester);
    } else if (_androidQuestionSearch) {
      await verifyAiQuestionSearch(tester);
    } else {
      // Separate integration cases reset the binding state without an Android
      // event. Keep the foreground signal across the workbench flows.
      await verifyAiWorkbench(tester, live: false);
      await verifyAiWritingPlanner(tester);
      await verifyAiGeneratedOutline(tester);
      if (_coreAcceptance) {
        await verifyAiLongWriting(tester);
        await verifyAiBranchQuestionSearch(tester);
      }
    }
  } finally {
    messenger.setMockMethodCallHandler(platform, null);
    if (useInput) tester.testTextInput.unregister();
  }
}
