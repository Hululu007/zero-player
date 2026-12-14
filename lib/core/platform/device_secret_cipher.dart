import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// Protects small credentials with the current Windows user or an app-owned
/// Android Keystore channel. No database, backup or network access occurs here.
final class DeviceSecretCipher {
  const DeviceSecretCipher(this.channel, this.failure);
  final MethodChannel channel;
  final String failure;

  Future<Uint8List> transform(Uint8List bytes, {required bool seal}) async {
    if (Platform.isWindows) return _windows(bytes, seal, failure);
    if (Platform.isAndroid) {
      final result = await channel.invokeMethod<Uint8List>(
        seal ? 'seal' : 'unseal',
        bytes,
      );
      if (result == null) throw FormatException(failure);
      // The decoded channel reply may be backed by a read-only engine buffer.
      return Uint8List.fromList(result);
    }
    throw FormatException(failure);
  }
}

final class _DataBlob extends ffi.Struct {
  @ffi.Uint32()
  external int size;
  external ffi.Pointer<ffi.Uint8> bytes;
}

typedef _CryptNative =
    ffi.Int32 Function(
      ffi.Pointer<_DataBlob>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<_DataBlob>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Void>,
      ffi.Uint32,
      ffi.Pointer<_DataBlob>,
    );
typedef _CryptDart =
    int Function(
      ffi.Pointer<_DataBlob>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<_DataBlob>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Void>,
      int,
      ffi.Pointer<_DataBlob>,
    );
typedef _Free = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);

Uint8List _windows(Uint8List bytes, bool seal, String failure) {
  final windows = ffi.DynamicLibrary.open('Crypt32.dll');
  final localFree = ffi.DynamicLibrary.open(
    'Kernel32.dll',
  ).lookupFunction<_Free, _Free>('LocalFree');
  final crypt = windows.lookupFunction<_CryptNative, _CryptDart>(
    seal ? 'CryptProtectData' : 'CryptUnprotectData',
  );
  final input = calloc<_DataBlob>();
  final output = calloc<_DataBlob>();
  final buffer = calloc<ffi.Uint8>(bytes.length);
  final inputBytes = buffer.asTypedList(bytes.length)..setAll(0, bytes);
  try {
    input.ref
      ..size = bytes.length
      ..bytes = buffer;
    final result = crypt(
      input,
      ffi.nullptr,
      ffi.nullptr,
      ffi.nullptr,
      ffi.nullptr,
      1,
      output,
    );
    if (result == 0 || output.ref.bytes == ffi.nullptr) {
      throw FormatException(failure);
    }
    return Uint8List.fromList(output.ref.bytes.asTypedList(output.ref.size));
  } finally {
    inputBytes.fillRange(0, inputBytes.length, 0);
    if (output.ref.bytes != ffi.nullptr) {
      final raw = output.ref.bytes.asTypedList(output.ref.size);
      raw.fillRange(0, raw.length, 0);
      localFree(output.ref.bytes.cast());
    }
    calloc.free(buffer);
    calloc.free(output);
    calloc.free(input);
  }
}
