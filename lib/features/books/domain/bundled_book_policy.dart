import '../../../core/channel_profile.dart';
import 'book.dart';
import 'book_source_category.dart';
import 'book_source_risk.dart';

// Apply the same exclusions to generated packs and old catalog rows.
// Distribution is more conservative than the per-item content filter.
// Avoid mixed catalogues and alternate rules for a previously flagged host.
const _excludedHosts = {
  'uaa.com',
  'api.uaa.com',
  'ibuk.org',
  'a.asmregg.top',
  'www.himehear.com',
  'www.superbeautygirlx.com',
  'toptoon.buzz',
  'www.seyoumanhua.top',
  'www.manwaku.com',
  'bwhanman.com',
  'www.mumumh.com',
  'm.seyuwen.com',
  'www.060209.com',
  'm.lulushu18.com',
  'www.isex.work',
  'm.yuzhaiwen.com',
  'www.haitangzhu.com',
  'ruarourou.top',
  'www.heag8.com',
  'wtr-lab.com',
  'm.ya49.com',
  'm.lvzhu.cc',
  'www.gaysay.com',
  'syosetu.org',
  'www.blshuge.com',
  'wechat.idejian.com',
  'www.tzy2.com',
  'i.12bz.net',
  'web.popo.city',
  'app.shubl.com',
  'api.acg.gd',
  'www.diyitxt.com',
  'www.fushucun.com',
  'www.pixiv.net',
  'n.novelia.cc',
  'm.dybz123.com',
  'm.52blxs.com',
  'www.96cbtxt.com',
  '1.ao3-cn.top',
  'm.myxzm.com',
  'readnovelfull.com',
  'colorful-fantasybooks.com',
  'hareading.com',
};

// Some rules hide mixed/adult discovery endpoints inside comments or scripts.
final _restrictedDiscovery = RegExp(
  r'R[-_]?18|成人(?!教育)|御书屋|御宅屋|第一版主|禁漫|色情|情色|高辣|肉文|🔞|could have adult content',
  caseSensitive: false,
);

bool _restrictedRules(BookSource source) {
  final legado = source.legado;
  if (legado == null) return false;
  return _restrictedDiscovery.hasMatch(legado.comment) ||
      _restrictedDiscovery.hasMatch(legado.library) ||
      legado.categories.any(
        (c) =>
            _restrictedDiscovery.hasMatch(c.title) ||
            _restrictedDiscovery.hasMatch(c.group) ||
            _restrictedDiscovery.hasMatch(c.address),
      );
}

bool distributableBookSource(BookSource source) =>
    bookSourceCategory(source) != BookSourceCategory.sensitive &&
    !quarantinedBookSource(source) &&
    !source.mediaHosts.any(quarantinedBookHost) &&
    !_excludedHosts.contains(source.endpoint.host) &&
    !source.mediaHosts.any(_excludedHosts.contains) &&
    !_restrictedRules(source);

bool bundledCatalogAllowed(BookSource source) =>
    (fullChannels || source.kind == BookKind.audio) &&
    distributableBookSource(source);
