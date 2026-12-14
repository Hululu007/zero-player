import 'package:flutter/material.dart';

final class BookOnlineTranslationFields extends StatelessWidget {
  const BookOnlineTranslationFields({
    super.key,
    required this.source,
    required this.target,
    required this.enabled,
    required this.onChanged,
    this.readOnly = false,
  });

  final TextEditingController source, target;
  final bool enabled, readOnly;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TextField(
        controller: source,
        enabled: enabled,
        readOnly: readOnly,
        maxLength: 32,
        decoration: const InputDecoration(
          labelText: '源语言代码',
          hintText: '留空自动识别，例如 en',
        ),
        onChanged: onChanged,
      ),
      TextField(
        controller: target,
        enabled: enabled,
        readOnly: readOnly,
        maxLength: 32,
        decoration: const InputDecoration(
          labelText: '目标语言代码',
          hintText: '例如 zh-Hans 或 en',
        ),
        onChanged: onChanged,
      ),
    ],
  );
}
