import 'dart:typed_data';

import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

const fixtureModelSecret = 'synthetic-model-key-for-local-tests';

ModelServiceStore fixtureModelStore(
  AppDatabase db, {
  void Function()? authorize,
}) => ModelServiceStore(
  db,
  authorize: authorize ?? () {},
  transform: (bytes, {required seal}) async {
    if (!seal) throw StateError('Model setup must not decrypt credentials');
    return Uint8List.fromList(bytes);
  },
);

Future<ModelService> saveFixtureModel(
  ModelServiceStore store, {
  required String label,
  required Uri endpoint,
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
  String model = 'fixture-model',
  String? region,
}) async {
  await store.save(
    label: label,
    protocol: protocol,
    endpoint: endpoint,
    model: model,
    region: region,
    secret: fixtureModelSecret,
  );
  return (await store.list()).singleWhere((item) => item.label == label);
}
