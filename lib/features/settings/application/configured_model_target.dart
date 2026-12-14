import '../../supervision/application/external_sharing_policy.dart';
import '../data/model_scene_bindings.dart';
import '../data/model_service_store.dart';

ExternalSharingTarget configuredModelTarget(
  ModelService service,
  ModelScene scene,
) {
  if (!scene.supports(service.protocol)) {
    throw const FormatException('请选择适用于该用途的模型配置');
  }
  return ExternalSharingTarget(
    endpoint: service.endpoint,
    serviceId: service.id,
    purpose: switch (scene) {
      ModelScene.translation ||
      ModelScene.onlineTranslation => ExternalSharingPurpose.translation,
      ModelScene.question => ExternalSharingPurpose.questionAnswering,
      ModelScene.terminology => ExternalSharingPurpose.terminology,
      ModelScene.summary => ExternalSharingPurpose.summary,
      ModelScene.rewrite => ExternalSharingPurpose.rewrite,
      ModelScene.memoryReview => ExternalSharingPurpose.memoryReview,
      ModelScene.speech => ExternalSharingPurpose.speech,
    },
  );
}
