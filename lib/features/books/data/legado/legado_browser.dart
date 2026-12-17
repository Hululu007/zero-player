import 'dart:async';

import '../../../../core/network/cancellation_token.dart';
import '../../domain/book.dart';

typedef LegadoPagePrompt =
    Future<bool> Function(
      BookSource source,
      Uri target,
      bool refetch,
      CancellationToken token,
    );

final _foreground = Object();

/// Give one foreground operation a single prompt. A concurrent task, a
/// different source or a callback surviving the operation cannot reuse it.
Future<T> withLegadoBrowser<T>(
  String sourceId,
  LegadoPagePrompt prompt,
  Future<T> Function() action,
) async {
  var available = true;
  Future<bool> once(
    BookSource source,
    Uri uri,
    bool refetch,
    CancellationToken token,
  ) async {
    token.check();
    if (!available || source.id != sourceId) return false;
    available = false;
    return prompt(source, uri, refetch, token);
  }

  try {
    return await runZoned(action, zoneValues: {_foreground: once});
  } finally {
    available = false;
  }
}

LegadoPagePrompt? get foregroundLegadoPrompt =>
    Zone.current[_foreground] as LegadoPagePrompt?;
