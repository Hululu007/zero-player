import 'package:flutter/material.dart';

import '../data/publication_prelogin.dart';
import '../domain/publication.dart';

Future<void> showPublicationPrelogin(
  BuildContext context,
  PublicationPrelogin accounts, {
  Widget Function(Widget)? wrap,
}) => showDialog<void>(
  context: context,
  builder: (_) {
    final dialog = _PreloginAccounts(accounts, wrap);
    return wrap?.call(dialog) ?? dialog;
  },
);

final class _PreloginAccounts extends StatefulWidget {
  const _PreloginAccounts(this.accounts, this.wrap);
  final PublicationPrelogin accounts;
  final Widget Function(Widget)? wrap;

  @override
  State<_PreloginAccounts> createState() => _PreloginAccountsState();
}

final class _PreloginAccountsState extends State<_PreloginAccounts> {
  late Future<List<PreloginProfile>> _profiles = widget.accounts.profiles();
  String? _error;
  bool _busy = false;

  Future<void> _edit([PreloginProfile? profile]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) {
        final editor = _PreloginEditor(widget.accounts, profile);
        return widget.wrap?.call(editor) ?? editor;
      },
    );
    if (saved == true && mounted) {
      setState(() => _profiles = widget.accounts.profiles());
    }
  }

  Future<void> _remove(PreloginProfile profile) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.accounts.remove(profile);
      if (mounted) setState(() => _profiles = widget.accounts.profiles());
    } on Exception catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('预登录配置'),
    scrollable: true,
    content: SizedBox(
      width: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('账号和密码由本机系统加密保存。遇到登录要求时，应用会尝试登录并重试原操作。扫码、短信和验证码需手动完成。'),
          if (_error != null) Text(_error!),
          FutureBuilder<List<PreloginProfile>>(
            future: _profiles,
            builder: (context, snapshot) {
              if (snapshot.hasError) return Text(_message(snapshot.error!));
              if (!snapshot.hasData) return const LinearProgressIndicator();
              final profiles = snapshot.data!;
              if (profiles.isEmpty) return const Text('尚未配置站点');
              return Column(
                children: [
                  for (final profile in profiles)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        profile.site == PreloginSite.website
                            ? profile.page.host
                            : profile.site.label,
                      ),
                      subtitle: Text(
                        profile.page.origin,
                        textDirection: TextDirection.ltr,
                      ),
                      onTap: _busy ? null : () => _edit(profile),
                      trailing: IconButton(
                        tooltip: '移除预登录配置',
                        onPressed: _busy ? null : () => _remove(profile),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _edit(),
        child: const Text('添加配置'),
      ),
    ],
  );
}

final class _PreloginEditor extends StatefulWidget {
  const _PreloginEditor(this.accounts, this.profile);
  final PublicationPrelogin accounts;
  final PreloginProfile? profile;

  @override
  State<_PreloginEditor> createState() => _PreloginEditorState();
}

final class _PreloginEditorState extends State<_PreloginEditor> {
  late PreloginSite _site = widget.profile?.site ?? PreloginSite.pan123;
  late final _page = TextEditingController(
    text: widget.profile?.page.toString(),
  );
  late final _user = TextEditingController(text: widget.profile?.username);
  final _password = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _page.dispose();
    _user.dispose();
    _password.clear();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.accounts.save(_site, _page.text, _user.text, _password.text);
      if (mounted) Navigator.pop(context, true);
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = _message(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.profile == null ? '添加预登录配置' : '修改预登录配置'),
    scrollable: true,
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<PreloginSite>(
            initialValue: _site,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '网盘或网站'),
            items: [
              for (final site in PreloginSite.values)
                DropdownMenuItem(value: site, child: Text(site.label)),
            ],
            onChanged: _saving || widget.profile != null
                ? null
                : (site) => setState(() => _site = site!),
          ),
          if (_site == PreloginSite.website)
            TextField(
              controller: _page,
              enabled: !_saving && widget.profile == null,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'HTTPS 登录页网址',
                hintText: 'https://example.com/login',
                helperText: '支持同域名的账号密码表单',
              ),
            )
          else
            Text(
              Uri.parse(_site.endpoint!).origin,
              textDirection: TextDirection.ltr,
            ),
          TextField(
            controller: _user,
            enabled: !_saving,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: '账号'),
          ),
          TextField(
            controller: _password,
            enabled: !_saving,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: '密码'),
          ),
          if (_error != null) Text(_error!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _saving ? null : _save, child: const Text('保存')),
    ],
  );
}

String _message(Object error) => switch (error) {
  PublicationFailure(problem: PublicationProblem.storage) => '无法读取或保存系统加密的配置',
  PublicationFailure(:final problem) => problem.label,
  FormatException(:final message) => message,
  _ => '无法访问预登录配置',
};
