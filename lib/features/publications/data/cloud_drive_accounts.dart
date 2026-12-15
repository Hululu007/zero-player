import '../../../core/network/cancellation_token.dart';
import 'cloud_web_session.dart';
import 'mobile_public_share.dart';
import 'pan123_public_share.dart';
import 'publication_http.dart';
import 'publication_share_provider.dart';
import 'quark_public_share.dart';
import 'tianyi_public_share.dart';

final class CloudDriveAccounts {
  String? _pan123;
  String? get pan123 => _pan123;
  int _attempt = 0;

  Future<void> signIn123(
    PublicationHttp http,
    String username,
    String password,
    CancellationToken token,
    void Function() authorize,
  ) async {
    authorize();
    final attempt = ++_attempt;
    final session = await Pan123PublicShare(
      http,
    ).signIn(username, password, token);
    token.check();
    authorize();
    if (attempt != _attempt) throw const RequestCancelled();
    _pan123 = session;
  }

  void clear123() {
    _attempt++;
    _pan123 = null;
  }

  CloudWebSession? _uc;
  CloudWebSession? get uc => _uc;
  void useUc(String cookie) {
    final next = CloudWebSession.parse(cookie, uc: true);
    clearUc();
    _uc = next;
  }

  void clearUc() {
    _uc?.revoke();
    _uc = null;
  }

  String? _baidu;
  MobileCloudAccount? _mobile;
  String? _tianyi;
  QuarkAccountSession? _quark;

  MobileCloudAccount? get mobile => _mobile;
  String? get tianyi => _tianyi;
  QuarkAccountSession? get quark => _quark;

  void useQuark(String cookie) {
    final next = QuarkAccountSession.parse(cookie);
    clearQuark();
    _quark = next;
  }

  void clearQuark() {
    _quark?.revoke();
    _quark = null;
  }

  void useMobile(String phone, String authorization) {
    if (!validMobileCloudAccount(phone, authorization)) {
      throw const FormatException('移动云盘号码或会话凭据格式无效');
    }
    _mobile = (phone: phone, authorization: authorization);
  }

  void useTianyi(String token) {
    if (!validTianyiCloudToken(token)) {
      throw const FormatException('天翼云盘访问令牌格式无效');
    }
    _tianyi = token;
  }

  void clearMobile() => _mobile = null;
  void clearTianyi() => _tianyi = null;

  void clear() {
    clear123();
    clearUc();
    clearBaidu();
    clearMobile();
    clearTianyi();
    clearQuark();
  }

  String? get baiduToken => _baidu;

  void useBaiduToken(String value) {
    if (!validBaiduPublicationToken(value)) {
      throw const FormatException('百度网盘令牌格式无效');
    }
    _baidu = value;
  }

  void clearBaidu() => _baidu = null;
}
