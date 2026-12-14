import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../data/cloud_drive_accounts.dart';
import '../data/publication_http.dart';
import '../domain/publication.dart';

final class Pan123LoginDialog extends StatefulWidget {
  const Pan123LoginDialog(
    this.accounts,
    this.http,
    this.authorize, {
    super.key,
  });
  final CloudDriveAccounts accounts;
  final PublicationHttp http;
  final VoidCallback authorize;

  @override
  State<Pan123LoginDialog> createState() => _Pan123LoginState();
}

class _Pan123LoginState extends State<Pan123LoginDialog> {
  final _request = CancellationToken();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _request.cancel();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.accounts.signIn123(
        widget.http,
        _username.text,
        _password.text,
        _request,
        () {
          if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
            throw const RequestCancelled();
          }
          widget.authorize();
        },
      );
      if (mounted) Navigator.pop(context, true);
    } on Exception catch (error) {
      if (!mounted) return;
      _password.clear();
      setState(() {
        _busy = false;
        _error = switch (error) {
          FormatException() => '请检查账号和密码格式',
          PublicationFailure(problem: PublicationProblem.challenge) =>
            '123 云盘要求额外验证，请在官方页面完成验证后重试。',
          PublicationFailure(problem: PublicationProblem.login) =>
            '登录未成功，请检查账号和密码。',
          PublicationFailure(:final problem) => problem.label,
          _ => '登录未完成，请稍后重试。',
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('登录 123 云盘'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('账号和密码仅提交给 user.123pan.cn。本次运行中保留登录状态，不保存密码。'),
        TextField(
          controller: _username,
          enabled: !_busy,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(labelText: '手机号或邮箱'),
        ),
        TextField(
          controller: _password,
          enabled: !_busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(labelText: '密码'),
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: Text(_busy ? '登录中…' : '登录'),
      ),
    ],
  );
}
