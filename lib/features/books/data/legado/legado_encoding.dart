import 'dart:convert';

import 'package:enough_convert/big5.dart';

import '../../../../core/network/document_client.dart';
import '../../../../core/network/document_encoding.dart';

const legadoCharsets = <String, Encoding>{
  'big5': big5,
  'big-5': big5,
  'cp950': big5,
};

extension LegadoDocumentText on Document {
  String get legadoText => decodeDocumentText(
    bytes,
    contentType: contentType,
    extraCharsets: legadoCharsets,
  );
}
