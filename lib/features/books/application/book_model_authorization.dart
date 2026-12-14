import '../../settings/application/configured_model_target.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_question_answer.dart';
import '../domain/book_text_version.dart';
import 'book_summary_synthesis.dart';

typedef BookModelPreflight = ({
  ModelScene scene,
  ModelBindingResolution? binding,
  ExternalSharingTarget? target,
  ExternalSharingDecision? permission,
  (int, int)? revision,
});

typedef BookSpeechText = ({String text, String displayVersion});

/// Checks a specific reader scope supplied by the verified selection entry.
/// No credential is opened during inspection or consent management.
final class BookModelAuthorization {
  BookModelAuthorization({
    required ModelSceneBindings defaults,
    required ExternalSharingPolicy policy,
    required BookStore store,
    required Book book,
    required VersionAnchor selection,
    required void Function() checkScope,
    required Future<VersionAnchor> Function() validateSource,
    Future<T> Function<T>(Future<T> Function())? runWithinScope,
  }) : this._(
         defaults,
         policy,
         store,
         book,
         checkScope,
         (text: selection.quote, displayVersion: selection.displayVersion),
         () async => _checkSelection(selection, await validateSource()),
         selection,
         runWithinScope,
         null,
         null,
       );

  BookModelAuthorization.question({
    required ModelSceneBindings defaults,
    required ExternalSharingPolicy policy,
    required BookStore store,
    required Book book,
    required BookQuestionScope scope,
    required void Function() checkScope,
    required Future<VersionAnchor> Function(BookQuestionSource) validateSource,
    Future<void> Function()? validateCorpus,
  }) : this._(
         defaults,
         policy,
         store,
         book,
         checkScope,
         (
           text: scope.primary.quote,
           displayVersion: scope.primary.displayVersion,
         ),
         () async {
           Future<void> validateAnchors() async {
             for (final source in scope.sources) {
               checkScope();
               _checkSelection(source.anchor, await validateSource(source));
             }
             checkScope();
           }

           if (validateCorpus == null) {
             await store.db.transaction(validateAnchors);
           } else {
             checkScope();
             await validateCorpus();
             await validateAnchors();
           }
         },
         scope.primary,
         null,
         scope,
         null,
       );

  BookModelAuthorization.summary({
    required ModelSceneBindings defaults,
    required ExternalSharingPolicy policy,
    required BookStore store,
    required Book book,
    required BookSummarySynthesis scope,
    required VersionAnchor primary,
    required void Function() checkScope,
    required Future<VersionAnchor> Function() validateSources,
  }) : this._(
         defaults,
         policy,
         store,
         book,
         checkScope,
         (text: primary.quote, displayVersion: primary.displayVersion),
         () async => _checkSelection(primary, await validateSources()),
         primary,
         null,
         null,
         scope,
       );

  /// A derived rendition carries its own display identity and verifier.
  /// This scope supports the speech purpose only.
  BookModelAuthorization.alignedSpeech({
    required ModelSceneBindings defaults,
    required ExternalSharingPolicy policy,
    required BookStore store,
    required Book book,
    required BookSpeechText speechText,
    required void Function() checkScope,
    required Future<void> Function() validateSource,
    Future<T> Function<T>(Future<T> Function())? runWithinScope,
  }) : this._(
         defaults,
         policy,
         store,
         book,
         checkScope,
         speechText,
         validateSource,
         null,
         runWithinScope,
         null,
         null,
       );

  BookModelAuthorization._(
    ModelSceneBindings defaults,
    this.policy,
    this.store,
    this.book,
    this.checkScope,
    this.speechText,
    this._verifyText,
    this._selection,
    this._runWithinScope,
    this.questionScope,
    this.summaryScope,
  ) : _bindings = defaults.forBook(store, book);

  final ModelSceneBindings _bindings;
  final ExternalSharingPolicy policy;
  final BookStore store;
  final Book book;
  final BookSpeechText speechText;
  final VersionAnchor? _selection;
  final BookQuestionScope? questionScope;
  final BookSummarySynthesis? summaryScope;
  VersionAnchor get selection =>
      _selection ?? (throw const FormatException('当前范围仅用于朗读'));
  final void Function() checkScope;
  final Future<void> Function() _verifyText;
  final Future<T> Function<T>(Future<T> Function())? _runWithinScope;

  BookModelAuthorization forCachedSpeech({
    required void Function() checkScope,
    required Future<void> Function() validateSource,
  }) => BookModelAuthorization.alignedSpeech(
    defaults: _bindings,
    policy: policy,
    store: store,
    book: book,
    speechText: speechText,
    checkScope: checkScope,
    validateSource: validateSource,
  );

  Future<T> _withScope<T>(Future<T> Function() action) =>
      _runWithinScope?.call<T>(action) ?? action();

  Future<BookModelPreflight> inspect(ModelScene scene) =>
      _withScope(() => _inspect(scene));

  Future<BookModelPreflight> _inspect(ModelScene scene) async {
    _requireScene(scene);
    checkScope();
    await store.vault.ensureLoaded();
    checkScope();
    if (_privateDecision case final blocked?) {
      return _privatePlan(scene, blocked);
    }
    await _verifyText();
    checkScope();
    if (_privateDecision case final blocked?) {
      return _privatePlan(scene, blocked);
    }
    final binding = await _bindings.resolve(scene, checkScope);
    if (_privateDecision case final blocked?) {
      return _privatePlan(scene, blocked);
    }
    final service = binding.service;
    if (binding.status != ModelBindingStatus.configured || service == null) {
      return (
        scene: scene,
        binding: binding,
        target: null,
        permission: null,
        revision: null,
      );
    }
    final target = configuredModelTarget(service, scene);
    await policy.load();
    checkScope();
    if (_privateDecision case final blocked?) {
      return _privatePlan(scene, blocked);
    }
    return (
      scene: scene,
      binding: binding,
      target: target,
      permission: _evaluate(target),
      revision: policy.revision,
    );
  }

  Future<void> confirm(BookModelPreflight plan, {required bool supervised}) =>
      _withScope(() => _confirm(plan, supervised));

  Future<void> _confirm(BookModelPreflight plan, bool supervised) async {
    final target = plan.target;
    final requiredDecision = supervised
        ? ExternalSharingDecision.supervisionApprovalRequired
        : ExternalSharingDecision.consentRequired;
    if (target == null) throw const FormatException('请按当前选区和用途重新检查授权');
    void checkCurrent() => _checkPlan(plan, requiredDecision);

    Future<void> validateCurrent() async {
      checkCurrent();
      await _verifyText();
      await _validateBinding(plan, checkCurrent);
    }

    checkCurrent();
    if (supervised) {
      await policy.setSupervisedApproval(
        target,
        true,
        validateCurrent: validateCurrent,
        checkCurrent: checkCurrent,
      );
    } else {
      await policy.setConsent(
        target,
        true,
        validateCurrent: validateCurrent,
        checkCurrent: checkCurrent,
      );
    }
  }

  void checkAllowed(BookModelPreflight plan) =>
      _checkPlan(plan, ExternalSharingDecision.allowed);

  Future<void> validateAllowed(BookModelPreflight plan) async {
    checkAllowed(plan);
    await _verifyText();
    await validateBinding(plan);
  }

  Future<void> validateBinding(BookModelPreflight plan) =>
      _validateBinding(plan, () => checkAllowed(plan));

  Future<void> validateSpeechChange(BookModelPreflight plan) =>
      _selection == null ? validateAllowed(plan) : validateBinding(plan);

  void _checkPlan(BookModelPreflight plan, ExternalSharingDecision expected) {
    _requireScene(plan.scene);
    final target = plan.target;
    if (target == null || plan.permission != expected) {
      throw const FormatException('请按当前选区和用途重新检查授权');
    }
    checkScope();
    if (_privateDecision != null ||
        policy.revision != plan.revision ||
        _evaluate(target) != expected) {
      throw const FormatException('阅读权限或外发授权已变化，请重新检查');
    }
  }

  void _requireScene(ModelScene scene) {
    if (_selection == null && scene != ModelScene.speech) {
      throw const FormatException('当前范围仅用于朗读');
    }
    if (questionScope != null && scene != ModelScene.question) {
      throw const FormatException('所选范围仅用于问答');
    }
    if (summaryScope != null && scene != ModelScene.summary) {
      throw const FormatException('所选摘要仅用于分卷综合');
    }
  }

  static void _checkSelection(VersionAnchor selection, VersionAnchor current) {
    if (current.baseId != selection.baseId ||
        current.chapterId != selection.chapterId ||
        current.displayVersion != selection.displayVersion ||
        current.paragraphId != selection.paragraphId ||
        current.paragraphDigest != selection.paragraphDigest ||
        current.start != selection.start ||
        current.end != selection.end ||
        current.quote != selection.quote) {
      throw const FormatException('所选原文已变化，请重新选择');
    }
  }

  Future<void> _validateBinding(
    BookModelPreflight plan,
    void Function() check,
  ) async {
    final current = await _bindings.resolve(plan.scene, check);
    final service = current.service;
    if (current != plan.binding ||
        service == null ||
        plan.target != configuredModelTarget(service, plan.scene)) {
      throw const FormatException('模型配置或用途已变化，请重新检查');
    }
    check();
  }

  ExternalSharingDecision? get _privateDecision =>
      !store.vault.isPrivate(book.id)
      ? null
      : store.vault.unlocked
      ? ExternalSharingDecision.privateBookLocalOnly
      : ExternalSharingDecision.privateBookLocked;

  ExternalSharingDecision _evaluate(ExternalSharingTarget target) =>
      policy.evaluate(
        target,
        readable: true,
        privateBook: store.vault.isPrivate(book.id),
        vaultUnlocked: store.vault.unlocked,
      );

  BookModelPreflight _privatePlan(
    ModelScene scene,
    ExternalSharingDecision decision,
  ) => (
    scene: scene,
    binding: null,
    target: null,
    permission: decision,
    revision: null,
  );
}
