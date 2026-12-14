import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../data/publication_zlibrary_catalogue.dart';
import '../domain/publication.dart';

Future<bool> showPublicationZlibraryLogin(
  BuildContext context,
  ZlibraryCatalogue catalogue, {
  required VoidCallback onVerification,
}) async {
  if (catalogue.signedIn) {
    final signOut = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Z-Library 已登录'),
        content: Text(catalogue.origin.host),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (signOut == true) catalogue.signOut();
    return false;
  }
  return await showDialog<bool>(
        context: context,
        builder: (_) => _LoginDialog(catalogue, onVerification),
      ) ??
      false;
}

class _LoginDialog extends StatefulWidget {
  const _LoginDialog(this.catalogue, this.onVerification);

  final ZlibraryCatalogue catalogue;
  final VoidCallback onVerification;

  @override
  State<_LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends State<_LoginDialog> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _lifetime = CancellationToken();
  bool _busy = false;
  String? _error;
  bool _needsVerification = false;

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _needsVerification = false;
    });
    try {
      await widget.catalogue.signIn(_email.text, _password.text, _lifetime);
      if (mounted) Navigator.pop(context, true);
    } on Exception catch (error) {
      if (!mounted) return;
      _password.clear();
      setState(() {
        _busy = false;
        _needsVerification =
            error is PublicationFailure &&
            error.problem == PublicationProblem.challenge;
        _error = switch (error) {
          PublicationFailure(problem: PublicationProblem.login) =>
            '站点未接受本次登录，请核对账号信息及站点登录要求。',
          PublicationFailure(:final problem) => problem.label,
          FormatException(:final message) => message,
          RequestCancelled() => '登录已取消，请重新打开窗口。',
          _ => PublicationProblem.network.label,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('登录 Z-Library'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.catalogue.origin.origin,
            textDirection: TextDirection.ltr,
          ),
          const Text('登录会话仅在应用本次运行期间有效。'),
          TextField(
            controller: _email,
            enabled: !_busy,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            maxLength: 320,
            decoration: const InputDecoration(labelText: '邮箱', counterText: ''),
          ),
          TextField(
            controller: _password,
            enabled: !_busy,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            maxLength: 512,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: '密码', counterText: ''),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error case final error?) Text(error),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      if (_needsVerification)
        TextButton(
          onPressed: widget.onVerification,
          child: const Text('打开网页验证'),
        ),
      FilledButton(onPressed: _busy ? null : _submit, child: const Text('登录')),
    ],
  );

  @override
  void dispose() {
    _lifetime.cancel();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }
}
