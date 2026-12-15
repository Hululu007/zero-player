import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/cloud_drive_accounts.dart';
import '../data/publication_prelogin.dart';
import '../data/publication_share_provider.dart';
import '../domain/publication.dart';
import 'pan123_login_dialog.dart';
import 'baidu_token_guide.dart';
import 'publication_dialogs.dart';
import 'publication_prelogin_dialog.dart';

bool canRetryCloudLogin(Uri link, PublicationProblem? problem) =>
    switch (PublicationShareProvider.of(link)) {
      PublicationShareProvider.pan123 ||
      PublicationShareProvider.mobile139 ||
      PublicationShareProvider.tianyi => problem == PublicationProblem.login,
      PublicationShareProvider.quark || PublicationShareProvider.uc =>
        problem == PublicationProblem.login ||
            problem == PublicationProblem.guestLimit,
      _ => false,
    };

bool canRetryShareInspection(Uri link, PublicationProblem problem) =>
    const {
      PublicationShareProvider.quark,
      PublicationShareProvider.pan123,
    }.contains(PublicationShareProvider.of(link)) &&
    canRetryCloudLogin(link, problem);

Future<bool?> showCloudDriveAccounts(
  BuildContext context,
  CloudDriveAccounts accounts,
  VoidCallback authorize,
  PublicationPrelogin prelogin, {
  required Widget Function(Widget) wrap,
  PublicationShareProvider? target,
}) => showDialog<bool>(
  context: context,
  builder: (_) => wrap(
    _CloudDriveAccountsDialog(
      accounts: accounts,
      target: target,
      authorize: authorize,
      prelogin: prelogin,
      wrap: wrap,
    ),
  ),
);

final class _CloudDriveAccountsDialog extends StatefulWidget {
  const _CloudDriveAccountsDialog({
    required this.accounts,
    required this.target,
    required this.authorize,
    required this.prelogin,
    required this.wrap,
  });

  final CloudDriveAccounts accounts;
  final PublicationShareProvider? target;
  final VoidCallback authorize;
  final PublicationPrelogin prelogin;
  final Widget Function(Widget) wrap;

  @override
  State<_CloudDriveAccountsDialog> createState() => _CloudDriveAccountsState();
}

final class _CloudDriveAccountsState extends State<_CloudDriveAccountsDialog> {
  String? _message;
  static const _channel = MethodChannel('zero_player/cloud_login');
  bool _opening = false;

  @override
  void dispose() {
    if (_opening) {
      unawaited(_channel.invokeMethod<void>('cancel').catchError((_) {}));
    }
    super.dispose();
  }

  void _success(String message) {
    if (widget.target != null) {
      Navigator.pop(context, true);
    } else {
      setState(() => _message = message);
    }
  }

  Future<void> _signIn123() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => widget.wrap(
        Pan123LoginDialog(
          widget.accounts,
          widget.prelogin.http,
          widget.authorize,
        ),
      ),
    );
    if (ok == true && mounted) _success('已登录 123 云盘');
  }

  Future<void> _official(bool uc) async {
    if (_opening) return;
    final host = uc ? 'drive.uc.cn' : 'pan.quark.cn';
    try {
      widget.authorize();
      widget.prelogin.http.authorize(Uri.https(host, '/'));
      _opening = true;
      final session = await _channel.invokeMethod<String>(
        'login',
        uc ? 'uc' : 'quark',
      );
      if (!mounted ||
          session == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      widget.authorize();
      widget.prelogin.http.authorize(Uri.https(host, '/'));
      if (uc) {
        widget.accounts.useUc(session);
      } else {
        widget.accounts.useQuark(session);
      }
      _success(uc ? '已登录 UC 网盘' : '已登录夸克网盘');
    } on PlatformException {
      if (mounted) {
        setState(
          () => _message = '无法打开官方登录页，请检查网络和系统 WebView。需要 Android 9 或更高版本。',
        );
      }
    } on Exception catch (error) {
      _showError(error);
    } finally {
      _opening = false;
    }
  }

  Future<void> _useUc() async {
    final cookie = await publicationPrompt(
      context,
      '添加 UC 网盘网页会话',
      instructions: '仅限本人的 UC 网盘会话，优先尝试游客下载。',
      password: true,
      limit: 8192,
      wrap: widget.wrap,
    );
    if (!mounted || cookie == null) return;
    try {
      widget.authorize();
      widget.accounts.useUc(cookie.trim());
      _success('已添加 UC 网盘会话');
    } on Exception catch (error) {
      _showError(error);
    }
  }

  Future<void> _useToken() async {
    final value = await publicationPrompt(
      context,
      '输入百度网盘访问令牌',
      password: true,
      limit: 512,
      wrap: widget.wrap,
    );
    if (!mounted || value == null) return;
    try {
      widget.authorize();
      widget.accounts.useBaiduToken(value.trim());
      setState(() => _message = '已添加百度网盘授权');
    } on Exception catch (error) {
      _showError(error);
    }
  }

  void _showError(Exception error) {
    if (!mounted) return;
    setState(
      () => _message = switch (error) {
        FormatException(:final message) => message,
        PublicationFailure(:final problem) => problem.label,
        _ => '暂时无法完成网盘授权',
      },
    );
  }

  Future<void> _useMobile() async {
    final phone = await publicationPrompt(
      context,
      '移动云盘手机号',
      password: true,
      limit: 11,
      wrap: widget.wrap,
    );
    if (!mounted || phone == null) return;
    final authorization = await publicationPrompt(
      context,
      '移动云盘会话凭据',
      instructions: '输入本人已登录会话签发的 Authorization 值，包含 Basic 前缀。',
      password: true,
      limit: 4102,
      wrap: widget.wrap,
    );
    if (!mounted || authorization == null) return;
    try {
      widget.authorize();
      widget.accounts.useMobile(phone.trim(), authorization.trim());
      _success('已添加移动云盘会话');
    } on Exception catch (error) {
      _showError(error);
    }
  }

  Future<void> _useQuark() async {
    final cookie = await publicationPrompt(
      context,
      '添加夸克网盘网页会话',
      instructions:
          '在浏览器登录自己的夸克网盘，打开开发者工具的「网络」，刷新并选择 file/sort 请求，在请求标头中复制 Cookie 的值。会话仅保留在本次运行中。',
      password: true,
      limit: 8192,
      wrap: widget.wrap,
    );
    if (!mounted || cookie == null) return;
    try {
      widget.authorize();
      widget.accounts.useQuark(cookie.trim());
      _success('已添加夸克网盘会话');
    } on Exception catch (error) {
      _showError(error);
    }
  }

  Future<void> _useTianyi() async {
    final token = await publicationPrompt(
      context,
      '天翼云盘访问令牌',
      instructions: '输入本人天翼云盘已登录会话签发的 AccessToken。',
      password: true,
      limit: 2048,
      wrap: widget.wrap,
    );
    if (!mounted || token == null) return;
    try {
      widget.authorize();
      widget.accounts.useTianyi(token.trim());
      _success('已添加天翼云盘会话');
    } on Exception catch (error) {
      _showError(error);
    }
  }

  Widget _session(
    String name,
    bool active,
    VoidCallback add,
    VoidCallback remove, {
    VoidCallback? official,
    bool login = false,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(active ? '已添加会话' : '未添加会话'),
          if (official != null)
            TextButton(onPressed: add, child: const Text('手动添加会话')),
        ],
      ),
      leading: active
          ? IconButton(
              tooltip: '移除$name会话',
              onPressed: () {
                remove();
                setState(() => _message = null);
              },
              icon: const Icon(Icons.logout),
            )
          : null,
      trailing: TextButton(
        onPressed: official ?? add,
        child: Text(
          active
              ? '更换'
              : login || official != null
              ? '登录'
              : '添加',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.target;
    final signedIn = widget.accounts.baiduToken != null;
    return AlertDialog(
      title: const Text('网盘账号管理'),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (target != null) const Text('添加本人会话后将重试下载。会话仅在本次运行中有效。'),
            if (target == null) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('预登录配置'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showPublicationPrelogin(
                  context,
                  widget.prelogin,
                  wrap: widget.wrap,
                ),
              ),
              Text('百度网盘 · ${signedIn ? '已授权' : '未授权'}'),
              const Text('账号授权和会话仅保留在本次运行中。'),
              if (_message case final String message) Text(message),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => showBaiduTokenGuide(
                      context,
                      wrap: widget.wrap,
                      allowed: () {
                        try {
                          widget.authorize();
                          return true;
                        } on Exception {
                          return false;
                        }
                      },
                    ),
                    child: const Text('如何获取令牌'),
                  ),
                  TextButton(
                    onPressed: _useToken,
                    child: Text(signedIn ? '更换令牌' : '添加访问令牌'),
                  ),
                  if (signedIn)
                    TextButton(
                      onPressed: () {
                        widget.accounts.clearBaidu();
                        setState(() => _message = null);
                      },
                      child: const Text('移除授权'),
                    ),
                ],
              ),
              const Divider(),
            ],
            if (target != null && _message != null) Text(_message!),
            if (target == null || target == PublicationShareProvider.pan123)
              _session(
                '123 云盘',
                widget.accounts.pan123 != null,
                _signIn123,
                widget.accounts.clear123,
                login: true,
              ),
            if (Platform.isAndroid &&
                (target == null ||
                    target == PublicationShareProvider.uc ||
                    target == PublicationShareProvider.quark))
              const Text('夸克和 UC 可在官方页面输入账号或验证码。确认后仅在本机使用登录会话。'),
            if (target == PublicationShareProvider.quark)
              const Text('已尝试游客下载。登录后将重新读取原分享，不会自动转存文件。'),
            if (target == null || target == PublicationShareProvider.quark)
              _session(
                '夸克网盘',
                widget.accounts.quark != null,
                _useQuark,
                widget.accounts.clearQuark,
                official: Platform.isAndroid ? () => _official(false) : null,
              ),
            if (target == null || target == PublicationShareProvider.uc)
              _session(
                'UC 网盘',
                widget.accounts.uc != null,
                _useUc,
                widget.accounts.clearUc,
                official: Platform.isAndroid ? () => _official(true) : null,
              ),
            if (target == null || target == PublicationShareProvider.tianyi)
              _session(
                '天翼云盘',
                widget.accounts.tianyi != null,
                _useTianyi,
                widget.accounts.clearTianyi,
              ),
            if (target == null || target == PublicationShareProvider.mobile139)
              _session(
                '移动云盘',
                widget.accounts.mobile != null,
                _useMobile,
                widget.accounts.clearMobile,
              ),
          ],
        ),
      ),
      actions: [
        if (target == PublicationShareProvider.quark &&
            widget.accounts.quark != null)
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('使用当前账号重试'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
