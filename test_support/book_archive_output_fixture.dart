import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/book_work_archive_file.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/books/domain/book_work_stage_checkpoint.dart';

Future<int> bookArchiveVersion(File file) async {
  final stream = await file.open();
  try {
    return (await stream.read(9)).last;
  } finally {
    await stream.close();
  }
}

Future<void> writeProjectedNetworkWorkArchive(
  File source,
  File target,
  CancellationToken token,
  BookWorkArchive Function(BookWorkArchive) project,
) => BookWorkArchiveReader.open(source, token, (reader) async {
  expect(reader.original, isNull);
  await BookWorkArchiveWriter.write(target, token.check, (writer) async {
    for (final digest in reader.references) {
      expect(await writer.store(await reader.text(digest)), digest);
    }
    return project(reader.work);
  });
});

BookWorkArchive withoutStageFactInputs(BookWorkArchive work) => work.copyWith(
  stageCheckpoints: {
    for (final entry in work.stageCheckpoints.entries)
      entry.key: BookWorkStageCheckpoint(
        entry.value.review,
        entry.value.members,
        inputs: switch (entry.value.inputs) {
          (:final stage, :final chapters, facts: _)
              when stage != null || chapters.isNotEmpty =>
            (stage: stage, chapters: chapters, facts: const []),
          _ => null,
        },
      ),
  },
);

Future<void> withBookArchiveOutput(
  File file,
  Future<void> Function(ProtectedBookExport) save,
) async {
  const channel = MethodChannel('test/work_archive_output');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'chooseProtectedBookExport':
        return true;
      case 'writeProtectedBookExport':
        await File((call.arguments as Map)['path'] as String).copy(file.path);
        return null;
      case 'finishProtectedBookExport':
        final committed = (call.arguments as Map)['commit'] == true;
        if (!committed && await file.exists()) await file.delete();
        return committed;
    }
    fail('Unexpected archive output call: ${call.method}');
  });
  try {
    await save(
      ProtectedBookExport(
        android: true,
        channel: channel,
        temporaryDirectory: () async => file.parent,
      ),
    );
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
  }
}
