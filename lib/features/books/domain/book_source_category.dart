import '../../supervision/domain/adult_source_evidence.dart';
import 'book.dart';
import 'book_source_observed_hosts.dart';
import 'book_source_risk.dart';

enum BookSourceCategory {
  general('普通'),
  pending('待核实'),
  sensitive('可能含成人内容');

  const BookSourceCategory(this.label);
  final String label;
}

// A hint for browsing only. Ambiguous labels must not become permanent
// restrictions on a publisher or replace the repository's access controls.
final _sensitiveLabel = RegExp(
  r'PO18|PO文|肉肉屋|肉[书書]屋|御宅[书書]?屋|御[书書]屋|海棠(?:搜书|書屋|书屋|文学|看书)|'
  r'欲望社|涩涩|禁漫|高辣|18禁|成人向|成人[漫画書书小文]|情色|色情|R[- ]?18\b|'
  r'情[欲慾]|肉文|辣文|[hＨｈ](文|小[说說])|高[hＨｈ]|🔞|十八禁|性奴|群交|SM[调調]教|'
  r'强奸|強姦|BDSM|乱伦|亂倫|淫乱|淫亂|性爱|性愛|[黄黃]文|裸聊|肉欲|艳情',
  caseSensitive: false,
);
final _sensitiveDomain = RegExp(
  r'(^|\.)(m?po18|yuzhaiwu|yushuwu|roushuwu|rouwen)',
);

BookSourceCategory bookSourceCategory(BookSource source) =>
    classifyBookSource(source, observedBookHosts);

BookSourceCategory classifyBookSource(BookSource source, Set<String> observed) {
  final host = source.endpoint.host;
  if (adultBookSource(source) ||
      knownAdultHost(host) ||
      source.mediaHosts.any((h) => adultBookHost(h) || knownAdultHost(h)) ||
      _sensitiveLabel.hasMatch('${source.name} ${source.group}') ||
      _sensitiveDomain.hasMatch(host) ||
      (source.legado?.categories ?? source.discoveryCategories).any(
        (item) => _sensitiveLabel.hasMatch('${item.title} ${item.group}'),
      ) ||
      const {'www.635k.com', 'www.zongcaixiaoshuow.com'}.contains(host)) {
    return BookSourceCategory.sensitive;
  }
  return source.builtin || observed.contains(host)
      ? BookSourceCategory.general
      : BookSourceCategory.pending;
}
